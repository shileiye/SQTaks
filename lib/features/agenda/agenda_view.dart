import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/common.dart';

class AgendaView extends StatelessWidget {
  final DateTime anchor;
  final List<ScheduleItem> items;
  final String query;
  final void Function(ScheduleItem) onItemTap;
  final void Function(ScheduleItem) onToggleDone;
  final Color Function(ScheduleItem) colorOf;
  final VoidCallback onQuickAdd;

  const AgendaView({
    super.key,
    required this.anchor,
    required this.items,
    required this.query,
    required this.onItemTap,
    required this.onToggleDone,
    required this.colorOf,
    required this.onQuickAdd,
  });

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final filtered = items.where((i) =>
        query.isEmpty || i.title.toLowerCase().contains(query.toLowerCase()) ||
        i.description.toLowerCase().contains(query.toLowerCase())).toList();
    final grouped = <String, List<ScheduleItem>>{};
    final now = DateTime.now();
    final ordered = filtered.toList()
      ..sort((a, b) => (a.effectiveStart?.millisecondsSinceEpoch ?? 0)
          .compareTo(b.effectiveStart?.millisecondsSinceEpoch ?? 0));
    for (final item in ordered) {
      final d = item.effectiveStart ?? item.createdAt;
      final key = DateUtilsX.ymd(d);
      grouped.putIfAbsent(key, () => []).add(item);
    }
    final keys = grouped.keys.toList()..sort();
    if (keys.isEmpty) {
      return EmptyState(title: '暂无日程', subtitle: '没有符合条件的日程安排', onAction: onQuickAdd);
    }
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: keys.length,
      itemBuilder: (_, idx) {
        final key = keys[idx];
        final day = DateTime.parse(key);
        final list = grouped[key]!;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Text(DateUtilsX.friendlyDay(day, now),
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
                  const SizedBox(width: 8),
                  Text('${list.length} 项', style: TextStyle(fontSize: 11, color: c.textSub)),
                ],
              ),
            ),
            Container(
              decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.divider)),
              child: Column(
                children: [
                  for (var k = 0; k < list.length; k++)
                    Column(
                      children: [
                        if (k > 0) Divider(height: 1, color: c.divider),
                        ListTile(
                          leading: Container(width: 4, height: 36,
                              decoration: BoxDecoration(color: colorOf(list[k]),
                                  borderRadius: BorderRadius.circular(2))),
                          title: Text(list[k].title,
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text,
                                  decoration: list[k].isCompleted ? TextDecoration.lineThrough : null)),
                          subtitle: Text(
                            list[k].kind == ItemKind.task ? '任务 · ${list[k].location.isEmpty ? '无地点' : list[k].location}' :
                            (list[k].allDay ? '全天' : DateUtilsX.hm(list[k].effectiveStart!)),
                            style: TextStyle(fontSize: 11, color: c.textSub)),
                          trailing: list[k].kind == ItemKind.task
                              ? IconButton(onPressed: () => onToggleDone(list[k]),
                                  icon: Icon(list[k].isCompleted ? Icons.check_circle : Icons.radio_button_unchecked,
                                      color: list[k].isCompleted ? c.success : c.textSub))
                              : const Icon(Icons.chevron_right, size: 16),
                          onTap: () => onItemTap(list[k]),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        );
      },
    );
  }
}
