import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/contact.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';

Color bookColor(String? hex) {
  if (hex == null) return const Color(0xFF2563EB);
  final s = hex.replaceFirst('#', '');
  final v = int.tryParse(s.length == 6 ? 'FF$s' : s, radix: 16);
  return v == null ? const Color(0xFF2563EB) : Color(v);
}

/// 通讯录管理：展示本地 / 系统 / CardDAV 地址簿，支持为远程通讯录创建别名与查看联系人数量。
Future<void> showAddressBooksDialog(BuildContext context, WidgetRef ref) {
  return showDialog<void>(
    context: context,
    builder: (_) => const _AddressBooksDialog(),
  );
}

class _AddressBooksDialog extends ConsumerWidget {
  const _AddressBooksDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final books = ref.watch(addressBooksProvider).value ?? const <Map<String, Object?>>[];
    final contacts = ref.watch(contactsProvider).value ?? const <Contact>[];
    final width = MediaQuery.sizeOf(context).width;
    final dialogWidth = width < 600 ? width - 24 : 520.0;
    final counts = <String, int>{};
    for (final ct in contacts) {
      for (final id in ct.bookIds) {
        counts[id] = (counts[id] ?? 0) + 1;
      }
    }
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(16),
      child: Container(
        width: dialogWidth,
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('通讯录管理',
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.text)),
                        const SizedBox(height: 3),
                        Text('同一联系人可归属多个通讯录；远程通讯录支持创建别名（仅影响本机显示）',
                            style: TextStyle(fontSize: 11, color: c.textSub)),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, color: c.textSub),
                  ),
                ],
              ),
            ),
            Flexible(
              child: books.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text('暂无通讯录', style: TextStyle(fontSize: 12, color: c.textSub)),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      itemCount: books.length,
                      itemBuilder: (context, i) {
                        final b = books[i];
                        final id = b['id'] as String;
                        final alias = (b['alias'] as String?)?.trim() ?? '';
                        final readOnly = b['kind'] == 'carddav' && (b['read_only'] as int? ?? 0) == 1;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
                          decoration: BoxDecoration(
                            color: c.bg,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.divider),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 12,
                                height: 12,
                                decoration: BoxDecoration(
                                  color: bookColor(b['color_hex'] as String?),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            addressBookDisplayName(b),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                                fontSize: 13, fontWeight: FontWeight.w600, color: c.text),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        _Tag(
                                          label: switch (b['kind']) {
                                            'carddav' => 'CardDAV',
                                            'system' => '本机系统',
                                            _ => '本地',
                                          },
                                          c: c,
                                        ),
                                        if (alias.isNotEmpty && alias != b['name']) ...[
                                          const SizedBox(width: 4),
                                          Flexible(
                                            child: Text('原名：${b['name']}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(fontSize: 9, color: c.textSub)),
                                          ),
                                        ],
                                        if (readOnly) ...[
                                          const SizedBox(width: 4),
                                          _Tag(label: '只读', c: c, color: c.warning),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${counts[id] ?? 0} 位联系人'
                                      '${b['kind'] == 'carddav' ? ' · 上次同步：${formatLastSyncTime(b['last_synced_at'])}' : ''}',
                                      style: TextStyle(fontSize: 10, color: c.textSub),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: '设置别名',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(Icons.label_outline, size: 18, color: c.textSub),
                                onPressed: () => _editAlias(context, ref, b),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editAlias(BuildContext context, WidgetRef ref, Map<String, Object?> b) async {
    final current = (b['alias'] as String?) ?? '';
    final controller = TextEditingController(text: current);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('设置通讯录别名'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('原名：${b['name'] ?? ''}',
                style: TextStyle(fontSize: 11, color: colorsOf(ctx).textSub)),
            const SizedBox(height: 8),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '别名（留空恢复原名称）',
                hintText: '如：我的联系人、团队',
              ),
            ),
            const SizedBox(height: 6),
            Text('别名仅影响本机显示，不会修改服务端通讯录名称。',
                style: TextStyle(fontSize: 10, color: colorsOf(ctx).textSub)),
          ],
        ),
        actions: [
          if (current.isNotEmpty)
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('清除别名')),
          TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    );
    final value = controller.text.trim();
    controller.dispose();
    // false 表示清除；null 表示取消（showDialog 默认返回 null）
    if (ok == null) return;
    final next = ok ? value : '';
    if (next == current) return;
    await ref.read(addressBookActionsProvider).setAlias(b['id'] as String, next);
  }
}

class _Tag extends StatelessWidget {
  final String label;
  final ScheduleColors c;
  final Color? color;
  const _Tag({required this.label, required this.c, this.color});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: (color ?? c.textSub).withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(label, style: TextStyle(fontSize: 9, color: color ?? c.textSub)),
      );
}

/// 将单个/批量联系人同步到指定通讯录：
/// - 单个联系人：勾选/取消即调整所属通讯录，新增远程归属会推送，取消远程归属会从远端删除；
/// - 批量联系人：把所选联系人都加入勾选的通讯录（保留各自原有归属）并立即同步。
Future<bool> showSyncToAddressBooksDialog(
    BuildContext context, WidgetRef ref, List<Contact> contacts,
    {bool batch = false}) async {
  if (contacts.isEmpty) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (_) => _SyncToBooksDialog(contacts: contacts, batch: batch),
  );
  return ok == true;
}

class _SyncToBooksDialog extends ConsumerStatefulWidget {
  final List<Contact> contacts;
  final bool batch;
  const _SyncToBooksDialog({required this.contacts, this.batch = false});

  @override
  ConsumerState<_SyncToBooksDialog> createState() => _SyncToBooksDialogState();
}

class _SyncToBooksDialogState extends ConsumerState<_SyncToBooksDialog> {
  final Set<String> _selected = <String>{};
  bool _initialized = false;
  bool _saving = false;

  bool get _single => !widget.batch && widget.contacts.length == 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    final books = ref.watch(addressBooksProvider).value;
    if (books == null) return;
    _initialized = true;
    if (_single) {
      _selected.addAll(widget.contacts.first.bookIds);
    } else {
      // 批量：默认勾选全部所选联系人都已归属的通讯录；其余由用户按需勾选添加
      for (final b in books) {
        final id = b['id'] as String;
        if (widget.contacts.every((c) => c.bookIds.contains(id))) _selected.add(id);
      }
    }
  }

  Future<void> _confirm() async {
    setState(() => _saving = true);
    final actions = ref.read(contactActionsProvider);
    try {
      if (_single) {
        await actions.setBooks(widget.contacts.first, _selected);
      } else {
        await actions.addToBooks(widget.contacts, _selected);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('操作失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final books = ref.watch(addressBooksProvider).value ?? const <Map<String, Object?>>[];
    final width = MediaQuery.sizeOf(context).width;
    final dialogWidth = width < 600 ? width - 24 : 440.0;
    final count = widget.contacts.length;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(16),
      child: Container(
        width: dialogWidth,
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.82),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 12, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_single ? '同步到通讯录 · ${widget.contacts.first.displayName}' : '批量同步到通讯录（$count 位）',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
                        const SizedBox(height: 3),
                        Text(
                          _single
                              ? '调整该联系人所属的通讯录；加入 CardDAV 通讯录会同步上传，移除会从远端删除。'
                              : '将所选 $count 位联系人加入勾选的通讯录并同步；原有归属保持不变。',
                          style: TextStyle(fontSize: 11, color: c.textSub, height: 1.4),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, color: c.textSub),
                  ),
                ],
              ),
            ),
            if (books.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text('暂无可选通讯录', style: TextStyle(fontSize: 12, color: c.textSub)),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  children: [
                    for (final b in books)
                      Builder(builder: (context) {
                        final id = b['id'] as String;
                        final readOnly = b['kind'] == 'carddav' && (b['read_only'] as int? ?? 0) == 1;
                        final containCount = widget.contacts.where((ct) => ct.bookIds.contains(id)).length;
                        return Material(
                          color: Colors.transparent,
                          child: CheckboxListTile(
                          key: Key('sync-book-$id'),
                          value: _selected.contains(id),
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                          controlAffinity: ListTileControlAffinity.leading,
                          secondary: Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                                color: bookColor(b['color_hex'] as String?), shape: BoxShape.circle),
                          ),
                          title: Row(
                            children: [
                              Flexible(
                                child: Text(addressBookDisplayName(b),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: readOnly ? c.textSub : c.text)),
                              ),
                              const SizedBox(width: 6),
                              _Tag(
                                label: switch (b['kind']) {
                                  'carddav' => readOnly ? 'CardDAV · 只读' : 'CardDAV',
                                  'system' => '本机系统',
                                  _ => '本地',
                                },
                                c: c,
                                color: readOnly ? c.warning : null,
                              ),
                            ],
                          ),
                          subtitle: Text(
                            readOnly
                                ? '只读通讯录，无法写入或移除'
                                : (!_single && containCount > 0
                                    ? '已包含 $containCount/$count 位所选联系人'
                                    : (b['kind'] == 'carddav' ? '同步后推送到远程地址簿' : '仅保存在本机')),
                            style: TextStyle(fontSize: 10, color: c.textSub),
                          ),
                          onChanged: readOnly || _saving
                              ? null
                              : (v) => setState(() {
                                    if (v == true) {
                                      _selected.add(id);
                                    } else {
                                      _selected.remove(id);
                                    }
                                  }),
                          ),
                        );
                      }),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _saving ? null : () => Navigator.pop(context, false),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const Key('sync-books-confirm'),
                    onPressed: _saving ? null : _confirm,
                    child: Text(_saving ? '同步中…' : (_single ? '保存' : '同步到所选通讯录')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
