import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../core/utils/rrule.dart';

/// 时间线中的一天：仅包含有日程/任务的日期（今天恒显示），并记录与上一个展示日期间隔的天数。
class TimelineDay {
  final DateTime day;
  final List<ScheduleItem> items;
  final int gapBefore;
  const TimelineDay({required this.day, required this.items, this.gapBefore = 0});

  bool get hasContent => items.isNotEmpty;
  DateTime get keyDate => DateTime(day.year, day.month, day.day);
}

class TimelineData {
  final List<TimelineDay> past; // 升序（较早 → 昨天）
  final TimelineDay today;
  final List<TimelineDay> future; // 升序（明天 → 较晚）
  const TimelineData({required this.past, required this.today, required this.future});

  int get contentDayCount =>
      past.length + future.length + (today.items.isEmpty ? 0 : 1);
  bool get hasOtherContent => past.isNotEmpty || future.isNotEmpty;
}

/// 以本地时区日期为键归并条目；重复规则最多展开 [_maxRecurrence] 次，避免每日重复拖慢界面。
const int _maxRecurrence = 4000;
const int _horizonDays = 36600; // ±100 年

/// 构建「仅内容日」时间线数据：
/// - 今天恒显示（承载当前时间标记与未排期任务）；其余日期仅在有日程或任务时出现；
/// - 非连续日期之间记录间隔天数，用于渲染「间隔 N 天」提示；
/// - 重复日程按本地墙上日期展开，单个规则最多 4000 次。
TimelineData buildTimelineData(List<ScheduleItem> items, DateTime anchor) {
  final today = DateTime(anchor.year, anchor.month, anchor.day);
  final minDay = DateTime(today.year, today.month, today.day - _horizonDays);
  final maxDay = DateTime(today.year, today.month, today.day + _horizonDays);
  final byDay = <int, List<ScheduleItem>>{};
  final undatedTasks = <ScheduleItem>[];

  void addToDay(DateTime day, ScheduleItem item) {
    final d = DateTime(day.year, day.month, day.day);
    if (d.isBefore(minDay) || d.isAfter(maxDay)) return;
    final key = d.millisecondsSinceEpoch;
    final list = byDay.putIfAbsent(key, () => <ScheduleItem>[]);
    if (!list.contains(item)) list.add(item);
  }

  void placeOccurrence(ScheduleItem item, DateTime start) {
    if (item.allDay) {
      final startDate = DateUtilsX.allDayDate(start);
      var endExclusive = DateUtilsX.allDayEndExclusive(item);
      if (!endExclusive.isAfter(startDate)) {
        endExclusive = DateTime(startDate.year, startDate.month, startDate.day + 1);
      }
      var d = startDate;
      var guard = 0;
      while (d.isBefore(endExclusive) && guard++ < 366) {
        addToDay(d, item);
        d = DateTime(d.year, d.month, d.day + 1);
      }
      return;
    }
    final s = DateUtilsX.local(start);
    final e = item.endAt != null ? DateUtilsX.local(item.endAt!) : null;
    var last = DateTime(s.year, s.month, s.day);
    if (e != null && e.isAfter(s)) {
      last = (e.hour == 0 && e.minute == 0 && e.second == 0 && e.millisecond == 0)
          ? DateTime(e.year, e.month, e.day - 1)
          : DateTime(e.year, e.month, e.day);
    }
    var d = DateTime(s.year, s.month, s.day);
    if (d.isAfter(last)) last = d;
    var guard = 0;
    while (!d.isAfter(last) && guard++ < 62) {
      addToDay(d, item);
      d = DateTime(d.year, d.month, d.day + 1);
    }
  }

  for (final item in items) {
    if (item.deleted) continue;
    final base = item.effectiveStart;
    if (base == null) {
      if (item.kind == ItemKind.task) undatedTasks.add(item);
      continue;
    }
    if (item.rrule == null || item.rrule!.isEmpty) {
      placeOccurrence(item, base);
      continue;
    }
    final baseDate = item.allDay ? DateUtilsX.allDayDate(base) : DateUtilsX.localDay(base);
    final occurrences = RRule.parse(item.rrule!).occurrences(
      baseDate,
      baseDate,
      maxDay,
      max: _maxRecurrence,
    );
    for (final occ in occurrences) {
      final delta = occ.difference(baseDate);
      final copy = item.copyWith(
        startAt: item.startAt?.add(delta),
        endAt: item.endAt?.add(delta),
        dueAt: item.dueAt?.add(delta),
      );
      placeOccurrence(copy, copy.effectiveStart!);
    }
  }

  int compareItems(ScheduleItem a, ScheduleItem b) {
    final sa = a.effectiveStart?.millisecondsSinceEpoch;
    final sb = b.effectiveStart?.millisecondsSinceEpoch;
    if (sa != null && sb != null && sa != sb) return sa.compareTo(sb);
    if ((sa == null) != (sb == null)) return sa == null ? 1 : -1;
    return a.title.compareTo(b.title);
  }

  for (final list in byDay.values) {
    list.sort(compareItems);
  }
  undatedTasks.sort((a, b) {
    if (a.isCompleted != b.isCompleted) return a.isCompleted ? 1 : -1;
    return a.title.compareTo(b.title);
  });

  final todayKey = today.millisecondsSinceEpoch;
  final todayItems = <ScheduleItem>[...?byDay[todayKey], ...undatedTasks];
  final keys = byDay.keys.where((k) => k != todayKey).toList()..sort();
  final allKeys = [...keys.where((k) => k < todayKey), todayKey, ...keys.where((k) => k > todayKey)];

  TimelineDay? prev;
  final past = <TimelineDay>[];
  var todayEntry = TimelineDay(day: today, items: todayItems);
  final future = <TimelineDay>[];
  for (final key in allKeys) {
    final day = DateTime.fromMillisecondsSinceEpoch(key);
    final gap = prev == null ? 0 : _daysBetween(prev.day, day);
    final entry = TimelineDay(
      day: day,
      items: key == todayKey ? todayItems : (byDay[key] ?? const <ScheduleItem>[]),
      gapBefore: gap,
    );
    if (key == todayKey) {
      todayEntry = entry;
    } else if (key < todayKey) {
      past.add(entry);
    } else {
      future.add(entry);
    }
    prev = entry;
  }
  return TimelineData(past: past, today: todayEntry, future: future);
}

int _daysBetween(DateTime a, DateTime b) => DateTime.utc(b.year, b.month, b.day)
    .difference(DateTime.utc(a.year, a.month, a.day))
    .inDays;

/// 统一时间线：一条可无限上下拖动的垂直时间轴，**仅显示有日程或任务的日期**（今天恒显示）。
/// - 以今天为原点居中，向上为过去、向下为将来（前后各约 100 年范围）；
/// - 非连续日期之间显示「间隔 N 天」提示，不再渲染空白日期；
/// - 今天节点显示当前时间与「今天」标记，未排期任务归入今天节点，可一键排入当天 09:00；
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
    final data = buildTimelineData(widget.items, widget.anchor);
    final now = DateTime.now();

    Widget dayWidget(TimelineDay entry, {required bool isToday}) => _TimelineDay(
          entry: entry,
          isToday: isToday,
          now: now,
          axisX: _axisX,
          c: c,
          colorOf: widget.colorOf,
          onItemTap: widget.onItemTap,
          onToggleDone: widget.onToggleDone,
          onScheduleTask: widget.onScheduleTask,
          emptyHint: isToday && !data.hasOtherContent ? '过去与将来暂无其他安排' : null,
        );

    return Stack(
      children: [
        CustomScrollView(
          key: const Key('timeline-scroll'),
          controller: _controller,
          center: const Key('timeline-today'),
          slivers: [
            // 过去：索引 0 紧邻今天（昨天），向上滚动查看更早的有内容日期
            SliverList(
              key: const Key('timeline-past'),
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final entry = data.past[data.past.length - 1 - i];
                  return dayWidget(entry, isToday: false);
                },
                childCount: data.past.length,
                addAutomaticKeepAlives: false,
              ),
            ),
            // 今天及将来：索引 0 为今天，向下滚动查看更晚的有内容日期
            SliverList(
              key: const Key('timeline-today'),
              delegate: SliverChildBuilderDelegate(
                (context, i) => i == 0
                    ? dayWidget(data.today, isToday: true)
                    : dayWidget(data.future[i - 1], isToday: false),
                childCount: 1 + data.future.length,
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
                      Text('仅显示有日程或任务的日期 · 上下拖动查看',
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
}

class _TimelineDay extends StatelessWidget {
  final TimelineDay entry;
  final bool isToday;
  final DateTime now;
  final double axisX;
  final ScheduleColors c;
  final Color Function(ScheduleItem) colorOf;
  final void Function(ScheduleItem) onItemTap;
  final void Function(ScheduleItem) onToggleDone;
  final void Function(ScheduleItem, DateTime) onScheduleTask;
  final String? emptyHint;

  const _TimelineDay({
    required this.entry,
    required this.isToday,
    required this.now,
    required this.axisX,
    required this.c,
    required this.colorOf,
    required this.onItemTap,
    required this.onToggleDone,
    required this.onScheduleTask,
    this.emptyHint,
  });

  DateTime get day => entry.day;
  List<ScheduleItem> get items => entry.items;
  bool get _isFuture => day.isAfter(DateUtilsX.localDay(now));

  String _gapLabel(int days) {
    if (days >= 365) {
      final years = days / 365;
      return years >= 2 ? '间隔 ${years.round()} 年' : '间隔 1 年';
    }
    return '间隔 $days 天';
  }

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
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (entry.gapBefore > 1)
              Padding(
                padding: const EdgeInsets.only(left: 20, top: 8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: c.surfaceAlt,
                    borderRadius: BorderRadius.circular(100),
                  ),
                  child: Text('⋯ ${_gapLabel(entry.gapBefore)}',
                      style: TextStyle(fontSize: 10, color: c.textSub)),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 10),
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
                                color: colorOf(item),
                                c: c,
                                past: _isFuture ? false : day.isBefore(DateUtilsX.localDay(now)),
                                onTap: () => onItemTap(item),
                                onToggleDone: () => onToggleDone(item),
                                onScheduleToday: item.effectiveStart == null
                                    ? () => onScheduleTask(
                                        item, DateTime(now.year, now.month, now.day, 9))
                                    : null,
                              ),
                            ),
                          if (emptyHint != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 4, bottom: 6),
                              child: Text(emptyHint!, style: TextStyle(fontSize: 11, color: c.textSub)),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _TimelineCard extends StatelessWidget {
  final ScheduleItem item;
  final Color color;
  final ScheduleColors c;
  final bool past;
  final VoidCallback onTap;
  final VoidCallback onToggleDone;
  final VoidCallback? onScheduleToday;

  const _TimelineCard({
    required this.item,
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
