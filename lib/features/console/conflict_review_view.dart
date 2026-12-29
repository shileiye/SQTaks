import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/sync/conflict_resolver.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';

/// v0.2.0 差异审阅：系统与远端同时修改同一条时并排展示两侧内容，
/// 逐条选择「保留系统 / 保留远端 / 保留两份」或批量应用同一策略。
class ConflictReviewView extends ConsumerWidget {
  const ConflictReviewView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final asyncRows = ref.watch(pendingConflictsProvider);
    return asyncRows.when(
      loading: () => const LoadingSkeleton(),
      error: (e, _) => EmptyState(title: '读取待裁决差异失败', subtitle: '$e'),
      data: (rows) {
        if (rows.isEmpty) {
          return const EmptyState(
            title: '没有待裁决差异',
            subtitle: '系统与远端内容保持一致；冲突产生时会在此逐条列出。',
          );
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: c.warning.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.warning.withValues(alpha: 0.4)),
              ),
              child: Row(children: [
                Icon(Icons.compare_arrows_rounded, color: c.warning),
                const SizedBox(width: 10),
                Expanded(child: Text('${rows.length} 条冲突等待裁决 · 双向对等，不自动覆盖',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text))),
              ]),
            ),
            const SizedBox(height: 12),
            for (final row in rows) _ConflictCard(c: c, row: row),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _apply(context, ref, ConflictChoice.keepSystem),
                  child: const Text('全部保留系统'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _apply(context, ref, ConflictChoice.keepRemote),
                  child: const Text('全部保留远端'),
                ),
              ),
            ]),
          ],
        );
      },
    );
  }

  Future<void> _apply(BuildContext context, WidgetRef ref, ConflictChoice choice, {int? id}) async {
    final result = await ref.read(syncControllerProvider.notifier).resolveConflicts(choice, id: id);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(result.ok
          ? '已应用 ${result.applied} 条裁决并同步'
          : '部分裁决失败：${result.errors.join('；')}'),
    ));
  }
}

class _ConflictCard extends StatelessWidget {
  final ScheduleColors c;
  final Map<String, Object?> row;
  const _ConflictCard({required this.c, required this.row});

  @override
  Widget build(BuildContext context) {
    final id = row['id'] as int;
    final entity = row['entity'] as String;
    final local = Map<String, Object?>.from(jsonDecode(row['local_json'] as String) as Map);
    final remote = Map<String, Object?>.from(jsonDecode(row['remote_json'] as String) as Map);
    final title = (local['title'] ?? local['display_name'] ?? '未命名').toString();
    final remoteTitle = (remote['title'] ?? remote['display_name'] ?? '未命名').toString();

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.divider),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(title,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.text))),
          _Tag(c: c, text: entity == 'contact' ? '联系人冲突' : (local['kind'] == 'task' ? '任务冲突' : '日程冲突')),
        ]),
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: _Side(c: c, label: '系统内容', title: title, map: local, bg: c.surfaceAlt)),
          const SizedBox(width: 10),
          Expanded(child: _Side(c: c, label: '远程 DAV', title: remoteTitle, map: remote,
              bg: c.primary.withValues(alpha: 0.08))),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: OutlinedButton(
            onPressed: () => _apply(context, ConflictChoice.keepSystem, id),
            child: const Text('保留系统', maxLines: 1),
          )),
          const SizedBox(width: 8),
          Expanded(child: FilledButton(
            onPressed: () => _apply(context, ConflictChoice.keepRemote, id),
            child: const Text('保留远端', maxLines: 1),
          )),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton(
            onPressed: () => _apply(context, ConflictChoice.keepBoth, id),
            child: const Text('保留两份', maxLines: 1),
          )),
        ]),
      ]),
    );
  }

  Future<void> _apply(BuildContext context, ConflictChoice choice, int id) async {
    final ref = ProviderScope.containerOf(context, listen: false);
    final result = await ref.read(syncControllerProvider.notifier).resolveConflicts(choice, id: id);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(result.ok ? '已裁决并同步' : '裁决失败：${result.errors.join('；')}'),
    ));
  }
}

class _Side extends StatelessWidget {
  final ScheduleColors c;
  final String label;
  final String title;
  final Map<String, Object?> map;
  final Color bg;
  const _Side({required this.c, required this.label, required this.title, required this.map, required this.bg});

  @override
  Widget build(BuildContext context) {
    final lines = <String>[title];
    final time = map['start_at'];
    if (time is int) {
      final dt = DateTime.fromMillisecondsSinceEpoch(time, isUtc: true).toLocal();
      lines.add('${dt.month}月${dt.day}日 ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}');
    }
    final loc = map['location']?.toString() ?? '';
    if (loc.isNotEmpty) lines.add(loc);
    final phones = map['phones']?.toString() ?? '';
    if (phones.isNotEmpty) lines.add(phones.length > 48 ? '${phones.substring(0, 48)}…' : phones);
    final desc = map['description']?.toString() ?? '';
    if (desc.isNotEmpty) lines.add(desc.length > 48 ? '${desc.substring(0, 48)}…' : desc);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSub)),
        const SizedBox(height: 6),
        for (final l in lines)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text(l, style: TextStyle(fontSize: 12, color: c.text)),
          ),
      ]),
    );
  }
}

class _Tag extends StatelessWidget {
  final ScheduleColors c;
  final String text;
  const _Tag({required this.c, required this.text});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: c.warning.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(text, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: c.warning)),
      );
}
