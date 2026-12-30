import 'package:material_ui/material_ui.dart';

import '../database/app_database.dart';

/// v0.3.0：编辑拦截。
/// 某条日程/任务/联系人存在待裁决差异时，禁止在内容页直接编辑，
/// 引导用户先到「差异审阅」逐条裁决，避免编辑后覆盖或丢失另一侧改动。
/// 返回 true 表示允许继续编辑；false 表示已拦截（取消或已跳转差异审阅）。
Future<bool> guardConflictEdit(BuildContext context, String uid,
    {VoidCallback? onGoReview,
    Future<List<Map<String, Object?>>> Function()? pendingLoader}) async {
  final pending = await (pendingLoader ?? AppDatabase.instance.getPendingConflicts)();
  final hit = pending.where((r) => r['uid'] == uid).toList();
  if (hit.isEmpty) return true;
  if (!context.mounted) return false;
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('该条目有待裁决差异'),
      content: Text('该条目在系统与远端被同时修改，正在等待裁决。\n'
          '请先到「差异审阅」选择保留系统 / 保留远端 / 保留两份，裁决后再编辑。'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('前往差异审阅')),
      ],
    ),
  );
  if (go == true) onGoReview?.call();
  return false;
}
