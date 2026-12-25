import 'dart:async';

import 'package:flutter/gestures.dart' show PointerScrollEvent, PointerSignalEvent;
import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/common.dart';
import 'calendar_shared.dart';

/// v0.1.1 月视图：纵向 [PageView] 无缝翻月（上滑下月、下滑上月）。
///
/// 每页按可用高度等分 6 行，不再使用固定单元格高度，自动适配手机/桌面；
/// 单元格内容随行高自适应（多行日程 → 单行日程 → 彩色圆点），避免溢出。
class MonthView extends StatefulWidget {
  final DateTime anchor;
  final List<ScheduleItem> items;
  final int weekStart;
  final bool compact;
  final void Function(DateTime day) onDayTap;
  final void Function(ScheduleItem item) onItemTap;
  final void Function(ScheduleItem item) onToggleDone;
  final Color Function(ScheduleItem) colorOf;
  final ValueChanged<DateTime>? onAnchorChanged;

  const MonthView({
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
  State<MonthView> createState() => _MonthViewState();
}

class _MonthViewState extends State<MonthView> {
  static const int _baseYear = 1900;
  static const int _pageCount = 3600; // 1900-01 .. 2199-12

  late final PageController _controller;
  late int _page;
  bool _wheelLocked = false;
  Timer? _wheelTimer;

  int _pageFor(DateTime d) =>
      ((d.year - _baseYear) * 12 + (d.month - 1)).clamp(0, _pageCount - 1);

  DateTime _monthForPage(int page) =>
      DateTime(_baseYear + page ~/ 12, page % 12 + 1, 1);

  @override
  void initState() {
    super.initState();
    _page = _pageFor(widget.anchor);
    _controller = PageController(initialPage: _page);
  }

  @override
  void didUpdateWidget(covariant MonthView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final currentMonth = _monthForPage(_page);
    final target = _pageFor(widget.anchor);
    if (target != _page ||
        currentMonth.year != widget.anchor.year ||
        currentMonth.month != widget.anchor.month) {
      _page = target;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_controller.hasClients) return;
        if (_controller.page?.round() != target) _controller.jumpToPage(target);
      });
    }
  }

  @override
  void dispose() {
    _wheelTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onPageChanged(int page) {
    _page = page;
    final month = _monthForPage(page);
    final lastDay = DateTime(month.year, month.month + 1, 0).day;
    final day = widget.anchor.day > lastDay ? lastDay : widget.anchor.day;
    final next = DateTime(month.year, month.month, day);
    if (next.year != widget.anchor.year ||
        next.month != widget.anchor.month ||
        next.day != widget.anchor.day) {
      widget.onAnchorChanged?.call(next);
    }
  }

  void _animateRelative(int delta) {
    if (!_controller.hasClients) return;
    final current = _controller.page?.round() ?? _page;
    final target = (current + delta).clamp(0, _pageCount - 1);
    if (target == current) return;
    _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final dy = event.scrollDelta.dy;
    if (dy.abs() < 2) return;
    if (_wheelLocked) return;
    _wheelLocked = true;
    _animateRelative(dy > 0 ? 1 : -1);
    _wheelTimer?.cancel();
    _wheelTimer = Timer(const Duration(milliseconds: 240), () {
      if (mounted) _wheelLocked = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return Column(
      children: [
        Row(
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      '周${DateUtilsX.weekdayShort(((widget.weekStart - 1 + i) % 7) + 1)}',
                      style: TextStyle(fontSize: 11, color: c.textSub),
                    ),
                  ),
                ),
              ),
          ],
        ),
        Expanded(
          child: Listener(
            onPointerSignal: _onPointerSignal,
            child: ScrollConfiguration(
              behavior: const CalendarDragScrollBehavior(),
              child: PageView.builder(
                key: const Key('month-pageview'),
                controller: _controller,
                scrollDirection: Axis.vertical,
                itemCount: _pageCount,
                onPageChanged: _onPageChanged,
                physics: const PageScrollPhysics(parent: ClampingScrollPhysics()),
                itemBuilder: (_, page) => _MonthPage(
                  month: _monthForPage(page),
                  items: widget.items,
                  weekStart: widget.weekStart,
                  compact: widget.compact,
                  onDayTap: widget.onDayTap,
                  onItemTap: widget.onItemTap,
                  onToggleDone: widget.onToggleDone,
                  colorOf: widget.colorOf,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MonthPage extends StatelessWidget {
  final DateTime month;
  final List<ScheduleItem> items;
  final int weekStart;
  final bool compact;
  final void Function(DateTime day) onDayTap;
  final void Function(ScheduleItem item) onItemTap;
  final void Function(ScheduleItem item) onToggleDone;
  final Color Function(ScheduleItem) colorOf;

  const _MonthPage({
    required this.month,
    required this.items,
    required this.weekStart,
    required this.compact,
    required this.onDayTap,
    required this.onItemTap,
    required this.onToggleDone,
    required this.colorOf,
  });

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final first = DateTime(month.year, month.month, 1);
    final gridStart = DateUtilsX.startOfWeek(first, weekStart: weekStart);
    final days = List.generate(42, (i) => DateUtilsX.addDays(gridStart, i));
    final expanded = expandForDays(items, days.first, days.last);
    final dayItems = days.map((d) => itemsOnDayFromExpanded(expanded, d)).toList();
    final now = DateTime.now();

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final rowHeight = constraints.maxHeight / 6;
          return Column(
            children: [
              for (var r = 0; r < 6; r++)
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var col = 0; col < 7; col++)
                        Expanded(
                          child: _MonthDayCell(
                            day: days[r * 7 + col],
                            inMonth: days[r * 7 + col].month == month.month,
                            isToday: DateUtilsX.isSameDay(days[r * 7 + col], now),
                            dayItems: dayItems[r * 7 + col],
                            rowHeight: rowHeight,
                            compact: compact,
                            c: c,
                            onTap: () => onDayTap(days[r * 7 + col]),
                            onItemTap: onItemTap,
                            onToggleDone: onToggleDone,
                            colorOf: colorOf,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _MonthDayCell extends StatelessWidget {
  final DateTime day;
  final bool inMonth;
  final bool isToday;
  final List<ScheduleItem> dayItems;
  final double rowHeight;
  final bool compact;
  final ScheduleColors c;
  final VoidCallback onTap;
  final void Function(ScheduleItem item) onItemTap;
  final void Function(ScheduleItem item) onToggleDone;
  final Color Function(ScheduleItem) colorOf;

  const _MonthDayCell({
    required this.day,
    required this.inMonth,
    required this.isToday,
    required this.dayItems,
    required this.rowHeight,
    required this.compact,
    required this.c,
    required this.onTap,
    required this.onItemTap,
    required this.onToggleDone,
    required this.colorOf,
  });

  @override
  Widget build(BuildContext context) {
    // 固定占用：上下内边距 6 + 日期圆 22 + 间距 2 = 30；每条紧凑日程约 24 高
    final maxTiles = ((rowHeight - 30) / 24).floor().clamp(0, 3).toInt();
    final overflow = dayItems.length > maxTiles;
    final reserve = overflow && maxTiles >= 2 ? 12.0 : 0.0;
    final effectiveTiles = maxTiles >= 2
        ? ((rowHeight - 30 - reserve) / 24).floor().clamp(0, maxTiles).toInt()
        : maxTiles;
    final showOverflow = dayItems.length > effectiveTiles && effectiveTiles >= 2;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.all(1),
        padding: const EdgeInsets.fromLTRB(3, 3, 3, 2),
        clipBehavior: Clip.hardEdge,
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(6),
          border: isToday ? Border.all(color: c.primary, width: 1.5) : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isToday ? c.primary : null,
                    shape: BoxShape.circle,
                  ),
                  child: Text(
                    '${day.day}',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                      color: isToday ? c.onPrimary : (inMonth ? c.text : c.textSub),
                    ),
                  ),
                ),
                if (effectiveTiles == 0 && dayItems.isNotEmpty) ...[
                  const SizedBox(width: 3),
                  Expanded(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final item in dayItems.take(3))
                          Container(
                            width: 4,
                            height: 4,
                            margin: const EdgeInsets.only(right: 2),
                            decoration: BoxDecoration(
                              color: colorOf(item),
                              shape: BoxShape.circle,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
            if (effectiveTiles > 0) const SizedBox(height: 1),
            for (final item in dayItems.take(effectiveTiles))
              ScheduleTile(
                item: item,
                color: colorOf(item),
                compact: true,
                onTap: () => onItemTap(item),
                onToggleDone: item.kind == ItemKind.task ? () => onToggleDone(item) : null,
              ),
            if (showOverflow)
              Text(
                '+${dayItems.length - effectiveTiles}',
                style: TextStyle(fontSize: 8, color: c.textSub, height: 1.1),
              ),
          ],
        ),
      ),
    );
  }
}
