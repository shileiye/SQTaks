import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../calendar/calendar_view.dart';

/// 统一时间线：以真实时间刻度集中展示日程与定时任务，重叠项自动分列，
/// 无日期任务归入右侧「待排池」，可一键排入当天。
class TimelineView extends StatelessWidget {
  final DateTime anchor;
  final int days; // 1 / 3 / 7
  final List<ScheduleItem> items;
  final void Function(ScheduleItem) onItemTap;
  final void Function(ScheduleItem) onToggleDone;
  final void Function(ScheduleItem item, DateTime newStart) onScheduleTask;
  final Color Function(ScheduleItem) colorOf;
  const TimelineView({
    super.key,
    required this.anchor,
    required this.days,
    required this.items,
    required this.onItemTap,
    required this.onToggleDone,
    required this.onScheduleTask,
    required this.colorOf,
  });

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final startHour = 8, endHour = 19, hourHeight = 60.0;
    final total = (endHour - startHour) * hourHeight;
    final dayList = List.generate(days, (i) => DateUtilsX.addDays(anchor, i));
    final undated = items.where((i) => i.kind == ItemKind.task && i.effectiveStart == null && !i.isCompleted).toList();
    final now = DateTime.now();

    return Row(
      children: [
        Expanded(
          child: Column(
            children: [
              Container(
                height: 42,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                color: c.surface,
                child: Row(
                  children: [
                    Icon(Icons.timeline, size: 16, color: c.primary),
                    const SizedBox(width: 8),
                    Text('统一时间线 · 日程与任务', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
                    const SizedBox(width: 14),
                    _LegendDot(color: c.primary, label: '日程', text: c.textSub),
                    const SizedBox(width: 12),
                    _LegendDot(color: c.surfaceAlt, label: '定时任务', text: c.textSub, border: c.primary),
                  ],
                ),
              ),
              Row(
                children: [
                  SizedBox(width: 48, height: 44),
                  for (final d in dayList)
                    Expanded(
                      child: Center(
                        child: Text('${d.month}月${d.day}日 周${DateUtilsX.weekdayShort(d.weekday)}',
                            style: TextStyle(fontSize: 11,
                                fontWeight: DateUtilsX.isSameDay(d, now) ? FontWeight.w700 : FontWeight.w500,
                                color: DateUtilsX.isSameDay(d, now) ? c.primary : c.textSub)),
                      ),
                    ),
                ],
              ),
              Expanded(
                child: SingleChildScrollView(
                  child: SizedBox(
                    height: total,
                    child: Row(
                      children: [
                        SizedBox(
                          width: 48,
                          child: Column(
                            children: [
                              for (var h = startHour; h < endHour; h++)
                                SizedBox(height: hourHeight,
                                    child: Align(alignment: Alignment.topRight,
                                        child: Padding(padding: const EdgeInsets.only(top: 4, right: 6),
                                            child: Text('${h.toString().padLeft(2, '0')}:00',
                                                style: TextStyle(fontSize: 9, color: c.textSub))))),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Row(
                            children: [
                              for (final d in dayList)
                                Expanded(
                                  child: _TimelineColumn(
                                    day: d,
                                    items: itemsOnDay(items, d),
                                    startHour: startHour,
                                    hourHeight: hourHeight,
                                    total: total,
                                    c: c,
                                    colorOf: colorOf,
                                    onItemTap: onItemTap,
                                    onToggleDone: onToggleDone,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (width >= 900 && undated.isNotEmpty)
          SizedBox(
            width: 236,
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: c.surface,
                  border: Border(left: BorderSide(color: c.divider))),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('待排任务池', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.text)),
                  const SizedBox(height: 4),
                  Text('点击排入当天 09:00', style: TextStyle(fontSize: 10, color: c.textSub)),
                  const SizedBox(height: 10),
                  Expanded(
                    child: ListView.separated(
                      itemCount: undated.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) {
                        final t = undated[i];
                        return Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(color: c.surfaceAlt,
                              borderRadius: BorderRadius.circular(8)),
                          child: Row(
                            children: [
                              Icon(Icons.check_box_outline_blank, size: 14, color: c.textSub),
                              const SizedBox(width: 6),
                              Expanded(child: Text(t.title, maxLines: 2,
                                  style: TextStyle(fontSize: 11, color: c.text))),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                                icon: Icon(Icons.play_arrow, size: 16, color: c.primary),
                                tooltip: '排入今天',
                                onPressed: () => onScheduleTask(
                                    t, DateTime(now.year, now.month, now.day, 9)),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color, text;
  final String label;
  final Color? border;
  const _LegendDot({required this.color, required this.label, required this.text, this.border});
  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: color,
              borderRadius: BorderRadius.circular(3),
              border: border == null ? null : Border.all(color: border!))),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 10, color: text)),
        ],
      );
}

class _TimelineColumn extends StatelessWidget {
  final DateTime day;
  final List<ScheduleItem> items;
  final int startHour;
  final double hourHeight;
  final double total;
  final ScheduleColors c;
  final Color Function(ScheduleItem) colorOf;
  final void Function(ScheduleItem) onItemTap;
  final void Function(ScheduleItem) onToggleDone;
  const _TimelineColumn({required this.day, required this.items, required this.startHour,
    required this.hourHeight, required this.total, required this.c, required this.colorOf,
    required this.onItemTap, required this.onToggleDone});

  @override
  Widget build(BuildContext context) {
    final timed = items.where((i) => !i.allDay && i.effectiveStart != null).toList();
    // 计算重叠分列
    final lanes = <List<ScheduleItem>>[];
    for (final item in timed) {
      final s = item.effectiveStart!;
      final e = item.endAt ?? s.add(const Duration(minutes: 30));
      var placed = false;
      for (final lane in lanes) {
        final overlaps = lane.any((o) {
          final os = o.effectiveStart!;
          final oe = o.endAt ?? os.add(const Duration(minutes: 30));
          return s.isBefore(oe) && os.isBefore(e);
        });
        if (!overlaps) {
          lane.add(item);
          placed = true;
          break;
        }
      }
      if (!placed) lanes.add([item]);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final colWidth = constraints.maxWidth;
        return Container(
          height: total,
          decoration: BoxDecoration(color: c.surface,
              border: Border(right: BorderSide(color: c.divider.withValues(alpha: 0.6)))),
          child: Stack(
            children: [
              for (var h = 0; h < 11; h++)
                Positioned(top: h * hourHeight, left: 0, right: 0,
                    child: Divider(height: 1, color: c.divider.withValues(alpha: 0.6))),
              for (var li = 0; li < lanes.length; li++)
                for (final item in lanes[li])
                  _bar(item, li, lanes.length, colWidth),
            ],
          ),
        );
      },
    );
  }

  Widget _bar(ScheduleItem item, int lane, int laneCount, double colWidth) {
    final s = item.effectiveStart!;
    final e = item.endAt ?? s.add(const Duration(minutes: 30));
    final top = ((s.hour - startHour) + s.minute / 60) * hourHeight;
    final height = (((e.difference(s).inMinutes).clamp(20, 600)) / 60) * hourHeight - 2;
    final widthFactor = 1.0 / (laneCount > 3 ? 3 : laneCount);
    final left = lane * widthFactor;
    final isTask = item.kind == ItemKind.task;
    final color = colorOf(item);
    return Positioned(
      top: top < 0 ? 0 : top,
      left: left * colWidth + 1,
      width: (widthFactor * colWidth) - 2,
      height: height < 26 ? 26 : height,
      child: InkWell(
        onTap: () => onItemTap(item),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
          decoration: BoxDecoration(
            color: isTask ? c.surfaceAlt : color,
            borderRadius: BorderRadius.circular(8),
            border: isTask ? Border.all(color: c.primary.withValues(alpha: 0.8)) : null,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isTask)
                Padding(padding: const EdgeInsets.only(right: 4),
                    child: InkWell(onTap: () => onToggleDone(item),
                        child: Icon(item.isCompleted ? Icons.check_box : Icons.check_box_outline_blank,
                            size: 13, color: item.isCompleted ? c.success : c.primary))),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600,
                            color: isTask ? c.text : (color.computeLuminance() > 0.62 ? c.text : c.onPrimary))),
                    Text('${DateUtilsX.hm(s)} - ${DateUtilsX.hm(e)}',
                        style: TextStyle(fontSize: 9,
                            color: isTask ? c.textSub : (color.computeLuminance() > 0.62 ? c.textSub : c.onPrimary))),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
