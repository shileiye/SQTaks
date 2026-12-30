import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import 'calendar_shared.dart';
import 'edge_scroll_detector.dart';

/// v0.1.1 年视图：自适应高度的月份卡片年历。
///
/// - 固定周一至周日 7 列，带星期表头，月份 1 日按星期偏移对齐；
/// - 卡片高度按可用宽度/日期格尺寸精确计算（最多 6 行），保证 21 日之后所有日期完整显示；
/// - 纵向滚动内容，顶部继续下拉看去年、底部继续上滑看明年，切年后落到对侧边界。
class YearView extends StatefulWidget {
  final DateTime anchor;
  final List<ScheduleItem> items;
  final bool compact;
  final Color Function(ScheduleItem) colorOf;
  final void Function(DateTime day) onDayTap;
  final ValueChanged<DateTime>? onOpenMonth;
  final ValueChanged<DateTime>? onAnchorChanged;

  const YearView({
    super.key,
    required this.anchor,
    required this.items,
    required this.compact,
    required this.colorOf,
    required this.onDayTap,
    this.onOpenMonth,
    this.onAnchorChanged,
  });

  @override
  State<YearView> createState() => _YearViewState();
}

class _YearViewState extends State<YearView> {
  late int _year;
  late final ScrollController _scroll;

  @override
  void initState() {
    super.initState();
    _year = widget.anchor.year;
    _scroll = ScrollController();
  }

  @override
  void didUpdateWidget(covariant YearView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final externalChanged = widget.anchor.year != oldWidget.anchor.year;
    if (externalChanged && widget.anchor.year != _year) {
      _year = widget.anchor.year;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    } else if (widget.anchor.year != _year) {
      _year = widget.anchor.year;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  DateTime _anchorForYear(int year) {
    final m = widget.anchor.month;
    final lastDay = DateTime(year, m + 1, 0).day;
    final d = widget.anchor.day > lastDay ? lastDay : widget.anchor.day;
    return DateTime(year, m, d);
  }

  void _shiftYear(int direction) {
    final nextYear = _year + direction;
    setState(() => _year = nextYear);
    widget.onAnchorChanged?.call(_anchorForYear(nextYear));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = direction > 0 ? 0.0 : _scroll.position.maxScrollExtent;
      _scroll.jumpTo(target);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final today = DateTime.now();

    // 全年重复规则只展开一次，逐日计数预计算（O(1) 查询月份卡片）
    final expanded = expandForDays(widget.items, DateTime(_year, 1, 1), DateTime(_year, 12, 31));
    final dayCounts = <int, int>{};
    final monthTotals = List<int>.filled(13, 0);
    var maxCount = 0;
    for (var m = 1; m <= 12; m++) {
      final dim = DateTime(_year, m + 1, 0).day;
      for (var d = 1; d <= dim; d++) {
        final day = DateTime(_year, m, d);
        final n = itemsOnDayFromExpanded(expanded, day).length;
        if (n <= 0) continue;
        dayCounts[dayKey(day)] = n;
        monthTotals[m] += n;
        if (n > maxCount) maxCount = n;
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPad = width >= 820 ? 20.0 : 12.0;
        final gap = width >= 820 ? 16.0 : 10.0;
        final cols = width >= 1160
            ? 4
            : width >= 820
                ? 3
                : width >= 360
                    ? 2
                    : 1;
        final cardWidth = (width - horizontalPad * 2 - gap * (cols - 1)) / cols;
        final cardInnerWidth = cardWidth - 20; // 卡片左右内边距 10
        final cellWidth = cardInnerWidth / 7;
        final cellHeight = (cellWidth * 0.86).clamp(16.0, 30.0).toDouble();
        final titleHeight = width >= 820 ? 20.0 : 17.0;
        final weekHeight = width >= 820 ? 16.0 : 14.0;
        // 上下内边距 20 + 边框 2 + 标题 + 间距 4 + 星期表头 + 间距 2 + 固定按 6 行预留高度
        final cardHeight = 22.0 + titleHeight + 4 + weekHeight + 2 + cellHeight * 6;
        final titleFont = width >= 820 ? 14.0 : 12.0;
        final weekFont = (cellWidth * 0.42).clamp(8.0, 10.0).toDouble();
        final dayFont = (cellWidth * 0.42).clamp(8.5, 11.5).toDouble();

        return Stack(
          children: [
            Positioned.fill(
              child: ScrollConfiguration(
                behavior: const CalendarDragScrollBehavior(),
                child: EdgeScrollDetector(
                  controller: _scroll,
                  onShift: _shiftYear,
                  child: GridView.builder(
                    key: const Key('year-scroll'),
                    controller: _scroll,
                    physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
                    padding: EdgeInsets.fromLTRB(horizontalPad, 36, horizontalPad, 36),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      mainAxisExtent: cardHeight,
                      crossAxisSpacing: gap,
                      mainAxisSpacing: gap,
                    ),
                    itemCount: 12,
                    itemBuilder: (_, index) {
                      final month = index + 1;
                      return _YearMonthCard(
                        year: _year,
                        month: month,
                        dayCounts: dayCounts,
                        total: monthTotals[month],
                        maxCount: maxCount,
                        cellHeight: cellHeight,
                        titleHeight: titleHeight,
                        weekHeight: weekHeight,
                        titleFont: titleFont,
                        weekFont: weekFont,
                        dayFont: dayFont,
                        c: c,
                        today: today,
                        highlightMonth: _year == widget.anchor.year && month == widget.anchor.month,
                        onDayTap: widget.onDayTap,
                        onOpenMonth: widget.onOpenMonth == null
                            ? null
                            : () => widget.onOpenMonth!(DateTime(_year, month, 1)),
                      );
                    },
                  ),
                ),
              ),
            ),
            Positioned(
              top: 6,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: EdgeHint(
                  controller: _scroll,
                  atTop: true,
                  text: '继续下拉 · 查看去年',
                  color: c.text,
                  background: c.surface,
                  border: c.divider,
                ),
              ),
            ),
            Positioned(
              bottom: 6,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: EdgeHint(
                  controller: _scroll,
                  atTop: false,
                  text: '继续上滑 · 查看明年',
                  color: c.onPrimary,
                  background: c.primary,
                  border: c.primary,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _YearMonthCard extends StatelessWidget {
  final int year;
  final int month;
  final Map<int, int> dayCounts;
  final int total;
  final int maxCount;
  final double cellHeight;
  final double titleHeight;
  final double weekHeight;
  final double titleFont;
  final double weekFont;
  final double dayFont;
  final ScheduleColors c;
  final DateTime today;
  final bool highlightMonth;
  final void Function(DateTime day) onDayTap;
  final VoidCallback? onOpenMonth;

  const _YearMonthCard({
    required this.year,
    required this.month,
    required this.dayCounts,
    required this.total,
    required this.maxCount,
    required this.cellHeight,
    required this.titleHeight,
    required this.weekHeight,
    required this.titleFont,
    required this.weekFont,
    required this.dayFont,
    required this.c,
    required this.today,
    required this.highlightMonth,
    required this.onDayTap,
    required this.onOpenMonth,
  });

  @override
  Widget build(BuildContext context) {
    final first = DateTime(year, month, 1);
    final offset = first.weekday - 1; // 周一=0 .. 周日=6
    final daysInMonth = DateTime(year, month + 1, 0).day;
    final rows = ((offset + daysInMonth) / 7).ceil();
    const weekNames = ['一', '二', '三', '四', '五', '六', '日'];

    return Container(
      key: ValueKey('year-month-card-$month'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: titleHeight,
            child: Row(
              children: [
                InkWell(
                  key: ValueKey('year-month-$month'),
                  onTap: onOpenMonth,
                  borderRadius: BorderRadius.circular(4),
                  child: Text(
                    '$month 月',
                    style: TextStyle(
                      fontSize: titleFont,
                      fontWeight: FontWeight.w700,
                      color: highlightMonth ? c.primary : c.text,
                    ),
                  ),
                ),
                const Spacer(),
                Text('$total 项', style: TextStyle(fontSize: weekFont, color: c.textSub)),
              ],
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: weekHeight,
            child: Row(
              children: [
                for (final w in weekNames)
                  Expanded(
                    child: Center(
                      child: Text(
                        w,
                        style: TextStyle(fontSize: weekFont, color: c.textSub, height: 1.0),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 2),
          for (var r = 0; r < rows; r++)
            SizedBox(
              height: cellHeight,
              child: Row(
                children: [
                  for (var col = 0; col < 7; col++)
                    Expanded(
                      child: _buildCell(r * 7 + col - offset + 1, daysInMonth),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCell(int dayNum, int daysInMonth) {
    if (dayNum < 1 || dayNum > daysInMonth) {
      return const SizedBox.expand();
    }
    final day = DateTime(year, month, dayNum);
    final n = dayCounts[dayKey(day)] ?? 0;
    final isToday = today.year == year && today.month == month && today.day == dayNum;
    Color bg;
    Color fg;
    if (isToday) {
      bg = c.primary;
      fg = c.onPrimary;
    } else if (n > 0) {
      final ratio = maxCount <= 0 ? 0.0 : (n / maxCount).clamp(0.0, 1.0);
      bg = c.primary.withValues(alpha: 0.14 + 0.34 * ratio);
      fg = c.text;
    } else {
      bg = Colors.transparent;
      fg = c.textSub;
    }
    return InkWell(
      key: ValueKey('year-day-$month-$dayNum'),
      onTap: () => onDayTap(day),
      borderRadius: BorderRadius.circular(4),
      child: Container(
        margin: const EdgeInsets.all(0.5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          '$dayNum',
          maxLines: 1,
          style: TextStyle(
            fontSize: dayFont,
            height: 1.0,
            fontWeight: isToday || n > 0 ? FontWeight.w600 : FontWeight.w400,
            color: fg,
          ),
        ),
      ),
    );
  }
}
