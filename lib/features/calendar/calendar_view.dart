import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/common.dart';
import 'calendar_shared.dart';
import 'month_view.dart';
import 'week_view.dart';
import 'year_view.dart';

export 'calendar_shared.dart' show expandItems, itemsOnDay, itemsOnDayFromExpanded, expandForDays;

/// 日历主视图：0=日 1=周（24h 无缝跨天） 2=月（纵向无缝翻月） 3=年（完整月份年历）。
class CalendarView extends StatelessWidget {
  final DateTime anchor;
  final int mode; // 0=日 1=周 2=月 3=年
  final List<ScheduleItem> items;
  final int weekStart;
  final bool compact;
  final void Function(DateTime day) onDayTap;
  final void Function(ScheduleItem item) onItemTap;
  final void Function(ScheduleItem item) onToggleDone;
  final Color Function(ScheduleItem) colorOf;

  /// v0.1.1：滑动/越界翻页后同步锚点（周 ±7 天、月 ±1 月、年 ±1 年）。
  final ValueChanged<DateTime>? onAnchorChanged;

  /// v0.1.1：年视图点击月份标题跳转月视图。
  final ValueChanged<DateTime>? onOpenMonth;

  const CalendarView({
    super.key,
    required this.anchor,
    required this.mode,
    required this.items,
    required this.weekStart,
    required this.compact,
    required this.onDayTap,
    required this.onItemTap,
    required this.onToggleDone,
    required this.colorOf,
    this.onAnchorChanged,
    this.onOpenMonth,
  });

  @override
  Widget build(BuildContext context) {
    return switch (mode) {
      0 => _DayView(
          anchor: anchor,
          items: items,
          compact: compact,
          onDayTap: onDayTap,
          onItemTap: onItemTap,
          onToggleDone: onToggleDone,
          colorOf: colorOf,
        ),
      1 => WeekView(
          anchor: anchor,
          items: items,
          weekStart: weekStart,
          compact: compact,
          onDayTap: onDayTap,
          onItemTap: onItemTap,
          onToggleDone: onToggleDone,
          colorOf: colorOf,
          onAnchorChanged: onAnchorChanged,
        ),
      2 => MonthView(
          anchor: anchor,
          items: items,
          weekStart: weekStart,
          compact: compact,
          onDayTap: onDayTap,
          onItemTap: onItemTap,
          onToggleDone: onToggleDone,
          colorOf: colorOf,
          onAnchorChanged: onAnchorChanged,
        ),
      _ => YearView(
          anchor: anchor,
          items: items,
          compact: compact,
          colorOf: colorOf,
          onDayTap: onDayTap,
          onOpenMonth: onOpenMonth,
          onAnchorChanged: onAnchorChanged,
        ),
    };
  }
}

class _DayView extends StatelessWidget {
  final DateTime anchor;
  final List<ScheduleItem> items;
  final bool compact;
  final void Function(DateTime) onDayTap;
  final void Function(ScheduleItem) onItemTap;
  final void Function(ScheduleItem) onToggleDone;
  final Color Function(ScheduleItem) colorOf;

  const _DayView({
    required this.anchor,
    required this.items,
    required this.compact,
    required this.onDayTap,
    required this.onItemTap,
    required this.onToggleDone,
    required this.colorOf,
  });

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final expanded = expandForDays(items, anchor, anchor);
    final dayItems = itemsOnDayFromExpanded(expanded, anchor);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Text(
              '${DateUtilsX.monthTitle(anchor)} ${anchor.day}日 周${DateUtilsX.weekdayShort(anchor.weekday)}',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text),
            ),
            const Spacer(),
            Text('${dayItems.length} 项安排', style: TextStyle(fontSize: 12, color: c.textSub)),
          ],
        ),
        const SizedBox(height: 12),
        if (dayItems.isEmpty) const EmptyState(title: '这一天暂无安排'),
        for (final item in dayItems)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.divider),
              ),
              child: ListTile(
                leading: Container(
                  width: 4,
                  height: 36,
                  decoration: BoxDecoration(
                    color: colorOf(item),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                title: Text(
                  item.title,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text),
                ),
                subtitle: Text(
                  item.allDay ? '全天' : DateUtilsX.hm(item.effectiveStart ?? anchor),
                  style: TextStyle(fontSize: 11, color: c.textSub),
                ),
                trailing: item.kind == ItemKind.task
                    ? IconButton(
                        onPressed: () => onToggleDone(item),
                        icon: Icon(
                          item.isCompleted ? Icons.check_circle : Icons.radio_button_unchecked,
                          color: item.isCompleted ? c.success : c.textSub,
                        ),
                      )
                    : null,
                onTap: () => onItemTap(item),
              ),
            ),
          ),
      ],
    );
  }
}
