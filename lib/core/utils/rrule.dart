/// RFC5545 重复规则展开（DAILY / WEEKLY / MONTHLY / YEARLY + INTERVAL / COUNT / UNTIL / BYDAY / BYMONTH / BYMONTHDAY）。
///
/// v0.1.0 重写要点：
/// - 所有候选日期按「年/月锚定 + 当月天数钳制」计算，绝不累积 DateTime 归一化漂移；
///   * 2 月 29 日：纯 `FREQ=YEARLY` 在平年落到 3 月 1 日（兼容既有产品语义），闰年回到 2 月 29 日；
///   * 显式 `BYMONTH=2;BYMONTHDAY=29` 遵循 RFC5545：仅闰年发生；
///   * 1 月 31 日在 2 月落到 2 月 28/29 日，3 月回到 31 日，不会滚到 3 月 3 日。
/// - 采用块步进（按 interval 跳年/月/周/日），复杂度 O(窗口天数/interval + 命中数)，
///   不存在逐日扫描 100 年或无限循环的风险。
/// - 输出为本地日期 00:00，不含时区偏移；时间戳偏移由 RecurrenceExpander 用纯日历日差完成。
class RRule {
  final String freq;
  final int interval;
  final int? count;
  final DateTime? until;
  final List<int> byDay; // 1=Mon..7=Sun
  final List<int> byMonth; // 1..12
  final List<int> byMonthDay; // 1..31 或 -1..-31（倒数第 N 天）

  const RRule({
    required this.freq,
    this.interval = 1,
    this.count,
    this.until,
    this.byDay = const [],
    this.byMonth = const [],
    this.byMonthDay = const [],
  });

  factory RRule.parse(String rule) {
    final map = <String, String>{};
    for (final part in rule.toUpperCase().split(';')) {
      final kv = part.split('=');
      if (kv.length == 2) map[kv[0].trim()] = kv[1].trim();
    }
    final freq = (map['FREQ'] ?? 'DAILY').trim();
    final interval = int.tryParse(map['INTERVAL'] ?? '1') ?? 1;
    final count = int.tryParse(map['COUNT'] ?? '');
    DateTime? until;
    final untilRaw = map['UNTIL'];
    if (untilRaw != null && untilRaw.length >= 8) {
      until = DateTime(
        int.tryParse(untilRaw.substring(0, 4)) ?? 9999,
        int.tryParse(untilRaw.substring(4, 6)) ?? 12,
        int.tryParse(untilRaw.substring(6, 8)) ?? 31,
      );
    }
    List<int> ints(String key) => (map[key] ?? '')
        .split(',')
        .map((s) => int.tryParse(s.trim()))
        .whereType<int>()
        .toList();
    const names = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
    final byDay = <int>[];
    for (final d in (map['BYDAY'] ?? '').split(',')) {
      if (d.trim().isEmpty) continue;
      final idx = names.indexOf(d.trim().replaceFirst(RegExp(r'^[+-]?\d+'), ''));
      if (idx >= 0 && !byDay.contains(idx + 1)) byDay.add(idx + 1);
    }
    return RRule(
      freq: freq,
      interval: interval < 1 ? 1 : interval,
      count: count == null || count < 1 ? null : count,
      until: until,
      byDay: byDay,
      byMonth: ints('BYMONTH').where((m) => m >= 1 && m <= 12).toList(),
      byMonthDay: ints('BYMONTHDAY').where((d) => d != 0 && d >= -31 && d <= 31).toList(),
    );
  }

  /// 返回 [rangeStart, rangeEnd] 范围内（且 >= [start]）的所有发生日期，升序、无重复。
  ///
  /// [max] 限制单次展开条数，防止异常规则或超大窗口拖垮界面。
  List<DateTime> occurrences(
    DateTime start,
    DateTime rangeStart,
    DateTime rangeEnd, {
    int max = 500,
  }) {
    final result = <DateTime>[];
    final from = DateTime(start.year, start.month, start.day);
    final low = DateTime(rangeStart.year, rangeStart.month, rangeStart.day);
    final high = DateTime(rangeEnd.year, rangeEnd.month, rangeEnd.day);
    if (from.isAfter(high) || low.isAfter(high) || max < 1) return result;
    final untilDay = until == null ? null : DateTime(until!.year, until!.month, until!.day);

    var emitted = 0; // 含窗口之前的发生次数，用于 COUNT 语义
    var steps = 0;
    const maxSteps = 40000;
    final seen = <int>{};

    void accept(DateTime d) {
      if (d.isBefore(from)) return;
      if (untilDay != null && d.isAfter(untilDay)) return;
      final key = d.year * 10000 + d.month * 100 + d.day;
      if (!seen.add(key)) return;
      emitted++;
      if (count != null && emitted > count!) return;
      if (!d.isBefore(low) && !d.isAfter(high)) result.add(d);
    }

    bool done() =>
        result.length >= max ||
        (count != null && emitted >= count!) ||
        (untilDay != null && from.isAfter(untilDay));

    switch (freq) {
      case 'DAILY':
        // 直接跳到窗口下界附近，保证 100 年窗口也只需 O(max) 步
        var cursor = from;
        final lower = low.isAfter(from) ? low : from;
        final skipDays = _calendarDaysBetween(from, lower) ~/ interval;
        if (skipDays > 0) {
          cursor = DateTime(from.year, from.month, from.day + skipDays * interval);
        }
        while (!cursor.isAfter(high) && steps++ < maxSteps && !done()) {
          accept(cursor);
          cursor = DateTime(cursor.year, cursor.month, cursor.day + interval);
        }

      case 'WEEKLY':
        // 将 block 对齐到 from 所属周的周一，再按 interval 跳周，直到覆盖 high
        var block = _addDays(from, -(from.weekday - 1));
        final days = byDay.isEmpty ? [from.weekday] : byDay;
        while (!block.isAfter(high) && steps++ < maxSteps && !done()) {
          for (final wd in days) {
            if (done()) break;
            accept(_addDays(block, wd - 1));
          }
          block = _addDays(block, 7 * interval);
        }

      case 'MONTHLY':
        var y = from.year;
        var m = from.month;
        var guard = 0;
        while (DateTime(y, m, 1).isAfter(high) == false &&
            guard++ < maxSteps &&
            !done()) {
          if (!DateTime(y, m, 1).isAfter(high)) {
            for (final d in _daysInMonth(y, m, from.day, byMonthDay)) {
              if (done()) break;
              accept(DateTime(y, m, d));
            }
          }
          final next = DateTime(y, m + interval, 1);
          y = next.year;
          m = next.month;
        }

      case 'YEARLY':
        var y = from.year;
        var guard = 0;
        while (y <= high.year && guard++ < maxSteps && !done()) {
          final months = byMonth.isEmpty ? [from.month] : byMonth;
          for (final m in months) {
            if (done()) break;
            if (byMonthDay.isEmpty) {
              final d = _clampDay(y, m, from.day);
              // 兼容既有产品语义：无 BYMONTHDAY 时，2/29 在平年落到 3/1
              if (from.month == 2 && from.day == 29 && m == 2 && d != 29) {
                accept(DateTime(y, 3, 1));
              } else {
                accept(DateTime(y, m, d));
              }
            } else {
              for (final d in _daysInMonth(y, m, from.day, byMonthDay)) {
                if (done()) break;
                accept(DateTime(y, m, d));
              }
            }
          }
          y += interval;
        }

      default:
        var cursor = from;
        while (!cursor.isAfter(high) && steps++ < maxSteps && !done()) {
          accept(cursor);
          cursor = _addDays(cursor, interval);
        }
    }
    result.sort();
    return result;
  }

  static int _clampDay(int year, int month, int day) {
    final last = DateTime(year, month + 1, 0).day;
    return day > last ? last : day;
  }

  static List<int> _daysInMonth(int year, int month, int anchorDay, List<int> byMonthDay) {
    final last = DateTime(year, month + 1, 0).day;
    if (byMonthDay.isEmpty) return [_clampDay(year, month, anchorDay)];
    final out = <int>{};
    for (final d in byMonthDay) {
      final resolved = d < 0 ? last + d + 1 : d;
      if (resolved >= 1 && resolved <= last) out.add(resolved);
    }
    final list = out.toList()..sort();
    return list;
  }

  static DateTime _addDays(DateTime d, int days) =>
      DateTime(d.year, d.month, d.day + days);

  /// 纯日历日差（不受夏令时影响）。
  static int _calendarDaysBetween(DateTime a, DateTime b) =>
      DateTime.utc(b.year, b.month, b.day)
          .difference(DateTime.utc(a.year, a.month, a.day))
          .inDays;
}
