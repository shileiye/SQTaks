import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/common.dart';
import 'calendar_shared.dart';
import 'edge_scroll_detector.dart';

/// v0.1.1 周视图：00:00–24:00 完整纵轴 + 跨天事件按日切片 + 边界无缝翻周。
///
/// 边界语义（保持周一至周日 7 列不变）：
/// - 顶部 00:00 继续下拉：进入上一周并落到新一周底部（周日 24:00 侧），衔接「周一的上一天」；
/// - 底部 24:00 继续上滑：进入下一周并落到新一周顶部（周一 00:00 侧），衔接「周日的下一天」；
/// - 注意本组件内部维护当前显示锚点，外部按钮/日期选择器改变 `anchor` 时重新定位默认滚动位置。
class WeekView extends StatefulWidget {
  final DateTime anchor;
  final List<ScheduleItem> items;
  final int weekStart;
  final bool compact;
  final void Function(DateTime day) onDayTap;
  final void Function(ScheduleItem item) onItemTap;
  final void Function(ScheduleItem item) onToggleDone;
  final Color Function(ScheduleItem) colorOf;
  final ValueChanged<DateTime>? onAnchorChanged;

  const WeekView({
    super.key,
    required this.anchor,
    required this.items,
    required this.weekStart,
    required this.compact,
    required this.onDayTap,
    required this.onItemTap,
    required this.onToggleDone,
    required this.colorOf,
    this.onAnchorChanged,
  });

  @override
  State<WeekView> createState() => _WeekViewState();
}

class _WeekViewState extends State<WeekView> {
  static const double _hourHeight = 56;
  static const double _vPad = 30;
  static const int _hours = 24;

  late DateTime _anchor;
  late final ScrollController _scroll;
  double _gutter = 44;

  @override
  void initState() {
    super.initState();
    _anchor = widget.anchor;
    _scroll = ScrollController();
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToDefault());
  }

  @override
  void didUpdateWidget(covariant WeekView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final externalChanged = !_sameDay(widget.anchor, oldWidget.anchor);
    if (externalChanged && !_sameDay(widget.anchor, _anchor)) {
      _anchor = widget.anchor;
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToDefault());
    } else if (!_sameDay(widget.anchor, _anchor)) {
      _anchor = widget.anchor;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  double get _totalHeight => _hours * _hourHeight;

  void _jumpToDefault() {
    if (!mounted || !_scroll.hasClients) return;
    final now = DateTime.now();
    final days = DateUtilsX.weekDays(_anchor, weekStart: widget.weekStart);
    double target;
    if (days.any((d) => DateUtilsX.isSameDay(d, now))) {
      final minutes = ((now.hour - 1) * 60 + now.minute).clamp(0, 23 * 60 + 59);
      target = _vPad + minutes / 60 * _hourHeight;
    } else {
      target = 8 * _hourHeight;
    }
    _scroll.jumpTo(target.clamp(0.0, _scroll.position.maxScrollExtent));
  }

  void _shiftWeek(int direction) {
    final next = DateUtilsX.addDays(_anchor, 7 * direction);
    setState(() => _anchor = next);
    widget.onAnchorChanged?.call(next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = direction > 0 ? 0.0 : _scroll.position.maxScrollExtent;
      _scroll.jumpTo(target);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    _gutter = widget.compact ? 44 : 56;
    final days = DateUtilsX.weekDays(_anchor, weekStart: widget.weekStart);
    final expanded = expandForDays(widget.items, days.first, days.last);
    final dayItems = days.map((d) => itemsOnDayFromExpanded(expanded, d)).toList();
    final now = DateTime.now();

    return Column(
      children: [
        // 星期表头
        Row(
          children: [
            SizedBox(width: _gutter, height: 56),
            for (var i = 0; i < 7; i++)
              Expanded(
                child: _DayHeader(
                  day: days[i],
                  selected: DateUtilsX.isSameDay(days[i], now),
                  c: c,
                  compact: widget.compact,
                  onTap: () => widget.onDayTap(days[i]),
                ),
              ),
          ],
        ),
        // 全天行（固定，不随 24h 网格滚动）
        Container(
          constraints: const BoxConstraints(minHeight: 36),
          decoration: BoxDecoration(
            color: c.surface,
            border: Border(bottom: BorderSide(color: c.divider)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: _gutter,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Center(
                    child: Text('全天', style: TextStyle(fontSize: 10, color: c.textSub)),
                  ),
                ),
              ),
              for (var i = 0; i < 7; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final e in dayItems[i].where((e) => e.allDay).take(2))
                          ScheduleTile(
                            item: e,
                            color: widget.colorOf(e),
                            compact: true,
                            onTap: () => widget.onItemTap(e),
                          ),
                        if (dayItems[i].where((e) => e.allDay).length > 2)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              '+${dayItems[i].where((e) => e.allDay).length - 2}',
                              style: TextStyle(fontSize: 9, color: c.textSub),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        // 24 小时时间网格
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: ScrollConfiguration(
                  behavior: const CalendarDragScrollBehavior(),
                  child: EdgeScrollDetector(
                    controller: _scroll,
                    onShift: _shiftWeek,
                    child: SingleChildScrollView(
                      key: const Key('week-scroll'),
                      controller: _scroll,
                      physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: _vPad),
                        child: SizedBox(
                        height: _totalHeight,
                        child: Row(
                          children: [
                            SizedBox(
                              width: _gutter,
                              child: Column(
                                children: [
                                  for (var h = 0; h < _hours; h++)
                                    SizedBox(
                                      height: _hourHeight,
                                      child: Align(
                                        alignment: Alignment.topRight,
                                        child: Padding(
                                          padding: const EdgeInsets.only(top: 4, right: 6),
                                          child: Text(
                                            '${h.toString().padLeft(2, '0')}:00',
                                            style: TextStyle(fontSize: 10, color: c.textSub),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: Row(
                                children: [
                                  for (var i = 0; i < 7; i++)
                                    Expanded(
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () => widget.onDayTap(days[i]),
                                        child: Container(
                                          height: _totalHeight,
                                          decoration: BoxDecoration(
                                            color: c.surface,
                                            border: Border(
                                              right: BorderSide(
                                                color: c.divider.withValues(alpha: 0.6),
                                              ),
                                            ),
                                          ),
                                          child: Stack(
                                            clipBehavior: Clip.hardEdge,
                                            children: [
                                              for (var h = 0; h <= _hours; h++)
                                                Positioned(
                                                  top: h * _hourHeight,
                                                  left: 0,
                                                  right: 0,
                                                  child: Divider(
                                                    height: 1,
                                                    color: c.divider.withValues(alpha: 0.6),
                                                  ),
                                                ),
                                              ...dayItems[i]
                                                  .where((e) => !e.allDay && e.effectiveStart != null)
                                                  .map((item) => _positionedEvent(context, item, days[i], c))
                                                  .whereType<Positioned>(),
                                              if (DateUtilsX.isSameDay(days[i], now))
                                                Positioned(
                                                  top: (now.hour + now.minute / 60) * _hourHeight,
                                                  left: 0,
                                                  right: 0,
                                                  child: Container(height: 2, color: c.danger),
                                                ),
                                            ],
                                          ),
                                        ),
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
                  ),
                ),
              ),
              // 顶部/底部越界提示：仅当滚动到对应边缘时出现
              Positioned(
                top: 5,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: EdgeHint(
                    controller: _scroll,
                    atTop: true,
                    text: '继续下拉 · 查看上一周',
                    color: c.text,
                    background: c.surface,
                    border: c.divider,
                  ),
                ),
              ),
              Positioned(
                bottom: 5,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: EdgeHint(
                    controller: _scroll,
                    atTop: false,
                    text: '继续上滑 · 衔接下一周 00:00',
                    color: c.onPrimary,
                    background: c.primary,
                    border: c.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 将事件裁剪到 [day, day+1) 内，跨天续段从 00:00 或到 24:00 显示，首尾衔接。
  Positioned? _positionedEvent(BuildContext context, ScheduleItem item, DateTime day, ScheduleColors c) {
    final rawStart = DateUtilsX.local(item.effectiveStart!);
    final rawEnd = item.endAt != null
        ? DateUtilsX.local(item.endAt!)
        : rawStart.add(const Duration(minutes: 30));
    final dayStart = DateTime(day.year, day.month, day.day);
    final dayEnd = DateTime(day.year, day.month, day.day + 1);
    final startsBefore = rawStart.isBefore(dayStart);
    final endsAfter = rawEnd.isAfter(dayEnd);
    var segStart = startsBefore ? dayStart : rawStart;
    var segEnd = endsAfter ? dayEnd : rawEnd;
    if (!segEnd.isAfter(segStart)) {
      // 结束时间无效时至少给出 30 分钟可视化高度
      segEnd = segStart.add(const Duration(minutes: 30));
      if (segEnd.isAfter(dayEnd)) segEnd = dayEnd;
    }
    final topMinutes = segStart.difference(dayStart).inMinutes;
    if (topMinutes < 0 || topMinutes >= _hours * 60) return null;
    final durationMinutes = segEnd.difference(segStart).inMinutes.clamp(15, _hours * 60).toDouble();
    final top = topMinutes / 60 * _hourHeight;
    final height = (durationMinutes / 60 * _hourHeight - 2).clamp(22.0, _totalHeight).toDouble();
    final color = widget.colorOf(item);
    final isTask = item.kind == ItemKind.task;
    final fg = isTask ? c.text : (color.computeLuminance() > 0.62 ? c.text : c.onPrimary);
    final fgSub = isTask ? c.textSub : (color.computeLuminance() > 0.62 ? c.textSub : c.onPrimary);
    final radius = BorderRadius.only(
      topLeft: Radius.circular(startsBefore ? 0 : 6),
      topRight: Radius.circular(startsBefore ? 0 : 6),
      bottomLeft: Radius.circular(endsAfter ? 0 : 6),
      bottomRight: Radius.circular(endsAfter ? 0 : 6),
    );
    String timeLabel() {
      String fmt(DateTime t, bool end) {
        if (end && t.isAtSameMomentAs(dayEnd)) return '24:00';
        return DateUtilsX.hm(t);
      }
      return '${fmt(segStart, false)} - ${fmt(segEnd, true)}';
    }

    return Positioned(
      top: top,
      left: 3,
      right: 3,
      height: height,
      child: InkWell(
        onTap: () => widget.onItemTap(item),
        borderRadius: radius,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
          decoration: BoxDecoration(
            color: isTask ? c.surfaceAlt : color,
            borderRadius: radius,
            border: isTask ? Border.all(color: c.primary.withValues(alpha: 0.75)) : null,
          ),
          child: ClipRect(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: widget.compact ? 9 : 11,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
                if (height > 40)
                  Text(
                    timeLabel(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 9, color: fgSub),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DayHeader extends StatelessWidget {
  final DateTime day;
  final bool selected;
  final ScheduleColors c;
  final bool compact;
  final VoidCallback onTap;

  const _DayHeader({
    required this.day,
    required this.selected,
    required this.c,
    required this.compact,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '周${DateUtilsX.weekdayShort(day.weekday)}',
              style: TextStyle(fontSize: 11, color: selected ? c.primary : c.textSub),
            ),
            const SizedBox(height: 4),
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? c.primary : Colors.transparent,
                shape: BoxShape.circle,
              ),
              child: Text(
                '${day.day}',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: selected ? c.onPrimary : c.text,
                ),
              ),
            ),
          ],
        ),
      );
}
