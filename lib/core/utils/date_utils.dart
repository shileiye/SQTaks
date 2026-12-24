import 'package:intl/intl.dart';

import '../models/schedule_item.dart';

class DateUtilsX {
  static DateTime startOfDay(DateTime d) {
    final l = d.toLocal();
    return DateTime(l.year, l.month, l.day);
  }

  static DateTime endOfDay(DateTime d) {
    final l = d.toLocal();
    return DateTime(l.year, l.month, l.day, 23, 59, 59, 999);
  }

  static DateTime startOfWeek(DateTime d, {int weekStart = 1}) {
    final s = startOfDay(d);
    final delta = (s.weekday - weekStart + 7) % 7;
    return s.subtract(Duration(days: delta));
  }

  static DateTime addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);

  static bool isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static bool isBetween(DateTime d, DateTime from, DateTime to) =>
      !d.isBefore(from) && !d.isAfter(to);

  /// 将 UTC 时间戳转为本地墙钟时间，供展示与按小时定位使用。
  static DateTime local(DateTime d) => d.toLocal();

  /// 本地日期 00:00（用于按天比较）。
  static DateTime localDay(DateTime d) {
    final l = d.toLocal();
    return DateTime(l.year, l.month, l.day);
  }

  /// 全天条目的「日历日期」：全天条目按日期而非时刻语义存储。
  /// - Synology/CalDAV 导入的全天条目为 UTC 00:00 → 取 UTC 日期；
  /// - 历史本地全天条目可能是本地 00:00 转 UTC（UTC 16:00/08:00 等）→ 取本地日期；
  /// - 生成的生日事件为 UTC 00:00。
  static DateTime allDayDate(DateTime d) {
    final utcMidnight = d.isUtc &&
        d.hour == 0 &&
        d.minute == 0 &&
        d.second == 0 &&
        d.millisecond == 0 &&
        d.microsecond == 0;
    if (utcMidnight) return DateTime(d.year, d.month, d.day);
    return localDay(d);
  }

  /// 全天条目的排他结束日期（[startDate, endDateExclusive)）。
  /// 兼容历史单日条目（结束与开始同一天或结束为 23:59）仍按单日处理。
  static DateTime allDayEndExclusive(ScheduleItem item) {
    final s = item.effectiveStart;
    if (s == null) return startOfDay(DateTime.now());
    final start = allDayDate(s);
    final e = item.endAt;
    if (e == null) return addDays(start, 1);
    final end = allDayDate(e);
    if (!end.isAfter(start)) return addDays(start, 1);
    return end;
  }

  /// 全天条目覆盖的最后一个日期（含）。
  static DateTime allDayLastDate(ScheduleItem item) =>
      addDays(allDayEndExclusive(item), -1);

  /// 条目所属本地日期（全天条目按日历日期，定时条目按本地时区日期）。
  static DateTime itemDay(ScheduleItem item) {
    final s = item.effectiveStart;
    if (s == null) return localDay(item.createdAt);
    return item.allDay ? allDayDate(s) : localDay(s);
  }

  static String ymd(DateTime d) {
    final l = d.toLocal();
    return DateFormat('yyyy-MM-dd').format(l);
  }

  static String hm(DateTime d) => DateFormat('HH:mm').format(d.toLocal());

  static String monthTitle(DateTime d) => DateFormat('yyyy年M月').format(d.toLocal());

  static String weekdayShort(int weekday) =>
      ['一', '二', '三', '四', '五', '六', '日'][weekday - 1];

  static String friendlyDay(DateTime d, DateTime now) {
    final day = localDay(d);
    final today = localDay(now);
    if (isSameDay(day, today)) return '今天';
    if (isSameDay(day, addDays(today, 1))) return '明天';
    if (isSameDay(day, addDays(today, -1))) return '昨天';
    return '${DateFormat('M月d日').format(day)} 周${weekdayShort(day.weekday)}';
  }

  static List<DateTime> weekDays(DateTime anchor, {int weekStart = 1}) {
    final s = startOfWeek(anchor, weekStart: weekStart);
    return List.generate(7, (i) => addDays(s, i));
  }

  static DateTime q(DateTime d) =>
      DateTime.utc(d.year, d.month, d.day, d.hour, d.minute, d.second);
}
