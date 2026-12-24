import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../calendar/calendar_view.dart';

/// 统一时间线：一条可无限上下拖动的垂直时间轴，按天展示过去、现在与将来的全部日程和任务。
/// - 以今天为原点，向前 / 向后各约 100 年（惰性构建，滚动无上限感知）；
/// - 今天节点显示当前时间与「今天」标记，未排期任务归入今天节点的待排区，可一键排入当天 09:00；
/// - 任意日程/任务可点击打开编辑，任务可直接勾选完成。
class TimelineView extends StatefulWidget {
  final DateTime anchor; // 用于测试注入「今天」，默认当前时间
  final List<ScheduleItem> items;
  final void Function(ScheduleItem) onItemTap;
  final void Function(ScheduleItem) onToggleDone;
  final void Function(ScheduleItem item, DateTime newStart) onScheduleTask;
  final Color Function(ScheduleItem) colorOf;

  const TimelineView({
    super.key,
    required this.anchor,
    required this.items,
    required this.onItemTap,
    required this.onToggleDone,
    required this.onScheduleTask,
    required this.colorOf,
  });

  @override
  State<TimelineView> createState() => _TimelineViewState();
}

class _TimelineViewState extends State<TimelineView> {
  static const int _halfRangeDays = 36600; // ±100 年，惰性按需构建
  static const double _axisX = 80;
  final ScrollController _controller = ScrollController();
  bool _awayFromNow = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onScroll);
  }

  @override
  void dispose() {
    _controller.removeListener(_onScroll);
    _controller.dispose();
    super.dispose();
  }

  void _onScroll() {
    final away = _controller.offset.abs() > 40;
    if (away != _awayFromNow && mounted) setState(() => _awayFromNow = away);
  }

  Future<void> _backToNow() async {
    if (!_controller.hasClients) return;
    await _controller.animateTo(0,
        duration: const Duration(milliseconds: 320), curve: Curves.easeOutCubic);
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final today = DateUtilsX.localDay(widget.anchor);
    final now = DateTime.now();

    return Stack(
      children: [
        CustomScrollView(
          key: const Key('timeline-scroll'),
          controller: _controller,
          center: const Key('timeline-today'),
          slivers: [
            // 过去：索引 0 紧邻今天（昨天），向上无限延伸
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final day = DateTime(today.year, today.month, today.day - (i + 1));
                  return _TimelineDay(
                    day: day,
                    items: _itemsOn(day),
                    isToday: false,
                    now: now,
                    axisX: _axisX,
                    c: c,
                    colorOf: widget.colorOf,
                    onItemTap: widget.onItemTap,
                    onToggleDone: widget.onToggleDone,
                    onScheduleTask: widget.onScheduleTask,
                  );
                },
                childCount: _halfRangeDays,
                addAutomaticKeepAlives: false,
              ),
            ),
            // 今天及将来：索引 0 为今天，向下无限延伸
            SliverList(
              key: const Key('timeline-today'),
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final day = DateTime(today.year, today.month, today.day + i);
                  return _TimelineDay(
                    day: day,
                    items: _itemsOn(day),
                    isToday: i == 0,
                    now: now,
                    axisX: _axisX,
                    c: c,
                    colorOf: widget.colorOf,
                    onItemTap: widget.onItemTap,
                    onToggleDone: widget.onToggleDone,
                    onScheduleTask: widget.onScheduleTask,
                  );
                },
                childCount: _halfRangeDays + 1,
                addAutomaticKeepAlives: false,
              ),
            ),
          ],
        ),
        // 顶部图例
        Positioned(
          top: 10,
          left: 16,
          right: 16,
          child: IgnorePointer(
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: c.surface.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(100),
                    border: Border.all(color: c.divider),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.timeline, size: 13, color: c.primary),
                      const SizedBox(width: 5),
                      Text('垂直时间轴 · 上下拖动查看过去与将来',
                          style: TextStyle(fontSize: 10, color: c.textSub)),
                    ],
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                  decoration: BoxDecoration(
                    color: c.surface.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(100),
                    border: Border.all(color: c.divider),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.event, size: 12, color: c.primary),
                    const SizedBox(width: 3),
                    Text('日程', style: TextStyle(fontSize: 10, color: c.textSub)),
                    const SizedBox(width: 8),
                    Icon(Icons.task_alt, size: 12, color: c.textSub),
                    const SizedBox(width: 3),
                    Text('任务', style: TextStyle(fontSize: 10, color: c.textSub)),
                  ]),
                ),
              ],
            ),
          ),
        ),
        if (_awayFromNow)
          Positioned(
            right: 20,
            bottom: 20,
            child: FilledButton.icon(
              key: const Key('timeline-back-now'),
              onPressed: _backToNow,
              icon: const Icon(Icons.my_location, size: 16),
              label: const Text('回到现在'),
              style: FilledButton.styleFrom(
                backgroundColor: c.primary,
                foregroundColor: c.onPrimary,
                elevation: 3,
              ),
            ),
          ),
      ],
    );
  }

  List<ScheduleItem> _itemsOn(DateTime day) {
    final list = itemsOnDay(widget.items, day);
    // 无日期任务归入今天节点，便于在时间轴中统一处理
    if (DateUtilsX.isSameDay(day, DateUtilsX.localDay(widget.anchor))) {
      final undated = widget.items
          .where((i) => i.kind == ItemKind.task && i.effectiveStart == null)
          .toList()
        ..sort((a, b) => (a.isCompleted ? 1 : 0).compareTo(b.isCompleted ? 1 : 0));
      return [...list, ...undated];
    }
    return list;
  }
}

class _TimelineDay extends StatelessWidget {
  final DateTime day;
  final List<ScheduleItem> items;
  final bool isToday;
  final DateTime now;
  final double axisX;
  final ScheduleColors c;
  final Color Function(ScheduleItem) colorOf;
  final void Function(ScheduleItem) onItemTap;
  final void Function(ScheduleItem) onToggleDone;
  final void Function(ScheduleItem, DateTime) onScheduleTask;

  const _TimelineDay({
    required this.day,
    required this.items,
    required this.isToday,
    required this.now,
    required this.axisX,
    required this.c,
    required this.colorOf,
    required this.onItemTap,
    required this.onToggleDone,
    required this.onScheduleTask,
  });

  bool get _isFuture => day.isAfter(DateUtilsX.localDay(now));

  @override
  Widget build(BuildContext context) {
    final dateLabel = '${day.month}月${day.day}日';
    final weekday = '周${DateUtilsX.weekdayShort(day.weekday)}';
    final yearLabel = day.year.toString();
    final dotColor = isToday ? c.primary : (items.isEmpty ? c.divider : c.textSub);
    return Stack(
      children: [
        // 贯通全天的垂直时间轴线
        Positioned(
          left: axisX - 1,
          top: 0,
          bottom: 0,
          child: Container(width: 2, color: c.divider.withValues(alpha: 0.85)),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: axisX - 10,
                child: Padding(
                  padding: const EdgeInsets.only(right: 8, top: 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(dateLabel,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: isToday ? FontWeight.w800 : FontWeight.w600,
                              color: isToday ? c.primary : (_isFuture ? c.text : c.textSub))),
                      const SizedBox(height: 1),
                      Text('$weekday · $yearLabel',
                          style: TextStyle(fontSize: 9, color: c.textSub)),
                    ],
                  ),
                ),
              ),
              // 节点圆点（圆心位于 axisX）
              SizedBox(
                width: 20,
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Center(
                    child: Container(
                      width: isToday ? 12 : 8,
                      height: isToday ? 12 : 8,
                      decoration: BoxDecoration(
                        color: isToday ? c.primary : c.surface,
                        shape: BoxShape.circle,
                        border: Border.all(color: dotColor, width: isToday ? 2 : 1.5),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: 16, left: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (isToday)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: c.primary.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(100),
                              ),
                              child: Text('今天',
                                  style: TextStyle(
                                      fontSize: 10, fontWeight: FontWeight.w700, color: c.primary)),
                            ),
                          if (isToday) const SizedBox(width: 6),
                          Text('${items.length} 项',
                              style: TextStyle(fontSize: 10, color: c.textSub)),
                          if (isToday) ...[
                            const SizedBox(width: 8),
                            Icon(Icons.schedule, size: 11, color: c.danger),
                            const SizedBox(width: 3),
                            Text('现在 ${DateUtilsX.hm(now)}',
                                style: TextStyle(
                                    fontSize: 10, fontWeight: FontWeight.w600, color: c.danger)),
                          ],
                        ],
                      ),
                      if (isToday) ...[
                        const SizedBox(height: 4),
                        Container(height: 1.5, color: c.danger.withValues(alpha: 0.7)),
                      ],
                      const SizedBox(height: 6),
                      if (items.isEmpty && !isToday)
                        Padding(
                          padding: const EdgeInsets.only(top: 2, bottom: 6),
                          child: Text('——', style: TextStyle(fontSize: 11, color: c.divider)),
                        ),
                      if (items.isEmpty && isToday)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Text('今天还没有安排',
                              style: TextStyle(fontSize: 11, color: c.textSub)),
                        ),
                      for (final item in items)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: _TimelineCard(
                            item: item,
                            day: day,
                            color: colorOf(item),
                            c: c,
                            past: _isFuture ? false : day.isBefore(DateUtilsX.localDay(now)),
                            onTap: () => onItemTap(item),
                            onToggleDone: () => onToggleDone(item),
                            onScheduleToday: item.effectiveStart == null
                                ? () => onScheduleTask(
                                    item,
                                    DateTime(now.year, now.month, now.day, 9))
                                : null,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TimelineCard extends StatelessWidget {
  final ScheduleItem item;
  final DateTime day;
  final Color color;
  final ScheduleColors c;
  final bool past;
  final VoidCallback onTap;
  final VoidCallback onToggleDone;
  final VoidCallback? onScheduleToday;

  const _TimelineCard({
    required this.item,
    required this.day,
    required this.color,
    required this.c,
    required this.past,
    required this.onTap,
    required this.onToggleDone,
    this.onScheduleToday,
  });

  @override
  Widget build(BuildContext context) {
    final isTask = item.kind == ItemKind.task;
    final start = item.effectiveStart;
    String timeLabel;
    if (start == null) {
      timeLabel = '未排期';
    } else if (item.allDay) {
      timeLabel = '全天';
    } else {
      final s = DateUtilsX.local(start);
      final e = item.endAt != null ? DateUtilsX.local(item.endAt!) : null;
      timeLabel = e != null && e.isAfter(s)
          ? '${DateUtilsX.hm(s)} - ${DateUtilsX.hm(e)}'
          : DateUtilsX.hm(s);
    }
    return Opacity(
      opacity: past && !isTask ? 0.78 : 1,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: isTask ? c.surfaceAlt : c.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: isTask ? c.primary.withValues(alpha: 0.45) : c.divider),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 4,
                height: 34,
                decoration: BoxDecoration(
                    color: isTask ? c.primary : color,
                    borderRadius: BorderRadius.circular(3)),
              ),
              const SizedBox(width: 8),
              if (isTask)
                Padding(
                  padding: const EdgeInsets.only(right: 4, top: 1),
                  child: InkWell(
                    onTap: onToggleDone,
                    borderRadius: BorderRadius.circular(4),
                    child: Icon(
                      item.isCompleted ? Icons.check_box : Icons.check_box_outline_blank,
                      size: 16,
                      color: item.isCompleted ? c.success : c.primary,
                    ),
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                        decoration: item.isCompleted ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: (isTask ? c.primary : color).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(isTask ? '任务' : '日程',
                              style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w600,
                                  color: isTask ? c.primary : c.textSub)),
                        ),
                        const SizedBox(width: 6),
                        Icon(isTask ? Icons.flag_outlined : Icons.schedule,
                            size: 11, color: c.textSub),
                        const SizedBox(width: 2),
                        Flexible(
                          child: Text(timeLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 10, color: c.textSub)),
                        ),
                        if (item.location.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Icon(Icons.place_outlined, size: 11, color: c.textSub),
                          Flexible(
                            child: Text(item.location,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 10, color: c.textSub)),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              if (onScheduleToday != null)
                IconButton(
                  tooltip: '排入今天 09:00',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                  icon: Icon(Icons.play_arrow, size: 18, color: c.primary),
                  onPressed: onScheduleToday,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
