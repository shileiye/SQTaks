import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../core/utils/rrule.dart';
import '../../shared/widgets/common.dart';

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
  });

  @override
  Widget build(BuildContext context) {
    return switch (mode) {
      0 => _DayView(anchor: anchor, items: items, compact: compact,
          onDayTap: onDayTap, onItemTap: onItemTap, onToggleDone: onToggleDone, colorOf: colorOf),
      1 => _WeekView(anchor: anchor, items: items, weekStart: weekStart, compact: compact,
          onDayTap: onDayTap, onItemTap: onItemTap, onToggleDone: onToggleDone, colorOf: colorOf),
      2 => _MonthView(anchor: anchor, items: items, weekStart: weekStart, compact: compact,
          onDayTap: onDayTap, onItemTap: onItemTap, onToggleDone: onToggleDone, colorOf: colorOf),
      _ => _YearView(anchor: anchor, items: items, colorOf: colorOf, onDayTap: onDayTap),
    };
  }
}

/// 展开重复规则，取可见窗口内的所有实例。
List<ScheduleItem> expandItems(List<ScheduleItem> items, DateTime from, DateTime to) {
  final out = <ScheduleItem>[];
  for (final i in items) {
    final start = i.effectiveStart;
    if (i.rrule == null || i.rrule!.isEmpty || start == null) {
      out.add(i);
      continue;
    }
    final baseDate = i.allDay
        ? DateUtilsX.allDayDate(start)
        : DateUtilsX.localDay(start);
    for (final occ in RRule.parse(i.rrule!).occurrences(baseDate, from, to, max: 40)) {
      final delta = occ.difference(baseDate);
      out.add(i.copyWith(
        startAt: i.startAt?.add(delta),
        endAt: i.endAt?.add(delta),
        dueAt: i.dueAt?.add(delta),
      ));
    }
  }
  return out;
}

int _dayKey(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

/// 在**已经展开重复规则**的条目集合上筛选某一天的条目。
/// v0.0.9：日历周/月/年视图先调用一次 [expandItems] 预展开，再按天调用本函数，
/// 避免此前每天重复解析 RRULE（年视图原先每天解析一次，约 365 次）造成的卡顿。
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

class _WeekView extends StatelessWidget {
  final DateTime anchor;
  final List<ScheduleItem> items;
  final int weekStart;
  final bool compact;
  final void Function(DateTime) onDayTap;
  final void Function(ScheduleItem) onItemTap;
  final void Function(ScheduleItem) onToggleDone;
  final Color Function(ScheduleItem) colorOf;
  const _WeekView({required this.anchor, required this.items, required this.weekStart,
    required this.compact, required this.onDayTap, required this.onItemTap,
    required this.onToggleDone, required this.colorOf});

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final days = DateUtilsX.weekDays(anchor, weekStart: weekStart);
    final expanded = expandForDays(items, days.first, days.last);
    final dayItems = days.map((d) => itemsOnDayFromExpanded(expanded, d)).toList();
    final now = DateTime.now();
    final startHour = 8, endHour = 19;
    final hourHeight = compact ? 56.0 : 56.0;
    final totalHeight = (endHour - startHour) * hourHeight;
    final gutter = compact ? 44.0 : 56.0;

    return Column(
      children: [
        // 星期表头
        Row(
          children: [
            SizedBox(width: gutter, height: 56),
            for (var i = 0; i < 7; i++)
              Expanded(
                child: _DayHeader(day: days[i], selected: DateUtilsX.isSameDay(days[i], now),
                    c: c, compact: compact, onTap: () => onDayTap(days[i])),
              ),
          ],
        ),
        // 全天行
        Container(
          constraints: const BoxConstraints(minHeight: 36),
          decoration: BoxDecoration(color: c.surface,
              border: Border(bottom: BorderSide(color: c.divider))),
          child: Row(
            children: [
              SizedBox(width: gutter, child: Center(
                  child: Text('全天', style: TextStyle(fontSize: 10, color: c.textSub)))),
              for (var i = 0; i < 7; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Column(
                      children: dayItems[i].where((e) => e.allDay).take(2).map((e) =>
                          ScheduleTile(item: e, color: colorOf(e), compact: true,
                              onTap: () => onItemTap(e))).toList(),
                    ),
                  ),
                ),
            ],
          ),
        ),
        // 时间网格
        Expanded(
          child: SingleChildScrollView(
            child: SizedBox(
              height: totalHeight,
              child: Row(
                children: [
                  SizedBox(
                    width: gutter,
                    child: Column(
                      children: [
                        for (var h = startHour; h < endHour; h++)
                          SizedBox(
                            height: hourHeight,
                            child: Align(alignment: Alignment.topRight,
                                child: Padding(padding: const EdgeInsets.only(top: 4, right: 6),
                                    child: Text('${h.toString().padLeft(2, '0')}:00',
                                        style: TextStyle(fontSize: 10, color: c.textSub)))),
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
                              onTap: () => onDayTap(days[i]),
                              child: Container(
                                height: totalHeight,
                                decoration: BoxDecoration(
                                  color: c.surface,
                                  border: Border(right: BorderSide(color: c.divider.withValues(alpha: 0.6))),
                                ),
                                child: Stack(
                                  children: [
                                    // 整点分隔线
                                    for (var h = 0; h < endHour - startHour; h++)
                                      Positioned(
                                        top: h * hourHeight.toDouble(),
                                        left: 0, right: 0,
                                        child: Divider(height: 1, color: c.divider.withValues(alpha: 0.6)),
                                      ),
                                    // 事件块
                                    for (final item in dayItems[i].where((e) => !e.allDay && e.effectiveStart != null))
                                      _positionedEvent(context, item, startHour, hourHeight, c),
                                    // 当前时间线
                                    if (DateUtilsX.isSameDay(days[i], now) &&
                                        now.hour >= startHour && now.hour < endHour)
                                      Positioned(
                                        top: (now.hour - startHour) * hourHeight +
                                            (now.minute / 60) * hourHeight,
                                        left: 0, right: 0,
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
      ],
    );
  }

  Positioned _positionedEvent(BuildContext context, ScheduleItem item, int startHour,
      double hourHeight, ScheduleColors c) {
    final s = DateUtilsX.local(item.effectiveStart!);
    final e = item.endAt != null
        ? DateUtilsX.local(item.endAt!)
        : s.add(const Duration(minutes: 30));
    final top = ((s.hour - startHour) + s.minute / 60) * hourHeight;
    final minutes = (e.difference(s).inMinutes).clamp(20, 600);
    final h = (minutes / 60) * hourHeight - 2;
    final color = colorOf(item);
    final isTask = item.kind == ItemKind.task;
    return Positioned(
      top: top < 0 ? 0 : top,
      left: 3,
      right: 3,
      height: h < 24 ? 24 : h,
      child: InkWell(
        onTap: () => onItemTap(item),
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
          decoration: BoxDecoration(
            color: isTask ? c.surfaceAlt : color,
            borderRadius: BorderRadius.circular(6),
            border: isTask ? Border.all(color: c.primary.withValues(alpha: 0.75)) : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: compact ? 9 : 11, fontWeight: FontWeight.w600,
                      color: isTask ? c.text : (color.computeLuminance() > 0.62 ? c.text : c.onPrimary))),
              if (h > 40)
                Text('${DateUtilsX.hm(s)} - ${DateUtilsX.hm(e)}',
                    style: TextStyle(fontSize: 9,
                        color: isTask ? c.textSub : (color.computeLuminance() > 0.62 ? c.textSub : c.onPrimary))),
            ],
          ),
        ),
      ),
    );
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
  const _DayView({required this.anchor, required this.items, required this.compact,
    required this.onDayTap, required this.onItemTap, required this.onToggleDone, required this.colorOf});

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
            Text('${DateUtilsX.monthTitle(anchor)} ${anchor.day}日 周${DateUtilsX.weekdayShort(anchor.weekday)}',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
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
              decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.divider)),
              child: ListTile(
                leading: Container(width: 4, height: 36, decoration: BoxDecoration(
                    color: colorOf(item), borderRadius: BorderRadius.circular(2))),
                title: Text(item.title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
                subtitle: Text(item.allDay ? '全天' : DateUtilsX.hm(item.effectiveStart ?? anchor),
                    style: TextStyle(fontSize: 11, color: c.textSub)),
                trailing: item.kind == ItemKind.task
                    ? IconButton(onPressed: () => onToggleDone(item),
                        icon: Icon(item.isCompleted ? Icons.check_circle : Icons.radio_button_unchecked,
                            color: item.isCompleted ? c.success : c.textSub))
                    : null,
                onTap: () => onItemTap(item),
              ),
            ),
          ),
      ],
    );
  }
}

class _MonthView extends StatelessWidget {
  final DateTime anchor;
  final List<ScheduleItem> items;
  final int weekStart;
  final bool compact;
  final void Function(DateTime) onDayTap;
  final void Function(ScheduleItem) onItemTap;
  final void Function(ScheduleItem) onToggleDone;
  final Color Function(ScheduleItem) colorOf;
  const _MonthView({required this.anchor, required this.items, required this.weekStart,
    required this.compact, required this.onDayTap, required this.onItemTap,
    required this.onToggleDone, required this.colorOf});

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final first = DateTime(anchor.year, anchor.month, 1);
    final gridStart = DateUtilsX.startOfWeek(first, weekStart: weekStart);
    final days = List.generate(42, (i) => DateUtilsX.addDays(gridStart, i));
    final expanded = expandForDays(items, days.first, days.last);
    final now = DateTime.now();
    final cellHeight = compact ? 62.0 : 116.0;
    return Column(
      children: [
        Row(
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(child: Center(
                  child: Padding(padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text('周${DateUtilsX.weekdayShort(((weekStart - 1 + i) % 7) + 1)}',
                          style: TextStyle(fontSize: 11, color: c.textSub))))),
          ],
        ),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7, mainAxisExtent: cellHeight,
            ),
            itemCount: 42,
            itemBuilder: (_, i) {
              final d = days[i];
              final inMonth = d.month == anchor.month;
              final isToday = DateUtilsX.isSameDay(d, now);
              final dayItems = itemsOnDayFromExpanded(expanded, d);
              return GestureDetector(
                onTap: () => onDayTap(d),
                child: Container(
                  margin: const EdgeInsets.all(1),
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(6),
                    border: isToday ? Border.all(color: c.primary, width: 1.5) : null,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 24, height: 24,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: isToday ? c.primary : null,
                          shape: BoxShape.circle,
                        ),
                        child: Text('${d.day}', style: TextStyle(fontSize: 11,
                            fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                            color: isToday ? c.onPrimary : (inMonth ? c.text : c.textSub))),
                      ),
                      const SizedBox(height: 2),
                      for (final item in dayItems.take(compact ? 2 : 3))
                        ScheduleTile(item: item, color: colorOf(item), compact: true,
                            onTap: () => onItemTap(item)),
                      if (dayItems.length > (compact ? 2 : 3))
                        Text('+${dayItems.length - (compact ? 2 : 3)}',
                            style: TextStyle(fontSize: 9, color: c.textSub)),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _YearView extends StatelessWidget {
  final DateTime anchor;
  final List<ScheduleItem> items;
  final Color Function(ScheduleItem) colorOf;
  final void Function(DateTime) onDayTap;
  const _YearView({required this.anchor, required this.items, required this.colorOf, required this.onDayTap});

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final counts = <int, int>{};
    for (final i in items) {
      final start = i.effectiveStart;
      if (start == null) continue;
      final d = i.allDay ? DateUtilsX.allDayDate(start) : DateUtilsX.localDay(start);
      if (d.year == anchor.year) {
        counts[d.month] = (counts[d.month] ?? 0) + 1;
      }
    }
    // v0.0.9：全年重复规则只展开一次，逐日计数预计算（O(1) 查询），避免 12×31 次重复解析
    final yearExpanded =
        expandForDays(items, DateTime(anchor.year, 1, 1), DateTime(anchor.year, 12, 31));
    final dayCounts = <int, int>{};
    for (var m = 1; m <= 12; m++) {
      final dim = DateTime(anchor.year, m + 1, 0).day;
      for (var d = 1; d <= dim; d++) {
        final day = DateTime(anchor.year, m, d);
        final n = itemsOnDayFromExpanded(yearExpanded, day).length;
        if (n > 0) dayCounts[_dayKey(day)] = n;
      }
    }
    return GridView.builder(
      padding: const EdgeInsets.all(16),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 320, mainAxisExtent: 200, crossAxisSpacing: 16, mainAxisSpacing: 16),
      itemCount: 12,
      itemBuilder: (_, idx) {
        final m = idx + 1;
        final daysInMonth = DateTime(anchor.year, m + 1, 0).day;
        final highest = counts.values.isEmpty ? 1 : counts.values.reduce((a, b) => a > b ? a : b);
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.divider)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('$m 月', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600,
                      color: m == anchor.month ? c.primary : c.text)),
                  const Spacer(),
                  Text('${counts[m] ?? 0} 项', style: TextStyle(fontSize: 11, color: c.textSub)),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: GridView.builder(
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 7, mainAxisSpacing: 4, crossAxisSpacing: 4),
                  itemCount: daysInMonth,
                  itemBuilder: (_, di) {
                    final day = DateTime(anchor.year, m, di + 1);
                    final n = dayCounts[_dayKey(day)] ?? 0;
                    return InkWell(
                      onTap: () => onDayTap(day),
                      child: Container(
                        decoration: BoxDecoration(
                          color: n == 0
                              ? c.surfaceAlt
                              : c.primary.withValues(alpha: 0.2 + 0.6 * (n / (highest + 1))),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        alignment: Alignment.center,
                        child: Text('${di + 1}', style: TextStyle(fontSize: 9,
                            color: n > 1 ? c.onPrimary : c.textSub)),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DayHeader extends StatelessWidget {
  final DateTime day;
  final bool selected;
  final ScheduleColors c;
  final bool compact;
  final VoidCallback onTap;
  const _DayHeader({required this.day, required this.selected, required this.c,
    required this.compact, required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('周${DateUtilsX.weekdayShort(day.weekday)}',
                style: TextStyle(fontSize: 11, color: selected ? c.primary : c.textSub)),
            const SizedBox(height: 4),
            Container(
              width: 28, height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? c.primary : Colors.transparent,
                shape: BoxShape.circle,
              ),
              child: Text('${day.day}', style: TextStyle(fontSize: 14,
                  fontWeight: FontWeight.w600, color: selected ? c.onPrimary : c.text)),
            ),
          ],
        ),
      );
}
