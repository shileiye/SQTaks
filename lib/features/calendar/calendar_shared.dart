import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/sync/recurrence_expander.dart';
import '../../core/utils/date_utils.dart';

/// 展开重复规则，取可见窗口内的所有实例（统一走 RecurrenceExpander）。
List<ScheduleItem> expandItems(List<ScheduleItem> items, DateTime from, DateTime to) =>
    RecurrenceExpander.expand(items, from, to, maxPerItem: 40);

int dayKey(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

/// 在**已经展开重复规则**的条目集合上筛选某一天的条目。
List<ScheduleItem> itemsOnDayFromExpanded(List<ScheduleItem> expanded, DateTime day) {
  final from = DateUtilsX.startOfDay(day);
  final to = DateUtilsX.endOfDay(day);
  final localDay = DateUtilsX.localDay(day);
  return expanded.where((i) {
    final rawStart = i.effectiveStart;
    if (rawStart == null) return false;
    if (i.allDay) {
      // 全天条目按日期区间 [startDate, endDateExclusive) 判断，避免多日事件出现在结束后的所有未来日期
      final startDate = DateUtilsX.allDayDate(rawStart);
      final endExclusive = DateUtilsX.allDayEndExclusive(i);
      return !localDay.isBefore(startDate) && localDay.isBefore(endExclusive);
    }
    final s = DateUtilsX.local(rawStart);
    final e = i.endAt != null ? DateUtilsX.local(i.endAt!) : s;
    return DateUtilsX.isBetween(s, from, to) || (e.isAfter(from) && s.isBefore(from));
  }).toList()
    ..sort((a, b) => (a.effectiveStart?.millisecondsSinceEpoch ?? 0)
        .compareTo(b.effectiveStart?.millisecondsSinceEpoch ?? 0));
}

/// 单日条目（兼容外部调用：内部先展开当日窗口的重复规则再筛选）。
List<ScheduleItem> itemsOnDay(List<ScheduleItem> items, DateTime day) {
  final from = DateUtilsX.startOfDay(day);
  final to = DateUtilsX.endOfDay(day);
  final expanded = expandItems(items, from.subtract(const Duration(days: 1)), to);
  return itemsOnDayFromExpanded(expanded, day);
}

/// 预展开 [first, last] 日期窗口内的全部条目（含重复规则实例），供视图按天复用。
List<ScheduleItem> expandForDays(List<ScheduleItem> items, DateTime first, DateTime last) {
  final from = DateUtilsX.startOfDay(first).subtract(const Duration(days: 1));
  final to = DateUtilsX.endOfDay(last);
  return expandItems(items, from, to);
}

/// 日历视图放开鼠标拖动：桌面端可按住拖动滚动/翻页，同时保留滚轮与触控手势。
class CalendarDragScrollBehavior extends ScrollBehavior {
  const CalendarDragScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
        PointerDeviceKind.unknown,
      };
}
