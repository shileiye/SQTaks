import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/schedule_item.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/app_shell.dart';
import '../../shared/widgets/common.dart';
import '../../shared/widgets/sq.dart';
import '../calendar/calendar_view.dart';
import '../editor/item_editor.dart';
import '../timeline/timeline_view.dart';
import 'item_detail.dart';

/// 日程页：默认列表，可切日历（月 / 周 / 日 / 年）与时间线；支持搜索、新建与分类筛选。
class SchedulePage extends ConsumerStatefulWidget {
  const SchedulePage({super.key});

  @override
  ConsumerState<SchedulePage> createState() => _SchedulePageState();
}

class _SchedulePageState extends ConsumerState<SchedulePage> {
  String _view = 'list'; // list | calendar | timeline
  int _calMode = 2; // 0=日 1=周 2=月 3=年
  DateTime _anchor = DateTime.now();
  String _q = '';
  String _calFilter = 'all';
  bool _searching = false;
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final items = ref.watch(itemsProvider).value ?? const <ScheduleItem>[];
    final cals = ref.visibleCalendarsWithColor(context);
    final weekStart = ref.watch(weekStartProvider).value ?? 1;
    final visibleIds = ref.watch(visibleCalendarIdsProvider).toSet();

    List<ScheduleItem> events = items
        .where((e) => e.kind == ItemKind.event && !e.deleted && visibleIds.contains(e.calendarId))
        .toList();
    if (_calFilter != 'all') {
      events = events.where((e) => e.calendarId == _calFilter).toList();
    }
    if (_q.trim().isNotEmpty) {
      final q = _q.trim().toLowerCase();
      events = events
          .where((e) => [e.title, e.location, e.description].any((s) => s.toLowerCase().contains(q)))
          .toList();
    }

    Color colorOf(ScheduleItem it) {
      final cal = cals.where((m) => m.$1 == it.calendarId).firstOrNull;
      return c.calendarColor(it.colorHex ?? cal?.$3, it.calendarId.hashCode);
    }

    final count = events.length;
    final wide = MediaQuery.sizeOf(context).width >= AppShell.wideBreakpoint;

    final body = switch (_view) {
      'list' => _listBody(events, colorOf),
      'calendar' => CalendarView(
          anchor: _anchor,
          mode: _calMode,
          items: events,
          weekStart: weekStart,
          compact: !wide,
          onDayTap: (day) async {
            if (wide) {
              await _openEditor(initialDate: day);
            } else {
              setState(() {
                _view = 'list';
                _anchor = day;
              });
            }
          },
          onItemTap: (it) => showItemDetail(context, ref, it),
          onToggleDone: (it) => ref.read(itemActionsProvider).toggleDone(it),
          colorOf: colorOf,
          onAnchorChanged: (d) => setState(() => _anchor = d),
          onOpenMonth: (d) => setState(() {
            _calMode = 2;
            _anchor = d;
          }),
        ),
      _ => TimelineView(
          anchor: _anchor,
          items: [...events, ..._undatedTasks(items, visibleIds)],
          onItemTap: (it) => showItemDetail(context, ref, it),
          onToggleDone: (it) => ref.read(itemActionsProvider).toggleDone(it),
          onScheduleTask: (it, newStart) async {
            final day = DateUtilsX.startOfDay(newStart);
            await ref.read(itemActionsProvider).save(
                  it.copyWith(
                    startAt: DateTime(day.year, day.month, day.day, 9),
                    endAt: DateTime(day.year, day.month, day.day, 10),
                    allDay: false,
                    clearDueAt: true,
                  ),
                );
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text('「${it.title}」已排期到 ${DateUtilsX.ymd(day)} 09:00')));
            }
          },
          colorOf: (it) => colorOf(it),
        ),
    };

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: EdgeInsets.fromLTRB(wide ? 28 : 16, wide ? 24 : 14, wide ? 28 : 16, 0),
        child: SqPageHeader(
          title: '日程',
          subtitle: '共 $count 项 · 搜索 / 筛选 / 新建随时可用',
          actions: [
            SqIconButton(
              icon: _searching ? Icons.close_rounded : Icons.search_rounded,
              tooltip: '搜索',
              onTap: () {
                setState(() {
                  _searching = !_searching;
                  if (!_searching) {
                    _q = '';
                    _searchCtrl.clear();
                  }
                });
              },
            ),
            const SizedBox(width: 8),
            SqSoftButton(
              label: '新建日程',
              onPressed: () => _openEditor(),
            ),
          ],
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 0, wide ? 28 : 16, 8),
        child: Column(children: [
          SqSegmented(
            items: const [('list', '列表'), ('calendar', '日历'), ('timeline', '时间线')],
            value: _view,
            onChanged: (v) => setState(() => _view = v),
          ),
          if (_view == 'calendar') ...[
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: SqSegmented(
                  items: const [('0', '日'), ('1', '周'), ('2', '月'), ('3', '年')],
                  value: '$_calMode',
                  onChanged: (v) => setState(() => _calMode = int.tryParse(v) ?? 2),
                  expanded: false,
                ),
              ),
              const SizedBox(width: 10),
              SqIconButton(icon: Icons.today_rounded, tooltip: '今天',
                  onTap: () => setState(() => _anchor = DateTime.now())),
            ]),
          ],
          if (_searching || _calFilter != 'all' || cals.length > 1) ...[
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: SqSearchField(
                  controller: _searchCtrl,
                  hint: '搜索日程标题、地点或备注',
                  onChanged: (v) => setState(() => _q = v),
                ),
              ),
            ]),
            if (cals.length > 1) ...[
              const SizedBox(height: 8),
              SizedBox(
                height: 34,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _filterChip(c, 'all', '全部分类', null),
                    for (final cal in cals) _filterChip(c, cal.$1, cal.$2, cal.$3),
                  ],
                ),
              ),
            ],
          ],
        ]),
      ),
      Expanded(
        child: _view == 'list'
            ? _listScroll(events, colorOf)
            : Padding(
                padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 0, wide ? 28 : 16, 12),
                child: body,
              ),
      ),
    ]);
  }

  Widget _listScroll(List<ScheduleItem> events, Color Function(ScheduleItem) colorOf) {
    return ListView(
      padding: EdgeInsets.fromLTRB(
          MediaQuery.sizeOf(context).width >= AppShell.wideBreakpoint ? 28 : 16, 6,
          MediaQuery.sizeOf(context).width >= AppShell.wideBreakpoint ? 28 : 16, 40),
      children: [for (final seg in _group(events)) seg(colorOf)],
    );
  }

  List<Widget Function(Color Function(ScheduleItem))> _group(List<ScheduleItem> events) {
    // 按天分组：今天开始，未来在前，过去在后（倒序各 5 天上限，避免历史长尾拖慢）
    final now = DateTime.now();
    final today = DateUtilsX.startOfDay(now);
    final byDay = <DateTime, List<ScheduleItem>>{};
    for (final e in events) {
      byDay.putIfAbsent(DateUtilsX.itemDay(e), () => []).add(e);
    }
    for (final list in byDay.values) {
      list.sort((a, b) => (a.effectiveStart ?? a.createdAt).compareTo(b.effectiveStart ?? b.createdAt));
    }
    final days = byDay.keys.toList()..sort();
    final past = days.where((d) => d.isBefore(today)).toList();
    final rest = days.where((d) => !d.isBefore(today)).toList();
    final segments = <Widget Function(Color Function(ScheduleItem))>[];
    for (final d in past.take(10)) {
      segments.add((colorOf) => _dayGroup(d, byDay[d]!, colorOf, past: true));
    }
    for (final d in rest) {
      segments.add((colorOf) => _dayGroup(d, byDay[d]!, colorOf, past: false));
    }
    return segments;
  }

  Widget _dayGroup(DateTime day, List<ScheduleItem> list, Color Function(ScheduleItem) colorOf,
      {required bool past}) {
    final c = colorsOf(context);
    final now = DateTime.now();
    final isToday = DateUtilsX.isSameDay(day, now);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SqCard(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(DateUtilsX.friendlyDay(day, now),
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800,
                    color: isToday ? c.primary : (past ? c.textFaint : c.text))),
            const SizedBox(width: 8),
            Text('${day.month} 月 ${day.day} 日 · 周${DateUtilsX.weekdayShort(day.weekday)}',
                style: TextStyle(fontSize: 11.5, color: c.textFaint)),
            const Spacer(),
            Text('${list.length} 项', style: TextStyle(fontSize: 11, color: c.textFaint)),
          ]),
          const SizedBox(height: 4),
          for (final it in list)
            _EventListRow(item: it, color: colorOf(it), past: past || itemHasEnded(it, now)),
        ]),
      ),
    );
  }

  Widget _listBody(List<ScheduleItem> events, Color Function(ScheduleItem) colorOf) {
    if (events.isEmpty) {
      return SqEmpty(_q.isNotEmpty ? '没有匹配的日程' : '还没有日程',
          subtitle: _q.isNotEmpty ? '换个关键词试试' : '点击右上角新建，开始规划这一天',
          icon: Icons.event_available_outlined);
    }
    return const SizedBox.shrink();
  }

  Widget _filterChip(ScheduleColors c, String id, String label, String? colorHex) {
    final on = _calFilter == id;
    final color = colorHex != null ? c.calendarColor(colorHex, 0) : c.primary;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        onTap: () => setState(() => _calFilter = id),
        borderRadius: BorderRadius.circular(99),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? c.tint : c.surface,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: on ? color : c.divider),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (colorHex != null) ...[
              Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 6),
            ],
            Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600,
                color: on ? c.primary : c.textSub)),
          ]),
        ),
      ),
    );
  }

  Future<void> _openEditor({DateTime? initialDate}) async {
    await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
      builder: (_) => ItemEditor(initialDate: initialDate, initialKind: ItemKind.event),
    ));
  }
}

List<ScheduleItem> _undatedTasks(List<ScheduleItem> items, Set<String> visibleIds) =>
    items.where((t) => t.kind == ItemKind.task && !t.deleted && !t.isCompleted && t.dueAt == null).toList();

class _EventListRow extends ConsumerWidget {
  const _EventListRow({required this.item, required this.color, required this.past});
  final ScheduleItem item;
  final Color color;
  final bool past;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final live = !past && !item.allDay &&
        item.startAt != null && item.endAt != null &&
        DateTime.now().isAfter(item.startAt!.toLocal()) &&
        DateTime.now().isBefore(item.endAt!.toLocal());
    return InkWell(
      onTap: () => showItemDetail(context, ref, item),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
        child: Row(children: [
          Container(width: 3.5, height: 32, decoration: BoxDecoration(
              color: past ? color.withValues(alpha: 0.35) : color, borderRadius: BorderRadius.circular(4))),
          const SizedBox(width: 11),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(child: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600,
                      color: past ? c.textFaint : c.text))),
              if (live) ...[
                const SizedBox(width: 6),
                SqTag('进行中', color: c.primary),
              ],
              if (itemHasEnded(item, DateTime.now()) && !item.isCompleted) ...[
                const SizedBox(width: 6),
                SqTag('已结束', color: c.textFaint, outline: true),
              ],
            ]),
            const SizedBox(height: 2),
            Text(itemTimeText(item) +
                (item.location.isNotEmpty ? ' · ${item.location}' : ''),
                style: TextStyle(fontSize: 11.5, color: past ? c.textFaint : c.textSub)),
          ])),
          Icon(Icons.chevron_right_rounded, size: 18, color: c.textFaint),
        ]),
      ),
    );
  }
}

extension on WidgetRef {
  List<(String, String, String?)> visibleCalendarsWithColor(BuildContext context) {
    final cals = watch(calendarsProvider).value ?? const [];
    final ids = watch(visibleCalendarIdsProvider);
    return [
      for (final cal in cals)
        if (ids.contains(cal['id']))
          (
            cal['id'] as String,
            calendarDisplayName(cal),
            cal['color_hex'] as String?,
          ),
    ];
  }
}
