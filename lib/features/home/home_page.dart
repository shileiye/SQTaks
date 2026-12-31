import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/schedule_item.dart';
import '../../core/navigation/navigation_provider.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_status.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/adaptive_scaffold.dart';
import '../../shared/widgets/app_shell.dart';
import '../../shared/widgets/sq.dart';
import '../schedule/item_detail.dart';

/// 导航快捷扩展：StateProvider 通过 ProviderContainer 直接读写。
extension _NavGo on BuildContext {
  void goTab(AppView v) =>
      ProviderScope.containerOf(this).read(appViewProvider.notifier).state = v;
  void openReview() {
    final container = ProviderScope.containerOf(this);
    container.read(appViewProvider.notifier).state = AppView.more;
    container.read(moreRouteProvider.notifier).state = 'review';
  }
}

/// 首页：回答「同步是否正常、最近要做什么」。
/// 同步状态 + 数据概览 + 条件裁决入口 + 最近日程 + 最近任务。
class HomePage extends ConsumerWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final stats = ref.watch(cacheStatsProvider).value ?? const {};
    final conflicts = stats['conflicts'] ?? 0;
    final sync = ref.watch(syncStatusProvider);

    return SqPageBody(
      maxWidth: 1080,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SqPageHeader(
          title: '首页',
          subtitle: '同步是否正常 · 最近要做什么',
        ),
        _SyncCard(c: c, sync: sync,
            onSyncNow: () => unawaited(ref.read(syncControllerProvider.notifier).syncAll())),
        const SizedBox(height: 14),
        _OverviewRow(c: c, stats: stats),
        if (conflicts > 0) ...[
          const SizedBox(height: 14),
          _ConflictEntry(c: c, count: conflicts),
        ],
        const SizedBox(height: 18),
        const _RecentSchedule(),
        const SizedBox(height: 18),
        const _RecentTasks(),
      ]),
    );
  }
}

// ---------------- 同步状态卡 ----------------
class _SyncCard extends StatelessWidget {
  const _SyncCard({required this.c, required this.sync, required this.onSyncNow});
  final ScheduleColors c;
  final SyncStatus sync;
  final VoidCallback onSyncNow;

  @override
  Widget build(BuildContext context) {
    final ok = !sync.hasError;
    final tone = sync.running ? c.primary : (ok ? c.success : c.warning);
    final time = sync.latestSuccessAt != null ? _fmtShort(sync.latestSuccessAt!) : '尚未同步';
    final result = sync.hasError ? '部分来源失败' : '全部成功';
    return SqCard(
      color: c.surface,
      child: Row(children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), shape: BoxShape.circle),
          child: sync.running
              ? Padding(
                  padding: const EdgeInsets.all(11),
                  child: CircularProgressIndicator(strokeWidth: 2.4, color: tone))
              : Icon(ok ? Icons.check_circle_outline_rounded : Icons.report_problem_rounded,
                  size: 23, color: tone),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(sync.running ? '正在同步…' : (ok ? '同步一切正常' : '同步需要关注'),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 3),
            Text('最近同步 $time · $result',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: c.textFaint)),
          ]),
        ),
        const SizedBox(width: 8),
        FilledButton.icon(
          onPressed: sync.running ? null : onSyncNow,
          icon: Icon(sync.running ? Icons.hourglass_top_rounded : Icons.sync_rounded, size: 16),
          label: Text(sync.running ? '同步中' : '立即同步', maxLines: 1),
          style: FilledButton.styleFrom(
              backgroundColor: tone,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              minimumSize: const Size(0, 38),
              textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        ),
      ]),
    );
  }

}

// ---------------- 数据概览 ----------------
class _OverviewRow extends StatelessWidget {
  const _OverviewRow({required this.c, required this.stats});
  final ScheduleColors c;
  final Map<String, int> stats;

  @override
  Widget build(BuildContext context) {
    final events = stats['events'] ?? 0;
    final tasks = stats['tasks'] ?? 0;
    final contacts = stats['contacts'] ?? 0;
    final compact = MediaQuery.sizeOf(context).width < AppShell.wideBreakpoint;

    Widget iconBox(IconData icon, Color accent, {double size = 38}) => Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(11)),
          child: Icon(icon, size: size * 0.5, color: accent),
        );

    /// 数值行：FittedBox 缩放保证「N 项 / N 条 / N 位」永远单行不折行。
    Widget valueLine(String valueText, Color accent, {double fontSize = 19}) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(valueText, maxLines: 1, style: TextStyle(
              fontSize: fontSize, fontWeight: FontWeight.w800, color: accent, letterSpacing: 0.3)),
        );

    Widget metric(String valueText, String label, String sub, IconData icon, Color accent, VoidCallback onTap) {
      if (compact) {
        // 窄屏：纵向紧凑（图标行 + 数值 + 分类名），不显示会截断的副注
        return SqCard(
          onTap: onTap,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              iconBox(icon, accent, size: 32),
              Icon(Icons.chevron_right_rounded, size: 15, color: c.textFaint),
            ]),
            const SizedBox(height: 10),
            valueLine(valueText, accent, fontSize: 18),
            const SizedBox(height: 3),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c.textSub)),
          ]),
        );
      }
      return SqCard(
        onTap: onTap,
        child: Row(children: [
          iconBox(icon, accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              valueLine(valueText, c.text),
              Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.textSub)),
              const SizedBox(height: 2),
              Text(sub, style: TextStyle(fontSize: 10.5, color: c.textFaint),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
        ]),
      );
    }

    // 滚动上下文内高度无界：Row 的 CrossAxisAlignment.stretch 会触发布局崩溃（v0.4.1 修复），
    // 改用 IntrinsicHeight 保持三卡等高。
    return IntrinsicHeight(
      child: Row(children: [
        Expanded(child: metric('$events 项', '日程', '点按进入日程页', Icons.event_note_outlined, c.primary,
            () => context.goTab(AppView.schedule))),
        const SizedBox(width: 10),
        Expanded(child: metric('$tasks 条', '任务', '点按进入任务页', Icons.checklist_rounded, c.gold,
            () => context.goTab(AppView.tasks))),
        const SizedBox(width: 10),
        Expanded(child: metric('$contacts 位', '联系人', '点按进入联系人页', Icons.diversity_3_outlined, c.success,
            () => context.goTab(AppView.contacts))),
      ]),
    );
  }
}

// ---------------- 条件裁决入口 ----------------
class _ConflictEntry extends StatelessWidget {
  const _ConflictEntry({required this.c, required this.count});
  final ScheduleColors c;
  final int count;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => context.openReview(),
      borderRadius: BorderRadius.circular(kRadiusCard),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.warning.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(kRadiusCard),
          border: Border.all(color: c.warning.withValues(alpha: 0.45)),
        ),
        child: Row(children: [
          Icon(Icons.compare_arrows_rounded, color: c.warning, size: 22),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$count 条差异待裁决',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 2),
            Text('系统与远端同时修改，逐条选择保留来源或批量应用',
                style: TextStyle(fontSize: 11.5, color: c.textFaint)),
          ])),
          const Icon(Icons.chevron_right_rounded),
        ]),
      ),
    );
  }
}

// ---------------- 最近日程 ----------------
class _RecentSchedule extends ConsumerWidget {
  const _RecentSchedule();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final items = ref.watch(itemsProvider).value ?? const <ScheduleItem>[];
    final calFilter = _calendarFilter(ref);
    final visible = _eventsForHome(items, calFilter);
    final now = DateTime.now();
    final today = DateUtilsX.startOfDay(now);

    // 今天全部 + 之后最多 10 条
    final todays = visible.where((e) => DateUtilsX.isSameDay(DateUtilsX.itemDay(e), today)).toList()
      ..sort((a, b) => (a.effectiveStart ?? a.createdAt).compareTo(b.effectiveStart ?? b.createdAt));
    final upcoming = visible
        .where((e) => DateUtilsX.itemDay(e).isAfter(today))
        .toList()
      ..sort((a, b) => (a.effectiveStart ?? a.createdAt).compareTo(b.effectiveStart ?? b.createdAt));
    final list = [...todays, ...upcoming.take(10 - todays.length > 0 ? 10 - todays.length : 0)];

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SqSectionTitle('最近日程', icon: Icons.event_note_outlined, trailing: TextButton(
        onPressed: () => context.goTab(AppView.schedule),
        child: Text('更多', style: TextStyle(fontSize: 12.5, color: c.primary)),
      )),
      SqCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: list.isEmpty
            ? SqEmpty('今天没有日程', subtitle: '进入日程页新建一条安排', icon: Icons.event_available_outlined)
            : Column(children: [
                for (var i = 0; i < list.length; i++)
                  _EventRow(item: list[i], showDate: !DateUtilsX.isSameDay(DateUtilsX.itemDay(list[i]), today)),
              ]),
      ),
    ]);
  }
}

Set<String> _calendarFilter(WidgetRef ref) =>
    ref.watch(visibleCalendarIdsProvider).toSet();

List<ScheduleItem> _eventsForHome(List<ScheduleItem> items, Set<String> visible) =>
    items.where((e) => e.kind == ItemKind.event && !e.deleted && visible.contains(e.calendarId)).toList();

class _EventRow extends ConsumerWidget {
  const _EventRow({required this.item, this.showDate = false});
  final ScheduleItem item;
  final bool showDate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final cal = ref.watch(calendarsProvider).value ?? const [];
    final calMap = cal.where((m) => m['id'] == item.calendarId).firstOrNull;
    final color = c.calendarColor(item.colorHex ?? (calMap?['color_hex'] as String?), item.calendarId.hashCode);
    final ended = itemHasEnded(item, DateTime.now());
    final live = !ended &&
        !item.allDay &&
        item.startAt != null &&
        item.endAt != null &&
        DateTime.now().isAfter(item.startAt!.toLocal()) &&
        DateTime.now().isBefore(item.endAt!.toLocal());

    return InkWell(
      onTap: () => showItemDetail(context, ref, item),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
        child: Row(children: [
          Container(width: 3.5, height: 34, decoration: BoxDecoration(
              color: ended ? color.withValues(alpha: 0.35) : color, borderRadius: BorderRadius.circular(4))),
          const SizedBox(width: 11),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(child: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600,
                      color: ended ? c.textFaint : c.text))),
              if (live) ...[
                const SizedBox(width: 6),
                SqTag('进行中', color: c.primary),
              ],
              if (ended && !item.isCompleted) ...[
                const SizedBox(width: 6),
                SqTag('已结束', color: c.textFaint, outline: true),
              ],
            ]),
            const SizedBox(height: 2),
            Text(_timeLine(), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: ended ? c.textFaint : c.textSub)),
          ])),
          if (showDate) ...[
            const SizedBox(width: 6),
            Text(_dateTag(), style: TextStyle(fontSize: 11, color: c.textFaint)),
          ],
        ]),
      ),
    );
  }

  String _timeLine() {
    if (item.allDay) return '全天';
    final s = item.startAt;
    if (s == null) return '未排期';
    final e = item.endAt;
    return e != null && e.isAfter(s) ? '${DateUtilsX.hm(s)} – ${DateUtilsX.hm(e)}' : DateUtilsX.hm(s);
  }

  String _dateTag() {
    final d = DateUtilsX.itemDay(item);
    final diff = d.difference(DateUtilsX.startOfDay(DateTime.now())).inDays;
    return switch (diff) { 1 => '明天', 2 => '后天', _ => '${d.month} 月 ${d.day} 日' };
  }
}

// ---------------- 最近任务 ----------------
class _RecentTasks extends ConsumerWidget {
  const _RecentTasks();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final items = ref.watch(itemsProvider).value ?? const <ScheduleItem>[];
    final now = DateTime.now();
    final open = items
        .where((t) => t.kind == ItemKind.task && !t.deleted && !t.isCompleted)
        .toList()
      ..sort(_taskCompare(DateTime.now()));
    final list = open.take(20).toList();

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SqSectionTitle('最近任务 · 未完成 ${open.length} 条', icon: Icons.checklist_rounded, trailing: TextButton(
        onPressed: () => context.goTab(AppView.tasks),
        child: Text('更多', style: TextStyle(fontSize: 12.5, color: c.primary)),
      )),
      SqCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: list.isEmpty
            ? SqEmpty('没有待办任务', subtitle: '全部完成，轻松一天', icon: Icons.emoji_events_outlined)
            : Column(children: [
                for (final t in list) _TaskRow(item: t, now: now),
              ]),
      ),
    ]);
  }
}

int Function(ScheduleItem, ScheduleItem) _taskCompare(DateTime now) => (a, b) {
      // 截止时间近→远（无日期置底）→ 优先级高→低 → 创建时间近→远
      final da = a.dueAt, db = b.dueAt;
      if (da == null && db == null) {
        final p = b.priority.compareTo(a.priority);
        return p != 0 ? p : b.createdAt.compareTo(a.createdAt);
      }
      if (da == null) return 1;
      if (db == null) return -1;
      return da.compareTo(db);
    };

class _TaskRow extends ConsumerWidget {
  const _TaskRow({required this.item, required this.now});
  final ScheduleItem item;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final overdue = item.dueAt != null && now.isAfter(item.dueAt!.toLocal());
    return InkWell(
      onTap: () => showItemDetail(context, ref, item),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
        child: Row(children: [
          _CheckBox(c: c, onTap: () => _complete(context, ref)),
          const SizedBox(width: 11),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.text)),
            const SizedBox(height: 2),
            Row(children: [
              if (item.dueAt != null)
                Flexible(child: Text(_dueText(), maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5,
                        color: overdue ? c.danger : c.textSub, fontWeight: overdue ? FontWeight.w700 : FontWeight.w400)))
              else
                Text('无日期', style: TextStyle(fontSize: 11.5, color: c.textFaint)),
              if (item.priority > 0) ...[
                const SizedBox(width: 8),
                SqTag(_prioLabel(item.priority), color: switch (item.priority) { 3 => c.danger, 2 => c.warning, _ => c.textFaint }, outline: true),
              ],
            ]),
          ])),
        ]),
      ),
    );
  }

  String _prioLabel(int p) => switch (p) { 3 => '高', 2 => '中', _ => '低' };

  String _dueText() {
    final due = item.dueAt!.toLocal();
    final diff = DateUtilsX.startOfDay(due).difference(DateUtilsX.startOfDay(now)).inDays;
    if (diff == 0) return '今天 ${DateUtilsX.hm(due)}';
    if (diff == 1) return '明天 ${DateUtilsX.hm(due)}';
    if (diff < 0) return '逾期 ${-diff} 天 · ${DateUtilsX.ymd(due)}';
    return '$diff 天后 · ${DateUtilsX.ymd(due)}';
  }

  Future<void> _complete(BuildContext context, WidgetRef ref) async {
    await ref.read(itemActionsProvider).toggleDone(item);
    if (context.mounted) {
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
  }
}

/// 自绘勾选框（完成动效：缩放 + 打勾）。
class _CheckBox extends StatefulWidget {
  const _CheckBox({required this.c, required this.onTap});
  final ScheduleColors c;
  final VoidCallback onTap;
  @override
  State<_CheckBox> createState() => _CheckBoxState();
}

class _CheckBoxState extends State<_CheckBox> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 240));
  bool _pressed = false;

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
        setState(() => _pressed = true);
        _ctrl.forward().then((_) => widget.onTap());
      },
      borderRadius: BorderRadius.circular(99),
      child: ScaleTransition(
        scale: Tween(begin: 1.0, end: 0.82).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOut)),
        child: Container(
          width: 21,
          height: 21,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: _pressed ? c.primary : c.line, width: 1.8),
            color: _pressed ? c.tint : Colors.transparent,
          ),
          child: _pressed
              ? Icon(Icons.check_rounded, size: 13, color: c.primary)
              : null,
        ),
      ),
    );
  }
}

String _fmtShort(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final sameDay = d.year == now.year && d.month == now.month && d.day == now.day;
  return sameDay ? '今天 ${two(d.hour)}:${two(d.minute)}' : '${d.year}-${two(d.month)}-${two(d.day)}';
}
