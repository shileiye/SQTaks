import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/schedule_item.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/app_shell.dart';
import '../../shared/widgets/sq.dart';
import '../editor/item_editor.dart';
import '../schedule/item_detail.dart';

/// 任务页：待完成 / 已过期 / 无日期 / 已完成 / 全部 五个页签 + 排序 + 搜索 + 新建。
enum TaskTab { todo, overdue, undated, done, all }

enum TaskSort { due, priority, created }

class TasksView extends ConsumerStatefulWidget {
  const TasksView({super.key});

  @override
  ConsumerState<TasksView> createState() => _TasksViewState();
}

class _TasksViewState extends ConsumerState<TasksView> {
  TaskTab _tab = TaskTab.todo;
  TaskSort _sort = TaskSort.due;
  bool _asc = true;
  bool _searching = false;
  String _q = '';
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
    final visibleIds = ref.watch(visibleCalendarIdsProvider).toSet();
    final now = DateTime.now();
    final today = DateUtilsX.startOfDay(now);

    List<ScheduleItem> tasks = items
        .where((t) => t.kind == ItemKind.task && !t.deleted && visibleIds.contains(t.calendarId))
        .toList();
    if (_q.trim().isNotEmpty) {
      final q = _q.trim().toLowerCase();
      tasks = tasks.where((t) => [t.title, t.description].any((s) => s.toLowerCase().contains(q))).toList();
    }

    final counts = <TaskTab, int>{};
    int doneOf(List<ScheduleItem> list) => list.where((t) => t.isCompleted).length;
    final all = tasks;
    final open = all.where((t) => !t.isCompleted).toList();
    final overdue = open.where(_isOverdue(today)).toList();
    final undated = open.where((t) => t.dueAt == null).toList();
    counts[TaskTab.all] = all.length;
    counts[TaskTab.done] = doneOf(all);
    counts[TaskTab.todo] = open.length - overdue.length - undated.where((t) => t.dueAt == null && _isOverdue(today)(t)).length;
    // 待完成 = 未完成·有截止·未过期
    counts[TaskTab.todo] = open.where((t) => t.dueAt != null && !_isOverdue(today)(t)).length;
    counts[TaskTab.overdue] = overdue.length;
    counts[TaskTab.undated] = undated.length;

    var list = switch (_tab) {
      TaskTab.todo => open.where((t) => t.dueAt != null && !_isOverdue(today)(t)).toList(),
      TaskTab.overdue => overdue,
      TaskTab.undated => undated,
      TaskTab.done => all.where((t) => t.isCompleted).toList(),
      TaskTab.all => all,
    }..sort(_comparator(now));

    final wide = MediaQuery.sizeOf(context).width >= AppShell.wideBreakpoint;

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: EdgeInsets.fromLTRB(wide ? 28 : 16, wide ? 24 : 14, wide ? 28 : 16, 0),
        child: SqPageHeader(
          title: '任务',
          subtitle: '待完成 ${counts[TaskTab.todo]} · 已过期 ${counts[TaskTab.overdue]} · 全部 ${counts[TaskTab.all]}',
          actions: [
            SqIconButton(
              icon: _searching ? Icons.close_rounded : Icons.search_rounded,
              tooltip: '搜索',
              onTap: () => setState(() {
                _searching = !_searching;
                if (!_searching) {
                  _q = '';
                  _searchCtrl.clear();
                }
              }),
            ),
            const SizedBox(width: 8),
            SqIconButton(
              icon: Icons.sort_rounded,
              tooltip: '排序',
              onTap: () => _showSortMenu(context),
            ),
            const SizedBox(width: 8),
            SqSoftButton(label: '新建任务', onPressed: _newTask),
          ],
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 0, wide ? 28 : 16, 8),
        child: Column(children: [
          SqSegmented(
            items: [
              ('todo', '待完成'),
              ('overdue', '已过期'),
              ('undated', '无日期'),
              ('done', '已完成'),
              ('all', '全部'),
            ],
            value: _tab.name,
            onChanged: (v) => setState(() => _tab = TaskTab.values.byName(v)),
          ),
          if (_searching) ...[
            const SizedBox(height: 8),
            SqSearchField(
              controller: _searchCtrl,
              hint: '搜索任务标题或备注',
              onChanged: (v) => setState(() => _q = v),
            ),
          ],
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => _showSortMenu(context),
              icon: Icon(Icons.sort_rounded, size: 15, color: c.textSub),
              label: Text(_sortLabel(), style: TextStyle(fontSize: 12, color: c.textSub)),
            ),
          ),
        ]),
      ),
      Expanded(
        child: list.isEmpty
            ? SqEmpty(_emptyTitle(), subtitle: _emptySub(), icon: Icons.checklist_rounded,
                actionLabel: '新建任务', onAction: _newTask)
            : ListView.separated(
                padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 4, wide ? 28 : 16, 40),
                itemCount: list.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) => _TaskCard(item: list[i], now: now),
              ),
      ),
    ]);
  }

  bool Function(ScheduleItem) _isOverdue(DateTime today) => (t) {
        if (t.dueAt == null) return false;
        final due = t.dueAt!.toLocal();
        // 带时刻的按时刻判过期；仅日期（00:00）按当日结束仍未完成才算过期
        final isTimeless = due.hour == 0 && due.minute == 0;
        return isTimeless
            ? today.isAfter(DateUtilsX.startOfDay(due))
            : now().isAfter(due);
      };

  DateTime now() => DateTime.now();

  int Function(ScheduleItem, ScheduleItem) _comparator(DateTime now) {
    int cmpDue(ScheduleItem a, ScheduleItem b) {
      final da = a.dueAt, db = b.dueAt;
      if (da == null && db == null) return 0;
      if (da == null) return 1; // 无日期永远置底
      if (db == null) return -1;
      final r = da.compareTo(db);
      return _asc ? r : -r;
    }

    int cmpPriority(ScheduleItem a, ScheduleItem b) =>
        _asc ? a.priority.compareTo(b.priority) : b.priority.compareTo(a.priority);

    int cmpCreated(ScheduleItem a, ScheduleItem b) =>
        _asc ? a.createdAt.compareTo(b.createdAt) : b.createdAt.compareTo(a.createdAt);

    return switch (_sort) {
      TaskSort.due => (a, b) {
          final r = cmpDue(a, b);
          if (r != 0) return r;
          final p = cmpPriority(a, b);
          return p != 0 ? p : cmpCreated(a, b);
        },
      TaskSort.priority => (a, b) {
          final p = cmpPriority(a, b);
          if (p != 0) return p;
          return cmpDue(a, b);
        },
      TaskSort.created => (a, b) {
          final r = cmpCreated(a, b);
          if (r != 0) return r;
          return cmpDue(a, b);
        },
    };
  }

  String _sortLabel() => switch (_sort) {
        TaskSort.due => _asc ? '截止时间 ↑ 近→远' : '截止时间 ↓ 远→近',
        TaskSort.priority => _asc ? '优先级 ↑ 低→高' : '优先级 ↓ 高→低',
        TaskSort.created => _asc ? '创建时间 ↑ 早→新' : '创建时间 ↓ 新→早',
      };

  String _emptyTitle() => switch (_tab) {
        TaskTab.todo => '没有待完成的任务',
        TaskTab.overdue => '没有已过期的任务',
        TaskTab.undated => '没有无日期任务',
        TaskTab.done => '还没有完成的任务',
        TaskTab.all => _q.isEmpty ? '还没有任务' : '没有匹配的任务',
      };

  String _emptySub() => switch (_tab) {
        TaskTab.overdue => '清清爽爽，太棒了',
        TaskTab.done => '完成第一个任务就会出现在这里',
        _ => _q.isNotEmpty ? '换个关键词试试' : '点右上角新建一条',
      };

  Future<void> _newTask() async {
    await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
      builder: (_) => const ItemEditor(initialKind: ItemKind.task),
    ));
  }

  void _showSortMenu(BuildContext context) {
    final c = colorsOf(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('排序方式', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 8),
            RadioGroup<TaskSort>(
              groupValue: _sort,
              onChanged: (v) {
                if (v == null) return;
                Navigator.pop(ctx);
                setState(() => _sort = v);
              },
              child: Column(children: [
                for (final (s, label) in [
                  (TaskSort.due, '按截止时间（无日期置底）'),
                  (TaskSort.priority, '按优先级'),
                  (TaskSort.created, '按创建时间'),
                ])
                  RadioListTile<TaskSort>(
                    dense: true,
                    value: s,
                    title: Text(label, style: TextStyle(fontSize: 13.5, color: c.text)),
                    activeColor: c.primary,
                  ),
              ]),
            ),
            Divider(color: c.divider, height: 1),
            RadioGroup<bool>(
              groupValue: _asc,
              onChanged: (v) {
                if (v == null) return;
                Navigator.pop(ctx);
                setState(() => _asc = v);
              },
              child: Column(children: [
                RadioListTile<bool>(
                  dense: true,
                  value: true,
                  title: Text('升序（近→远 / 低→高 / 早→新）', style: TextStyle(fontSize: 13, color: c.textSub)),
                  activeColor: c.primary,
                ),
                RadioListTile<bool>(
                  dense: true,
                  value: false,
                  title: Text('降序（远→近 / 高→低 / 新→早）', style: TextStyle(fontSize: 13, color: c.textSub)),
                  activeColor: c.primary,
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _TaskCard extends ConsumerWidget {
  const _TaskCard({required this.item, required this.now});
  final ScheduleItem item;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final due = item.dueAt?.toLocal();
    final timeOverdue = !item.isCompleted && due != null &&
        (due.hour != 0 || due.minute != 0) && now.isAfter(due);
    final dayOverdue = !item.isCompleted && due != null &&
        (due.hour == 0 && due.minute == 0) &&
        DateUtilsX.startOfDay(now).isAfter(DateUtilsX.startOfDay(due));

    return SqListTileRow(
      onTap: () => showItemDetail(context, ref, item),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          _CheckCircle(
            c: c,
            done: item.isCompleted,
            onTap: () async {
              await ref.read(itemActionsProvider).toggleDone(item);
              if (context.mounted && !item.isCompleted) {
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(SnackBar(
                    content: Text('已完成「${item.title}」'),
                    action: SnackBarAction(
                      label: '撤销',
                      onPressed: () => ref.read(itemActionsProvider).toggleDone(item),
                    ),
                  ));
              }
            },
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Text(item.title,
                maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600,
                    color: item.isCompleted ? c.textFaint : c.text,
                    decoration: item.isCompleted ? TextDecoration.lineThrough : null)),
          ),
          if (item.priority > 0)
            SqTag(switch (item.priority) { 3 => '高', 2 => '中', _ => '低' },
                color: switch (item.priority) { 3 => c.danger, 2 => c.warning, _ => c.textFaint },
                outline: true),
        ]),
        const SizedBox(height: 5),
        Padding(
          padding: const EdgeInsets.only(left: 32),
          child: Row(children: [
            if (item.dueAt != null)
              Flexible(child: Text(_dueText(), maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5,
                      color: (timeOverdue || dayOverdue) ? c.danger : c.textSub,
                      fontWeight: (timeOverdue || dayOverdue) ? FontWeight.w700 : FontWeight.w400)))
            else
              Text('无日期', style: TextStyle(fontSize: 11.5, color: c.textFaint)),
            if (item.isCompleted) ...[
              const SizedBox(width: 8),
              SqTag('已完成', color: c.success),
            ],
            const Spacer(),
            Icon(Icons.chevron_right_rounded, size: 18, color: c.textFaint),
          ]),
        ),
      ]),
    );
  }

  String _dueText() {
    final due = item.dueAt!.toLocal();
    final diff = DateUtilsX.startOfDay(due).difference(DateUtilsX.startOfDay(now)).inDays;
    if (item.isCompleted) return DateUtilsX.ymd(due);
    if (diff == 0) return '今天 ${DateUtilsX.hm(due)}';
    if (diff == 1) return '明天 ${DateUtilsX.hm(due)}';
    if (diff < 0) return '逾期 ${-diff} 天 · ${DateUtilsX.ymd(due)}';
    return '$diff 天后 · ${DateUtilsX.ymd(due)}';
  }
}

/// 圆形勾选（勾选后缩放动效）。
class _CheckCircle extends StatefulWidget {
  const _CheckCircle({required this.c, required this.done, required this.onTap});
  final ScheduleColors c;
  final bool done;
  final VoidCallback onTap;
  @override
  State<_CheckCircle> createState() => _CheckCircleState();
}

class _CheckCircleState extends State<_CheckCircle> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 240));
  late bool _on = widget.done;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return InkWell(
      onTap: () {
        setState(() => _on = !_on);
        _ctrl.forward(from: 0);
        widget.onTap();
      },
      borderRadius: BorderRadius.circular(99),
      child: ScaleTransition(
        scale: Tween(begin: 1.0, end: 0.85)
            .animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutBack)),
        child: Container(
          width: 21,
          height: 21,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: _on ? c.primary : c.line, width: 1.8),
            color: _on ? c.primary : Colors.transparent,
          ),
          child: _on ? Icon(Icons.check_rounded, size: 13, color: c.onPrimary) : null,
        ),
      ),
    );
  }
}
