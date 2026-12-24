/// 轻量 RFC5545 RRULE 重复规则展开（DAILY/WEEKLY/MONTHLY/YEARLY + INTERVAL/COUNT/UNTIL/BYDAY）。
/// 覆盖 v0.0.1 常用重复日程与任务，复杂规则保留原字符串同步到服务端。
class RRule {
  final String freq;
  final int interval;
  final int? count;
  final DateTime? until;
  final List<int> byDay; // 1=Mon..7=Sun

  const RRule({required this.freq, this.interval = 1, this.count, this.until, this.byDay = const []});

  factory RRule.parse(String rule) {
    final map = <String, String>{};
    for (final part in rule.toUpperCase().split(';')) {
      final kv = part.split('=');
      if (kv.length == 2) map[kv[0].trim()] = kv[1].trim();
    }
    final freq = map['FREQ'] ?? 'DAILY';
    final interval = int.tryParse(map['INTERVAL'] ?? '1') ?? 1;
    final count = int.tryParse(map['COUNT'] ?? '');
    final untilRaw = map['UNTIL'];
    DateTime? until;
    if (untilRaw != null) {
      if (untilRaw.length >= 8) {
        until = DateTime(
          int.parse(untilRaw.substring(0, 4)),
          int.parse(untilRaw.substring(4, 6)),
          int.parse(untilRaw.substring(6, 8)),
        );
      }
    }
    final byDay = <int>[];
    if (map.containsKey('BYDAY')) {
      const names = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
      for (final d in map['BYDAY']!.split(',')) {
        final idx = names.indexOf(d.replaceFirst(RegExp(r'^[+-]?\d+'), ''));
        if (idx >= 0) byDay.add(idx + 1);
      }
    }
    return RRule(freq: freq, interval: interval < 1 ? 1 : interval,
        count: count, until: until, byDay: byDay);
  }

  List<DateTime> occurrences(DateTime start, DateTime rangeStart, DateTime rangeEnd,
      {int max = 500}) {
    final result = <DateTime>[];
    if (start.isAfter(rangeEnd)) return result;
    var cursor = DateTime(start.year, start.month, start.day);
    var produced = 0;
    var guard = 0;
    while (!cursor.isAfter(rangeEnd) && guard++ < 5000 && result.length < max) {
      if (until != null && cursor.isAfter(until!)) break;
      final matchesFreq = switch (freq) {
        'DAILY' => true,
        'WEEKLY' => byDay.isEmpty ? cursor.weekday == start.weekday : byDay.contains(cursor.weekday),
        'MONTHLY' => cursor.day == start.day,
        'YEARLY' => (cursor.month == start.month && cursor.day == start.day) ||
            (start.month == 2 && start.day == 29 && cursor.month == 3 && cursor.day == 1),
        _ => true,
      };
      if (!cursor.isBefore(start) && matchesFreq &&
          !cursor.isBefore(rangeStart) && !cursor.isAfter(rangeEnd)) {
        result.add(cursor);
        produced++;
        if (count != null && produced >= count!) break;
      }
      cursor = switch (freq) {
        'DAILY' => cursor.add(Duration(days: interval)),
        'WEEKLY' => cursor.add(Duration(days: byDay.isEmpty ? 7 * interval : 1)),
        'MONTHLY' => DateTime(cursor.year, cursor.month + interval, start.day),
        'YEARLY' => DateTime(cursor.year + interval, start.month, start.day),
        _ => cursor.add(Duration(days: interval)),
      };
    }
    return result;
  }
}
