import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/schedule_item.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/app_shell.dart';
import '../../shared/widgets/common.dart';
import '../../shared/widgets/sq.dart';
import '../editor/item_editor.dart';

/// 日程 / 任务条目时间副标题。
String itemTimeText(ScheduleItem it) {
  if (it.allDay) {
    final last = DateUtilsX.allDayLastDate(it);
    final s = DateUtilsX.allDayDate(it.effectiveStart ?? it.createdAt);
    return DateUtilsX.isSameDay(s, last) ? '全天' : '${DateUtilsX.ymd(s)} → ${DateUtilsX.ymd(last)}';
  }
  final s = it.effectiveStart;
  if (s == null) return '未排期';
  final e = it.endAt;
  if (e != null && e.isAfter(s)) {
    return '${DateUtilsX.hm(s)} – ${DateUtilsX.hm(e)}';
  }
  return DateUtilsX.hm(s);
}

/// 判断日程是否已结束（当天结束时刻之后）。
bool itemHasEnded(ScheduleItem it, DateTime now) {
  if (it.isCompleted) return true;
  final end = it.endAt ?? it.effectiveStart;
  if (end == null) return false;
  final local = it.allDay
      ? DateTime(DateUtilsX.allDayLastDate(it).year, DateUtilsX.allDayLastDate(it).month,
          DateUtilsX.allDayLastDate(it).day, 23, 59, 59)
      : end.toLocal();
  return now.isAfter(local);
}

/// 条目详情弹层：查看 + 编辑 + 删除（首页 / 日程 / 任务共用）。
Future<void> showItemDetail(BuildContext context, WidgetRef ref, ScheduleItem item) async {
  final c = colorsOf(context);
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: c.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (ctx) => _ItemDetailSheet(item: item),
  );
}

class _ItemDetailSheet extends ConsumerWidget {
  const _ItemDetailSheet({required this.item});
  final ScheduleItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final cal = ref.watch(calendarsProvider).value ?? const [];
    final calName = cal.where((m) => m['id'] == item.calendarId).firstOrNull;
    final calColor = c.calendarColor(item.colorHex ?? (calName?['color_hex'] as String?),
        item.calendarId.hashCode);
    final wide = MediaQuery.sizeOf(context).width >= AppShell.wideBreakpoint;
    final now = DateTime.now();

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(color: calColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(item.title,
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.text)),
            ),
            SqIconButton(icon: Icons.close_rounded, onTap: () => Navigator.pop(context)),
          ]),
          const SizedBox(height: 4),
          Text(item.kind == ItemKind.task ? '任务' : '日程',
              style: TextStyle(fontSize: 11.5, color: c.textFaint, fontWeight: FontWeight.w600)),
          const SizedBox(height: 14),
          _row(c, Icons.event_outlined, itemTimeText(item) +
              (item.kind == ItemKind.task && item.dueAt != null && !item.isCompleted && now.isAfter(item.dueAt!.toLocal())
                  ? ' · 已过期' : '')),
          if (item.location.isNotEmpty) _row(c, Icons.place_outlined, item.location),
          if (item.description.isNotEmpty) _row(c, Icons.notes_outlined, item.description),
          if (calName != null) _row(c, Icons.layers_outlined, calendarDisplayName(calName)),
          if (item.priority > 0)
            _row(c, Icons.flag_outlined, switch (item.priority) { 3 => '高优先级', 2 => '中优先级', _ => '低优先级' }),
          const SizedBox(height: 18),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  Navigator.pop(context);
                  final ok = await showSqConfirm(context,
                      title: '删除「${item.title}」？',
                      message: '将同时从系统${item.kind == ItemKind.task ? '任务' : '日历'}与远端删除，此操作不可恢复。');
                  if (ok) {
                    await ref.read(itemActionsProvider).delete(item.uid);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已删除「${item.title}」')));
                    }
                  }
                },
                icon: Icon(Icons.delete_outline_rounded, size: 17, color: c.danger),
                label: Text('删除', style: TextStyle(color: c.danger)),
                style: OutlinedButton.styleFrom(
                    side: BorderSide(color: c.danger.withValues(alpha: 0.4)),
                    minimumSize: const Size(0, 44)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                onPressed: () {
                  Navigator.pop(context);
                  Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
                    builder: (_) => ItemEditor(item: item),
                  ));
                },
                icon: const Icon(Icons.edit_outlined, size: 17),
                label: const Text('编辑'),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
              ),
            ),
          ]),
          SizedBox(height: wide ? 0 : 4),
        ]),
      ),
    );
  }

  Widget _row(ScheduleColors c, IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 15, color: c.textFaint),
          const SizedBox(width: 9),
          Expanded(child: Text(text, style: TextStyle(fontSize: 13.5, color: c.textSub, height: 1.5))),
        ]),
      );
}
