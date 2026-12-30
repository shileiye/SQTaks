import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/schedule_item.dart';
import '../../core/navigation/navigation_provider.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/edit_guard.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/adaptive_scaffold.dart';
import '../../shared/widgets/common.dart';
import '../agenda/agenda_view.dart';
import '../calendar/calendar_view.dart';
import '../calendars/calendar_lists_dialog.dart';
import '../contacts/address_books_dialog.dart';
import '../contacts/contact_editor.dart';
import '../contacts/contacts_view.dart';
import '../editor/item_editor.dart';
import '../tasks/tasks_view.dart';
import '../timeline/timeline_view.dart';

/// v0.3.0 内容管理页：在「控制台 + 内容页」结构下恢复 V1 的五个业务视图——
/// 联系人 / 日历 / 日程 / 任务 / 时间线，全部增删改查都写入缓存并经三方总线双向同步到系统与远端。
class ContentHubView extends ConsumerStatefulWidget {
  const ContentHubView({super.key});

  @override
  ConsumerState<ContentHubView> createState() => _ContentHubViewState();
}

enum ContentSegment { contacts, calendar, agenda, tasks, timeline }

extension on ContentSegment {
  String get label => switch (this) {
        ContentSegment.contacts => '联系人',
        ContentSegment.calendar => '日历',
        ContentSegment.agenda => '日程',
        ContentSegment.tasks => '任务',
        ContentSegment.timeline => '时间线',
      };

  IconData get icon => switch (this) {
        ContentSegment.contacts => Icons.contacts_outlined,
        ContentSegment.calendar => Icons.calendar_month_outlined,
        ContentSegment.agenda => Icons.view_agenda_outlined,
        ContentSegment.tasks => Icons.checklist_outlined,
        ContentSegment.timeline => Icons.timeline_outlined,
      };
}

class _ContentHubViewState extends ConsumerState<ContentHubView> {
  ContentSegment _segment = ContentSegment.calendar;
  int _calendarMode = 1; // 0=日 1=周 2=月 3=年
  DateTime _anchor = DateTime.now();
  TaskBucket _taskBucket = TaskBucket.today;
  String _query = '';

  DateTime _addMonthsClamped(DateTime d, int deltaMonths) {
    final total = d.year * 12 + (d.month - 1) + deltaMonths;
    final year = total ~/ 12;
    final month = total % 12 + 1;
    final lastDay = DateTime(year, month + 1, 0).day;
    return DateTime(year, month, d.day > lastDay ? lastDay : d.day);
  }

  void _shift(int delta) {
    setState(() {
      _anchor = switch (_segment) {
        ContentSegment.calendar => switch (_calendarMode) {
            0 => DateUtilsX.addDays(_anchor, delta),
            1 => DateUtilsX.addDays(_anchor, 7 * delta),
            2 => _addMonthsClamped(_anchor, delta),
            _ => _addMonthsClamped(_anchor, 12 * delta),
          },
        _ => DateUtilsX.addDays(_anchor, delta),
      };
    });
  }

  Future<void> _openEditor({ScheduleItem? item, DateTime? date, ItemKind kind = ItemKind.event}) async {
    if (item != null) {
      final allowed = await guardConflictEdit(context, item.uid,
          onGoReview: () => ref.read(appViewProvider.notifier).state = AppView.review);
      if (!allowed) return;
    }
    if (!mounted) return;
    await showDialog<bool>(
      context: context,
      builder: (_) => ItemEditor(item: item, initialDate: date, initialKind: kind),
    );
  }

  Future<void> _handleDayTap(DateTime day) async {
    if (_segment == ContentSegment.calendar && _calendarMode == 2) {
      setState(() {
        _anchor = day;
        _calendarMode = 0;
      });
    } else {
      await _openEditor(date: DateTime(day.year, day.month, day.day, 9));
    }
  }

  Future<void> _handleItemTap(ScheduleItem item) => _openEditor(item: item);

  void _quickAdd() {
    if (_segment == ContentSegment.contacts) {
      showContactEditorDialog(context);
    } else if (_segment == ContentSegment.tasks) {
      _openEditor(kind: ItemKind.task);
    } else {
      _openEditor(date: _segment == ContentSegment.calendar ? _anchor : null);
    }
  }

  String _calendarTitle() => switch (_calendarMode) {
        0 => '${DateUtilsX.monthTitle(_anchor)} ${_anchor.day}日',
        1 => formatRange(DateUtilsX.startOfWeek(_anchor),
            DateUtilsX.addDays(DateUtilsX.startOfWeek(_anchor), 6), false),
        2 => DateUtilsX.monthTitle(_anchor),
        _ => '${_anchor.year} 年',
      };

  Color _colorOf(ScheduleItem item, ScheduleColors c, List<Map<String, Object?>> cals) {
    if (item.colorHex != null) return c.calendarColor(item.colorHex, 0);
    final idx = cals.indexWhere((cal) => cal['id'] == item.calendarId);
    return c.calendarColor(idx >= 0 ? cals[idx]['color_hex'] as String? : null, idx < 0 ? 0 : idx);
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final itemsAsync = ref.watch(itemsProvider);
    final cals = ref.watch(calendarsProvider).value ?? [];
    final weekStart = ref.watch(weekStartProvider).value ?? 1;
    final visibleIds = ref.watch(visibleCalendarIdsProvider).toSet();
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 600;

    final items = itemsAsync.value ?? [];
    final visibleItems = items.where((i) => visibleIds.contains(i.calendarId)).toList();
    final filtered = visibleItems.where((i) {
      if (_query.isEmpty) return true;
      return i.title.toLowerCase().contains(_query.toLowerCase()) ||
          i.description.toLowerCase().contains(_query.toLowerCase());
    }).toList();

    Color colorOf(ScheduleItem i) => _colorOf(i, c, cals);
    final actions = ref.read(itemActionsProvider);

    final Widget body = itemsAsync.hasValue
        ? switch (_segment) {
            ContentSegment.contacts => const ContactsView(),
            ContentSegment.calendar => CalendarView(
                anchor: _anchor,
                mode: _calendarMode,
                items: filtered,
                weekStart: weekStart,
                compact: compact,
                onDayTap: _handleDayTap,
                onItemTap: _handleItemTap,
                onToggleDone: actions.toggleDone,
                colorOf: colorOf,
                onAnchorChanged: (d) => setState(() => _anchor = d),
                onOpenMonth: (d) => setState(() {
                  _anchor = d;
                  _calendarMode = 2;
                }),
              ),
            ContentSegment.agenda => AgendaView(
                anchor: _anchor,
                items: filtered,
                query: _query,
                onItemTap: _handleItemTap,
                onToggleDone: actions.toggleDone,
                colorOf: colorOf,
                onQuickAdd: () => _openEditor(),
              ),
            ContentSegment.tasks => TasksView(
                items: filtered,
                bucket: _taskBucket,
                onBucketChanged: (b) => setState(() => _taskBucket = b),
                query: _query,
                onItemTap: _handleItemTap,
                onToggleDone: actions.toggleDone,
                colorOf: colorOf,
                onQuickAdd: () => _openEditor(kind: ItemKind.task),
              ),
            ContentSegment.timeline => TimelineView(
                anchor: DateTime.now(),
                items: filtered,
                onItemTap: _handleItemTap,
                onToggleDone: actions.toggleDone,
                onScheduleTask: (item, newStart) async {
                  await actions.save(item.copyWith(startAt: newStart.toUtc()));
                },
                colorOf: colorOf,
              ),
          }
        : (itemsAsync.hasError && !itemsAsync.isLoading
            ? EmptyState(title: '读取本地数据失败', subtitle: '${itemsAsync.error}')
            : const LoadingSkeleton());

    return Column(children: [
      // 分段切换 + 新建 / 分类管理
      Container(
        color: c.surface,
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
        child: Row(children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (final seg in ContentSegment.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: InkWell(
                      key: Key('content-seg-${seg.name}'),
                      onTap: () => setState(() => _segment = seg),
                      borderRadius: BorderRadius.circular(18),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: _segment == seg ? c.primary : c.surfaceAlt,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Row(children: [
                          Icon(seg.icon, size: 15, color: _segment == seg ? Colors.white : c.textSub),
                          const SizedBox(width: 5),
                          Text(seg.label,
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: _segment == seg ? Colors.white : c.textSub)),
                        ]),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
          const SizedBox(width: 8),
          if (_segment == ContentSegment.calendar)
            IconButton(
              key: const Key('content-manage-calendars'),
              tooltip: '日历分类管理',
              onPressed: () => showCalendarListsDialog(context, ref),
              icon: Icon(Icons.tune, size: 19, color: c.textSub),
            ),
          if (_segment == ContentSegment.contacts)
            IconButton(
              key: const Key('content-manage-books'),
              tooltip: '通讯录管理',
              onPressed: () => showAddressBooksDialog(context, ref),
              icon: Icon(Icons.library_books_outlined, size: 19, color: c.textSub),
            ),
          FilledButton.icon(
            key: const Key('content-quick-add'),
            onPressed: _quickAdd,
            icon: const Icon(Icons.add, size: 16),
            label: Text(_segment == ContentSegment.contacts
                ? '新建联系人'
                : (_segment == ContentSegment.tasks ? '新建任务' : '新建日程')),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              textStyle: const TextStyle(fontSize: 12),
            ),
          ),
        ]),
      ),
      // 日历工具条 / 搜索
      if (_segment == ContentSegment.calendar)
        Container(
          color: c.surface,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(children: [
            IconButton(
              tooltip: '上一页',
              visualDensity: VisualDensity.compact,
              onPressed: () => _shift(-1),
              icon: Icon(Icons.chevron_left, color: c.textSub),
            ),
            TextButton(
              onPressed: () => setState(() => _anchor = DateTime.now()),
              child: Text('今天', style: TextStyle(color: c.primary)),
            ),
            IconButton(
              tooltip: '下一页',
              visualDensity: VisualDensity.compact,
              onPressed: () => _shift(1),
              icon: Icon(Icons.chevron_right, color: c.textSub),
            ),
            const SizedBox(width: 6),
            Text(_calendarTitle(),
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(width: 10),
            _ModeSwitch(
              mode: _calendarMode,
              c: c,
              compact: compact,
              onChanged: (m) => setState(() => _calendarMode = m),
            ),
            const Spacer(),
            if (!compact)
              SizedBox(
                width: 180,
                height: 32,
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  style: TextStyle(fontSize: 12, color: c.text),
                  decoration: InputDecoration(
                    hintText: '搜索日程或任务',
                    prefixIcon: Icon(Icons.search, size: 15, color: c.textSub),
                    isDense: true,
                  ),
                ),
              ),
          ]),
        )
      else if (_segment != ContentSegment.contacts)
        Container(
          color: c.surface,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: SizedBox(
            height: 34,
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              style: TextStyle(fontSize: 12, color: c.text),
              decoration: InputDecoration(
                hintText: '搜索日程或任务',
                prefixIcon: Icon(Icons.search, size: 16, color: c.textSub),
                isDense: true,
              ),
            ),
          ),
        ),
      Expanded(child: body),
    ]);
  }
}

class _ModeSwitch extends StatelessWidget {
  final int mode;
  final ScheduleColors c;
  final ValueChanged<int> onChanged;
  final bool compact;
  const _ModeSwitch({required this.mode, required this.c, required this.onChanged, this.compact = false});

  @override
  Widget build(BuildContext context) => Container(
        height: 30,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(8)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in ['日', '周', '月', '年'].asMap().entries)
              InkWell(
                key: Key('cal-mode-${e.key}'),
                onTap: () => onChanged(e.key),
                child: Container(
                  width: compact ? 28 : 36,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: e.key == mode ? c.primary : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(e.value,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: e.key == mode ? FontWeight.w600 : FontWeight.w400,
                          color: e.key == mode ? Colors.white : c.textSub)),
                ),
              ),
          ],
        ),
      );
}
