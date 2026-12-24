import 'package:material_ui/material_ui.dart';

import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/common.dart';

enum TaskBucket { today, upcoming, all, completed, undated }

class TasksView extends StatelessWidget {
  final List<ScheduleItem> items;
  final TaskBucket bucket;
  final ValueChanged<TaskBucket> onBucketChanged;
  final String query;
  final void Function(ScheduleItem) onItemTap;
  final void Function(ScheduleItem) onToggleDone;
  final Color Function(ScheduleItem) colorOf;
  final VoidCallback onQuickAdd;

  const TasksView({
    super.key,
    required this.items,
    required this.bucket,
    required this.onBucketChanged,
    required this.query,
    required this.onItemTap,
    required this.onToggleDone,
    required this.colorOf,
    required this.onQuickAdd,
  });

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final now = DateTime.now();
    final today = DateUtilsX.startOfDay(now);
    final tasks = items.where((i) => i.kind == ItemKind.task &&
        (query.isEmpty || i.title.toLowerCase().contains(query.toLowerCase()))).toList();
    final filtered = tasks.where((t) => switch (bucket) {
      TaskBucket.today => !t.isCompleted && t.effectiveStart != null &&
          !DateUtilsX.startOfDay(t.effectiveStart!).isAfter(today),
      TaskBucket.upcoming => !t.isCompleted && t.effectiveStart != null &&
          DateUtilsX.startOfDay(t.effectiveStart!).isAfter(today),
      TaskBucket.completed => t.isCompleted,
      TaskBucket.undated => t.effectiveStart == null,
      TaskBucket.all => true,
    }).toList()
      ..sort((a, b) {
        if (a.isCompleted != b.isCompleted) return a.isCompleted ? 1 : -1;
        if (a.priority != b.priority) return b.priority.compareTo(a.priority);
        return (a.effectiveStart?.millisecondsSinceEpoch ?? 0)
            .compareTo(b.effectiveStart?.millisecondsSinceEpoch ?? 0);
      });

    return Row(
      children: [
        // PAD/桌面端左侧智能清单；手机端由外层自适应切换
        if (MediaQuery.sizeOf(context).width >= 600)
          SizedBox(
            width: 180,
            child: Container(
              color: c.surface,
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('智能清单', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSub)),
                  const SizedBox(height: 10),
                  for (final b in TaskBucket.values)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _BucketTile(bucket: b, selected: bucket == b, c: c,
                          onTap: () => onBucketChanged(b)),
                    ),
                ],
              ),
            ),
          ),
        Expanded(
          child: Column(
            children: [
              if (MediaQuery.sizeOf(context).width < 600)
                SizedBox(
                  height: 46,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    itemCount: TaskBucket.values.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, i) => ChoiceChip(
                      label: Text(_bucketLabel(TaskBucket.values[i])),
                      selected: bucket == TaskBucket.values[i],
                      onSelected: (_) => onBucketChanged(TaskBucket.values[i]),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                child: Row(
                  children: [
                    Text('${_bucketLabel(bucket)} · ${filtered.length} 项',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
                    const Spacer(),
                    Text('点击圆圈标记完成', style: TextStyle(fontSize: 11, color: c.textSub)),
                  ],
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? EmptyState(title: '没有待办任务', subtitle: '保持清爽，或添加一条新任务',
                        onAction: onQuickAdd, actionLabel: '新建任务')
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (_, i) {
                          final t = filtered[i];
                          final overdue = !t.isCompleted && t.effectiveStart != null &&
                              DateUtilsX.startOfDay(t.effectiveStart!).isBefore(today);
                          return Container(
                            decoration: BoxDecoration(color: c.surface,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: c.divider)),
                            child: ListTile(
                              leading: InkWell(
                                onTap: () => onToggleDone(t),
                                child: Padding(
                                  padding: const EdgeInsets.all(8),
                                  child: Icon(
                                    t.isCompleted ? Icons.check_box : Icons.check_box_outline_blank,
                                    color: t.isCompleted ? c.success : c.textSub, size: 20),
                                ),
                              ),
                              title: Text(t.title,
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600,
                                      color: t.isCompleted ? c.textSub : c.text,
                                      decoration: t.isCompleted ? TextDecoration.lineThrough : null)),
                              subtitle: Row(
                                children: [
                                  Icon(Icons.circle, size: 8, color: colorOf(t)),
                                  const SizedBox(width: 6),
                                  Text(
                                    t.effectiveStart == null
                                        ? '无日期'
                                        : '${DateUtilsX.friendlyDay(t.effectiveStart!, now)}'
                                            '${!t.allDay && t.startAt != null ? ' ${DateUtilsX.hm(t.startAt!)}' : ''}',
                                    style: TextStyle(fontSize: 11,
                                        color: overdue ? c.danger : c.textSub),
                                  ),
                                ],
                              ),
                              trailing: _PriorityTag(priority: t.priority, c: c),
                              onTap: () => onItemTap(t),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static String _bucketLabel(TaskBucket b) => switch (b) {
        TaskBucket.today => '今天',
        TaskBucket.upcoming => '即将到来',
        TaskBucket.all => '全部任务',
        TaskBucket.completed => '已完成',
        TaskBucket.undated => '无日期',
      };
}

class _BucketTile extends StatelessWidget {
  final TaskBucket bucket;
  final bool selected;
  final ScheduleColors c;
  final VoidCallback onTap;
  const _BucketTile({required this.bucket, required this.selected, required this.c, required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(color: selected ? c.surfaceAlt : null,
              borderRadius: BorderRadius.circular(8)),
          alignment: Alignment.centerLeft,
          child: Text(TasksView._bucketLabel(bucket),
              style: TextStyle(fontSize: 12, fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? c.primary : c.text)),
        ),
      );
}

class _PriorityTag extends StatelessWidget {
  final int priority;
  final ScheduleColors c;
  const _PriorityTag({required this.priority, required this.c});
  @override
  Widget build(BuildContext context) {
    if (priority == 0) return const SizedBox.shrink();
    final label = switch (priority) { 3 => '高', 2 => '中', _ => '低' };
    final color = priority == 3 ? c.danger : (priority == 2 ? c.warning : c.textSub);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(6)),
      child: Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: color)),
    );
  }
}
