import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/models/schedule_item.dart';
import '../../core/providers/data_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';

/// v0.2.0 缓存只读检索：本地 SQLite 仅作同步缓存与对账索引，
/// 在此查看系统/远端镜像内容，编辑请到系统通讯录、日历或远程服务中进行。
class CacheBrowseView extends ConsumerStatefulWidget {
  const CacheBrowseView({super.key});

  @override
  ConsumerState<CacheBrowseView> createState() => _CacheBrowseViewState();
}

class _CacheBrowseViewState extends ConsumerState<CacheBrowseView> {
  final _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final itemsAsync = ref.watch(itemsProvider);
    final contactsAsync = ref.watch(contactsProvider);
    final q = _query.toLowerCase();
    final items = (itemsAsync.value ?? const [])
        .where((i) => !i.deleted &&
            (q.isEmpty ||
                i.title.toLowerCase().contains(q) ||
                i.description.toLowerCase().contains(q)))
        .toList();
    final contacts = (contactsAsync.value ?? const [])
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
          Text('日程与任务 ${items.length} · 联系人 ${contacts.length}（只读镜像）',
              style: TextStyle(fontSize: 11, color: c.textSub)),
          const Spacer(),
          Text('编辑请到系统应用或远程服务', style: TextStyle(fontSize: 11, color: c.textSub)),
        ]),
      ),
      const SizedBox(height: 8),
      Expanded(
        child: ListView(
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
