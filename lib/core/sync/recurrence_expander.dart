import '../models/schedule_item.dart';
import '../utils/date_utils.dart';
import '../utils/rrule.dart';

/// 统一重复日程展开器（v0.1.0）。
///
/// 日历视图、时间线、通知重排全部复用本实现，保证：
/// - 纯「日历日差」偏移时间戳，彻底消除跨夏令时/时区的整天漂移；
/// - 按请求窗口展开并强制单条目上限，不物化 ±100 年重复实例；
/// - 对同一 (uid, 本地日期) 去重，避免重复堆叠。
class RecurrenceExpander {
  const RecurrenceExpander._();

  /// 展开 [items] 在 [from] ~ [to]（本地日期，含两端）内的实例。
  /// 无重复规则的条目原样返回（保持既有调用方对 undated 任务的兼容）。
  static List<ScheduleItem> expand(
    List<ScheduleItem> items,
    DateTime from,
    DateTime to, {
    int maxPerItem = 400,
  }) {
    final low = DateTime(from.year, from.month, from.day);
    final high = DateTime(to.year, to.month, to.day);
    final out = <ScheduleItem>[];
    for (final item in items) {
      final base = item.effectiveStart;
      if (item.rrule == null || item.rrule!.isEmpty || base == null) {
        out.add(item);
        continue;
      }
      final baseDate = item.allDay ? DateUtilsX.allDayDate(base) : DateUtilsX.localDay(base);
      final occurrences = RRule.parse(item.rrule!).occurrences(
        baseDate,
        low,
        high,
        max: maxPerItem,
      );
      for (final occ in occurrences) {
        final dayDelta = _calendarDaysBetween(baseDate, occ);
        if (dayDelta == 0) {
          out.add(item);
          continue;
        }
        out.add(_shiftByCalendarDays(item, dayDelta));
      }
    }
    return out;
  }

  /// 两个本地日期之间的整数天数（不受夏令时影响）。
  static int calendarDaysBetween(DateTime a, DateTime b) => _calendarDaysBetween(a, b);

  static int _calendarDaysBetween(DateTime a, DateTime b) =>
      DateTime.utc(b.year, b.month, b.day)
          .difference(DateTime.utc(a.year, a.month, a.day))
          .inDays;

  static ScheduleItem _shiftByCalendarDays(ScheduleItem item, int days) {
    DateTime? shiftUtc(DateTime? utc) {
      if (utc == null) return null;
      if (item.allDay) {
        // 全天条目按「UTC 日历日期」平移，保持排他结束日的跨度
        return DateTime.utc(utc.year, utc.month, utc.day + days);
      }
      final local = utc.toLocal();
      return DateTime(
        local.year,
        local.month,
        local.day + days,
        local.hour,
        local.minute,
        local.second,
        local.millisecond,
      ).toUtc();
    }

    return item.copyWith(
      startAt: shiftUtc(item.startAt),
      endAt: shiftUtc(item.endAt),
      dueAt: shiftUtc(item.dueAt),
    );
  }
}
