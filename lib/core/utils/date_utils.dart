import 'package:intl/intl.dart';

class DateUtilsX {
  static DateTime startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);
  static DateTime endOfDay(DateTime d) => DateTime(d.year, d.month, d.day, 23, 59, 59, 999);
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
  static String ymd(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
  static String hm(DateTime d) => DateFormat('HH:mm').format(d);
  static String monthTitle(DateTime d) => DateFormat('yyyy年M月').format(d);
  static String weekdayShort(int weekday) =>
      ['一', '二', '三', '四', '五', '六', '日'][weekday - 1];
  static String friendlyDay(DateTime d, DateTime now) {
    if (isSameDay(d, now)) return '今天';
    if (isSameDay(d, addDays(now, 1))) return '明天';
    if (isSameDay(d, addDays(now, -1))) return '昨天';
    return '${DateFormat('M月d日').format(d)} 周${weekdayShort(d.weekday)}';
  }
  static List<DateTime> weekDays(DateTime anchor, {int weekStart = 1}) {
    final s = startOfWeek(anchor, weekStart: weekStart);
    return List.generate(7, (i) => addDays(s, i));
  }
  static DateTime q(DateTime d) => DateTime.utc(d.year, d.month, d.day, d.hour, d.minute, d.second);
}
