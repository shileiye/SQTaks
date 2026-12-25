import 'package:material_ui/material_ui.dart';
import '../../core/models/schedule_item.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';

/// 日历清单展示名：远程/本地清单可设置别名，别名优先于原始名称。
String calendarDisplayName(Map<String, Object?> cal) {
  final alias = (cal['alias'] as String?)?.trim() ?? '';
  if (alias.isNotEmpty) return alias;
  return cal['name'] as String? ?? '';
}

/// 通讯录展示名：同样支持别名优先。
String addressBookDisplayName(Map<String, Object?> book) {
  final alias = (book['alias'] as String?)?.trim() ?? '';
  if (alias.isNotEmpty) return alias;
  return book['name'] as String? ?? '';
}

class EmptyState extends StatelessWidget {
  final String title;
  final String subtitle;
  final VoidCallback? onAction;
  final String actionLabel;
  const EmptyState({
    super.key,
    this.title = '暂无安排',
    this.subtitle = '点击右上角新建，开始规划这一天',
    this.onAction,
    this.actionLabel = '新建日程',
  });

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.event_available_outlined, size: 56, color: c.divider),
          const SizedBox(height: 16),
          Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: c.text)),
          const SizedBox(height: 6),
          Text(subtitle, style: TextStyle(fontSize: 12, color: c.textSub)),
          if (onAction != null) ...[
            const SizedBox(height: 18),
            FilledButton(onPressed: onAction, child: Text(actionLabel)),
          ],
        ],
      ),
    );
  }
}

class LoadingSkeleton extends StatelessWidget {
  const LoadingSkeleton({super.key, this.rows = 5});
  final int rows;
  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: rows,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (_, i) => Container(
        height: 56,
        decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(8)),
      ),
    );
  }
}

class StatusChip extends StatelessWidget {
  final String label;
  final Color color;
  final IconData? icon;
  const StatusChip({super.key, required this.label, required this.color, this.icon});

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(100)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon ?? Icons.circle, size: 8, color: color),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: c.textSub)),
        ],
      ),
    );
  }
}

/// 日历格与列表中共用的事件/任务条，颜色直接来自 Ardot 主题色板。
class ScheduleTile extends StatelessWidget {
  final ScheduleItem item;
  final Color color;
  final bool compact;
  final VoidCallback? onTap;
  final VoidCallback? onToggleDone;
  const ScheduleTile({
    super.key,
    required this.item,
    required this.color,
    this.compact = false,
    this.onTap,
    this.onToggleDone,
  });

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final isTask = item.kind == ItemKind.task;
    final bg = isTask ? c.surfaceAlt : color;
    final fg = isTask ? c.text : (color.computeLuminance() > 0.62 ? c.text : c.onPrimary);
    final timeLabel = item.allDay
        ? '全天'
        : item.startAt != null
            ? '${DateUtilsX.hm(item.startAt!)}${item.endAt != null ? ' - ${DateUtilsX.hm(item.endAt!)}' : ''}'
            : item.dueAt != null
                ? '截止 ${DateUtilsX.hm(item.dueAt!)}'
                : '无日期';
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(6),
          border: isTask ? Border.all(color: c.primary.withValues(alpha: 0.7), width: 1) : null,
        ),
        child: Row(
          children: [
            if (isTask && onToggleDone != null)
              Padding(
                padding: const EdgeInsets.only(right: 5),
                child: InkWell(
                  onTap: onToggleDone,
                  child: Icon(
                    item.isCompleted ? Icons.check_box : Icons.check_box_outline_blank,
                    size: 13,
                    color: item.isCompleted ? c.success : c.textSub,
                  ),
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: compact ? 10 : 12, fontWeight: FontWeight.w600,
                        color: item.isCompleted ? c.textSub : fg,
                        decoration: item.isCompleted ? TextDecoration.lineThrough : null),
                  ),
                  if (!compact)
                    Text(timeLabel, maxLines: 1, style: TextStyle(fontSize: 10, color: fg.withValues(alpha: 0.85))),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String formatRange(DateTime from, DateTime to, bool yearMode) {
  if (yearMode) return '${from.year} 年';
  if (from.year == to.year && from.month == to.month) {
    return '${from.year}年${from.month}月${from.day}日 — ${to.day}日';
  }
  if (from.year == to.year) {
    return '${from.year}年${from.month}月${from.day}日 — ${to.month}月${to.day}日';
  }
  return '${DateUtilsX.ymd(from)} — ${DateUtilsX.ymd(to)}';
}

/// 同步时间展示：最近一次成功同步的本地时间；无记录时明确显示「尚未同步」。
String formatLastSyncTime(Object? lastSyncMs) {
  if (lastSyncMs is! int || lastSyncMs <= 0) return '尚未成功同步';
  final d = DateTime.fromMillisecondsSinceEpoch(lastSyncMs);
  String two(int v) => v.toString().padLeft(2, '0');
  final now = DateTime.now();
  final sameDay = d.year == now.year && d.month == now.month && d.day == now.day;
  final time = '${two(d.hour)}:${two(d.minute)}';
  return sameDay ? '今天 $time' : '${d.year}-${two(d.month)}-${two(d.day)} $time';
}

/// 文本输入弹窗：由 State 持有 TextEditingController，避免弹窗关闭动画期间控制器被提前释放。
/// 返回 null 表示取消；allowClear 时点击「清除别名」返回空字符串。
class TextPromptDialog extends StatefulWidget {
  final Key? fieldKey;
  final Key? confirmKey;
  final String title;
  final String? description;
  final String label;
  final String? hintText;
  final String? helperText;
  final String initialValue;
  final String confirmLabel;
  final int? maxLength;
  final bool allowClear;
  final String? requiredMessage;

  const TextPromptDialog({
    super.key,
    this.fieldKey,
    this.confirmKey,
    required this.title,
    this.description,
    required this.label,
    this.hintText,
    this.helperText,
    this.initialValue = '',
    this.confirmLabel = '保存',
    this.maxLength,
    this.allowClear = false,
    this.requiredMessage,
  });

  @override
  State<TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<TextPromptDialog> {
  late final TextEditingController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return AlertDialog(
      backgroundColor: c.surface,
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.description != null && widget.description!.isNotEmpty) ...[
              Text(widget.description!, style: TextStyle(fontSize: 11, color: c.textSub, height: 1.4)),
              const SizedBox(height: 10),
            ],
            TextField(
              key: widget.fieldKey,
              controller: _controller,
              autofocus: true,
              maxLength: widget.maxLength,
              decoration: InputDecoration(
                labelText: widget.label,
                hintText: widget.hintText,
                helperText: widget.helperText,
                helperMaxLines: 2,
                errorText: _error,
              ),
            ),
            if (widget.allowClear && widget.initialValue.trim().isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => Navigator.pop(context, ''),
                  child: const Text('清除别名'),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          key: widget.confirmKey,
          onPressed: () {
            final value = _controller.text.trim();
            if (widget.requiredMessage != null && value.isEmpty) {
              setState(() => _error = widget.requiredMessage);
              return;
            }
            Navigator.pop(context, value);
          },
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
