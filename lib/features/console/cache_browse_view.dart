import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/models/schedule_item.dart';
import '../../core/providers/data_providers.dart';
import '../../core/sync/cache_reconcile.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';

/// v0.2.0 缓存只读检索：本地 SQLite 仅作系统账号 / 远程服务器的真实内容缓存与对账索引。
/// v0.3.4：只展示有真实来源支撑的缓存；未授权系统通讯录且无远程账户时缓存为空，
/// 并提供清理历史脏数据入口。
class CacheBrowseView extends ConsumerStatefulWidget {
  const CacheBrowseView({super.key});

  @override
  ConsumerState<CacheBrowseView> createState() => _CacheBrowseViewState();
}

class _CacheBrowseViewState extends ConsumerState<CacheBrowseView> {
  final _controller = TextEditingController();
  String _query = '';
  bool _cleaning = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _cleanOrphans() async {
    if (_cleaning) return;
    setState(() => _cleaning = true);
    try {
      final result = await ref.read(cacheReconcileProvider).reconcile();
      if (mounted && result.hasChanges) {
        ref.invalidate(cacheBrowseSnapshotProvider);
        ref.read(syncRevisionProvider.notifier).state++;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已清理无效缓存：$result')),
        );
      }
    } finally {
      if (mounted) setState(() => _cleaning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final snapAsync = ref.watch(cacheBrowseSnapshotProvider);
    final snap = snapAsync.value ?? const CacheBrowseSnapshot();
    final q = _query.toLowerCase();
    final items = snap.items
        .where((i) => !i.deleted &&
            (q.isEmpty ||
                i.title.toLowerCase().contains(q) ||
                i.description.toLowerCase().contains(q)))
        .toList();
    final contacts = snap.contacts
        .where((x) => !x.deleted && (q.isEmpty || x.displayName.toLowerCase().contains(q)))
        .toList();

    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: _controller,
          onChanged: (v) => setState(() => _query = v),
          decoration: InputDecoration(
            hintText: '检索缓存（只读）：日程 / 任务 / 联系人',
            prefixIcon: const Icon(Icons.search, size: 18),
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          Expanded(
            child: Text(
              '来源：${snap.sources.describe()}　·　日程与任务 ${items.length} · 联系人 ${contacts.length}（只读镜像）',
              style: TextStyle(fontSize: 11, color: c.textSub),
            ),
          ),
          if (snap.hasOrphans)
            TextButton.icon(
              key: const Key('cache-clean-orphans'),
              onPressed: _cleaning ? null : _cleanOrphans,
              icon: const Icon(Icons.cleaning_services_outlined, size: 15),
              label: Text('清理 ${snap.orphanContacts + snap.orphanItems} 条脏数据'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                textStyle: const TextStyle(fontSize: 11),
              ),
            ),
        ]),
      ),
      if (!snap.sources.hasAny)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Text(
            '未授权访问系统通讯录/日历且未添加任何远程服务器，缓存应为空；编辑请到系统应用或远程服务。',
            style: TextStyle(fontSize: 11, color: c.textSub),
          ),
        ),
      const SizedBox(height: 8),
      Expanded(
        child: items.isEmpty && contacts.isEmpty
            ? Center(
                child: Text(
                  snap.sources.hasAny ? '暂无符合条件的缓存内容' : '暂无缓存',
                  style: TextStyle(fontSize: 13, color: c.textSub),
                ),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                children: [
                  for (final i in items)
                    ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      tileColor: c.surface,
                      leading: Icon(i.kind == ItemKind.task ? Icons.checklist_outlined : Icons.event_outlined,
                          size: 18, color: c.primary),
                      title: Text(i.title, style: TextStyle(fontSize: 13, color: c.text)),
                      subtitle: Text(
                        i.kind == ItemKind.task
                            ? '任务${i.dueAt == null ? '' : ' · 截止 ${formatLastSyncTime(i.dueAt!.millisecondsSinceEpoch)}'}'
                            : '日程${i.startAt == null ? '' : ' · ${formatLastSyncTime(i.startAt!.millisecondsSinceEpoch)}'}',
                        style: TextStyle(fontSize: 11, color: c.textSub),
                      ),
                    ),
                  for (final x in contacts)
                    ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      tileColor: c.surface,
                      leading: Icon(Icons.contact_page_outlined, size: 18, color: c.success),
                      title: Text(x.displayName, style: TextStyle(fontSize: 13, color: c.text)),
                      subtitle: Text(x.phones.isEmpty ? '联系人' : x.phones.map((e) => e.value).join(' / '),
                          style: TextStyle(fontSize: 11, color: c.textSub)),
                    ),
                ],
              ),
      ),
    ]);
  }
}
