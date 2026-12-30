import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/address_book.dart';
import '../../core/models/contact.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_targets.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';

const kBookPalette = [
  '#2563EB',
  '#16806A',
  '#C2790A',
  '#B45373',
  '#0E7490',
  '#6D4AC4',
  '#B45309',
  '#3B729F',
];

Color bookColor(String? hex) {
  if (hex == null) return const Color(0xFF2563EB);
  final s = hex.replaceFirst('#', '');
  final v = int.tryParse(s.length == 6 ? 'FF$s' : s, radix: 16);
  return v == null ? const Color(0xFF2563EB) : Color(v);
}

String bookKindLabel(Map<String, Object?> b, {bool withReadOnly = true}) {
  final kind = b['kind'] as String? ?? 'local';
  if (kind == 'carddav') {
    final readOnly = (b['read_only'] as int? ?? 0) == 1;
    return withReadOnly && readOnly ? 'CardDAV · 只读' : 'CardDAV';
  }
  if (kind == 'system') return '本机系统';
  return '本地';
}

bool isReadOnlyBook(Map<String, Object?> b) =>
    b['kind'] == 'carddav' && (b['read_only'] as int? ?? 0) == 1;

bool isEnabledBook(Map<String, Object?> b) => (b['enabled'] as int? ?? 1) == 1;

/// 通讯录管理：本地通讯录支持新建 / 重命名 / 改色 / 删除；远程通讯录支持创建别名；
/// 全部通讯录支持长按拖动排序（仅影响本机展示顺序）。已禁用的远程通讯录在同步中心管理，不在此显示。
Future<void> showAddressBooksDialog(BuildContext context, WidgetRef ref) {
  return showDialog<void>(
    context: context,
    builder: (_) => const _AddressBooksDialog(),
  );
}

/// 联系人「+N」折叠弹层：展示该联系人所属的全部可见通讯录，并可跳转通讯录管理。
Future<void> showContactBooksPopup(
    BuildContext context, WidgetRef ref, Contact contact, String contactName) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _ContactBooksPopup(contact: contact, contactName: contactName),
  );
}

class _ContactBooksPopup extends ConsumerWidget {
  final Contact contact;
  final String contactName;
  const _ContactBooksPopup({required this.contact, required this.contactName});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final books = ref.watch(visibleAddressBooksProvider);
    final mine = [
      for (final id in contact.bookIds)
        if (books.where((b) => b['id'] == id).firstOrNull != null)
          books.where((b) => b['id'] == id).first,
    ];
    final width = MediaQuery.sizeOf(context).width;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(16),
      child: Container(
        key: const Key('contact-books-popup'),
        width: width < 600 ? width - 32 : 300,
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(14)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('所属通讯录（${mine.length}）',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.text)),
                ),
                InkWell(
                  onTap: () => Navigator.pop(context),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.close, size: 16, color: c.textSub),
                  ),
                ),
              ],
            ),
            if (contactName.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 1, bottom: 6),
                child: Text(contactName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10, color: c.textSub)),
              ),
            if (mine.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text('未归属任何通讯录', style: TextStyle(fontSize: 11, color: c.textSub)),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [
                    for (final b in mine)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: bookColor(b['color_hex'] as String?),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(addressBookDisplayName(b),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: c.text)),
                            ),
                            const SizedBox(width: 6),
                            Text(bookKindLabel(b),
                                style: TextStyle(
                                    fontSize: 9,
                                    color: isReadOnlyBook(b) ? c.warning : c.textSub)),
                            if (isReadOnlyBook(b)) ...[
                              const SizedBox(width: 3),
                              Icon(Icons.lock_outline, size: 11, color: c.warning),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            Divider(height: 14, color: c.divider),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('contact-books-popup-manage'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 30),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  textStyle: const TextStyle(fontSize: 11),
                ),
                onPressed: () {
                  Navigator.pop(context);
                  showAddressBooksDialog(context, ref);
                },
                child: const Text('管理通讯录 →'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddressBooksDialog extends ConsumerWidget {
  const _AddressBooksDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    // v0.3.0：展示全部通讯录（含已停用的远程通讯录），远程通讯录可在此启用/停用同步
    final books = ref.watch(addressBooksProvider).value ?? const <Map<String, Object?>>[];
    final contacts = ref.watch(contactsProvider).value ?? const <Contact>[];
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    // v0.3.1：系统通讯录「神奇通讯录」中新建的联系人默认写入的远程通讯录
    final defaultRemoteId = SyncTargets.defaultRemoteBook(settings, books);
    final width = MediaQuery.sizeOf(context).width;
    final dialogWidth = width < 600 ? width - 24 : 540.0;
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
                        Text('长按整行或左侧把手拖动调整顺序；远程通讯录可启用/停用同步、设置别名，停用后不再拉取/推送且不显示；星标可指定系统通讯录新建联系人的默认写入通讯录',
                            style: TextStyle(fontSize: 11, color: c.textSub, height: 1.35)),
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
            if (books.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text('暂无通讯录', style: TextStyle(fontSize: 12, color: c.textSub)),
              )
            else
              Flexible(
                child: ReorderableListView.builder(
                  key: const Key('address-books-reorder'),
                  shrinkWrap: true,
                  buildDefaultDragHandles: false,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                  itemCount: books.length,
                  proxyDecorator: (child, index, animation) => Material(
                    color: Colors.transparent,
                    elevation: 4,
                    borderRadius: BorderRadius.circular(10),
                    child: child,
                  ),
                  onReorderItem: (oldIndex, newIndex) {
                    final ids = books.map((b) => b['id'] as String).toList();
                    final moved = ids.removeAt(oldIndex);
                    ids.insert(newIndex, moved);
                    ref.read(addressBookActionsProvider).reorder(ids);
                  },
                  itemBuilder: (context, i) {
                    final b = books[i];
                    final id = b['id'] as String;
                    final kind = b['kind'] as String? ?? 'local';
                    final isLocal = kind == 'local';
                    final isSystem = kind == 'system';
                    final isRemote = kind == 'carddav';
                    final isDefaultLocal = id == AddressBook.localDefaultId;
                    final alias = (b['alias'] as String?)?.trim() ?? '';
                    final readOnly = isReadOnlyBook(b);
                    final enabled = isEnabledBook(b);
                    final isDefaultRemote =
                        isRemote && enabled && !readOnly && id == defaultRemoteId;
                    return ReorderableDelayedDragStartListener(
                      key: ValueKey('book-row-$id'),
                      index: i,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.fromLTRB(8, 8, 4, 8),
                        decoration: BoxDecoration(
                          color: enabled ? c.bg : c.surfaceAlt,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.divider),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.drag_indicator, size: 18, color: c.textSub),
                            const SizedBox(width: 4),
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
                                        label: switch (kind) {
                                          'carddav' => 'CardDAV',
                                          'system' => '本机系统',
                                          _ => '本地',
                                        },
                                        c: c,
                                      ),
                                      if (isDefaultLocal) ...[
                                        const SizedBox(width: 4),
                                        _Tag(label: '默认', c: c, color: c.primary),
                                      ],
                                      if (readOnly) ...[
                                        const SizedBox(width: 4),
                                        _Tag(label: '只读', c: c, color: c.warning),
                                      ],
                                      if (isDefaultRemote) ...[
                                        const SizedBox(width: 4),
                                        _Tag(label: '默认写入', c: c, color: c.primary),
                                      ],
                                    ],
                                  ),
                                  if (isRemote && alias.isNotEmpty && alias != b['name']) ...[
                                    const SizedBox(height: 2),
                                    Text('原名：${b['name']}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(fontSize: 9, color: c.textSub)),
                                  ],
                                  const SizedBox(height: 2),
                                  Text(
                                    '${counts[id] ?? 0} 位联系人'
                                    '${!enabled ? ' · 已停用 · 不同步、不显示' : (isRemote ? ' · 上次同步：${formatLastSyncTime(b['last_synced_at'])}' : (isDefaultLocal ? ' · 默认通讯录，不可删除' : (isSystem ? ' · 由本机系统同步维护' : ' · 本地通讯录')))}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 10,
                                        color: !enabled ? c.warning : c.textSub),
                                  ),
                                ],
                              ),
                            ),
                            if (isRemote)
                              Switch(
                                key: Key('book-sync-$id'),
                                value: enabled,
                                onChanged: (v) =>
                                    ref.read(addressBookActionsProvider).setEnabled(id, v),
                              ),
                            if (isRemote && enabled && !readOnly)
                              IconButton(
                                key: Key('book-default-$id'),
                                tooltip: isDefaultRemote ? '系统新建联系人默认写入此通讯录' : '设为默认写入通讯录',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  isDefaultRemote ? Icons.star : Icons.star_border,
                                  size: 18,
                                  color: isDefaultRemote ? c.primary : c.textSub,
                                ),
                                onPressed: isDefaultRemote
                                    ? null
                                    : () => updateAppSetting(ref,
                                        SyncTargets.defaultContactBookSettingKey, id),
                              ),
                            if (isRemote)
                              IconButton(
                                key: Key('book-alias-$id'),
                                tooltip: '设置别名',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(Icons.label_outline, size: 18, color: c.textSub),
                                onPressed: () => _editAlias(context, ref, b),
                              ),
                            if (isLocal) ...[
                              IconButton(
                                key: Key('book-rename-$id'),
                                tooltip: '重命名',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(Icons.edit_outlined, size: 17, color: c.textSub),
                                onPressed: () => _renameLocal(context, ref, b),
                              ),
                              PopupMenuButton<String>(
                                key: Key('book-recolor-$id'),
                                tooltip: '修改颜色',
                                enabled: true,
                                onSelected: (hex) =>
                                    ref.read(addressBookActionsProvider).recolor(id, hex),
                                itemBuilder: (_) => [
                                  for (final hex in kBookPalette)
                                    PopupMenuItem(
                                      value: hex,
                                      child: Row(children: [
                                        Container(
                                          width: 14,
                                          height: 14,
                                          decoration: BoxDecoration(
                                              color: bookColor(hex), shape: BoxShape.circle),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(hex, style: TextStyle(fontSize: 12, color: c.text)),
                                      ]),
                                    ),
                                ],
                                child: Padding(
                                  padding: const EdgeInsets.all(8),
                                  child: Icon(Icons.palette_outlined, size: 17, color: c.textSub),
                                ),
                              ),
                            ],
                            if (isLocal && !isDefaultLocal)
                              IconButton(
                                key: Key('book-delete-$id'),
                                tooltip: '删除通讯录',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(Icons.delete_outline, size: 18, color: c.danger),
                                onPressed: () => _deleteLocal(context, ref, b, counts[id] ?? 0),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  key: const Key('new-local-book'),
                  onPressed: () => _createLocal(context, ref),
                  icon: const Icon(Icons.add, size: 17),
                  label: const Text('新建本地通讯录'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editAlias(BuildContext context, WidgetRef ref, Map<String, Object?> b) async {
    final current = (b['alias'] as String?) ?? '';
    final value = await showDialog<String>(
      context: context,
      builder: (_) => TextPromptDialog(
        title: '设置通讯录别名',
        description: '原名：${b['name'] ?? ''}',
        label: '别名（留空恢复原名称）',
        hintText: '如：我的联系人、团队',
        helperText: '别名仅影响本机显示，不会修改服务端通讯录名称。',
        initialValue: current,
        allowClear: true,
        fieldKey: const Key('book-alias-field'),
        confirmKey: const Key('book-alias-save'),
      ),
    );
    if (value == null) return;
    if (value == current) return;
    await ref.read(addressBookActionsProvider).setAlias(b['id'] as String, value);
  }

  Future<void> _renameLocal(BuildContext context, WidgetRef ref, Map<String, Object?> b) async {
    final current = b['name'] as String? ?? '';
    final value = await showDialog<String>(
      context: context,
      builder: (_) => TextPromptDialog(
        title: '重命名通讯录',
        description: '修改后立即生效；仅影响本机显示名称，不会影响其中的联系人。',
        label: '通讯录名称',
        initialValue: current,
        maxLength: 30,
        requiredMessage: '名称不能为空',
        fieldKey: const Key('book-rename-field'),
        confirmKey: const Key('book-rename-save'),
      ),
    );
    if (value == null || value.isEmpty || value == current) return;
    await ref.read(addressBookActionsProvider).renameLocal(b['id'] as String, value);
  }

  Future<void> _deleteLocal(
      BuildContext context, WidgetRef ref, Map<String, Object?> b, int count) async {
    final c = colorsOf(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除通讯录「${addressBookDisplayName(b)}」？'),
        content: Text(
            '将解除 $count 位联系人与该通讯录的归属关系，不会删除联系人；'
            '仅属于该通讯录的联系人会自动归入「本地通讯录」。此操作不可恢复。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            key: const Key('book-delete-confirm'),
            style: FilledButton.styleFrom(backgroundColor: c.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(addressBookActionsProvider).delete(b['id'] as String);
  }

  Future<void> _createLocal(BuildContext context, WidgetRef ref) async {
    final result = await showDialog<_NewBookResult>(
      context: context,
      builder: (_) => const _CreateBookDialog(),
    );
    if (result == null) return;
    await ref.read(addressBookActionsProvider)
        .createLocal(name: result.name, colorHex: result.colorHex);
  }
}

class _NewBookResult {
  final String name;
  final String colorHex;
  const _NewBookResult(this.name, this.colorHex);
}

class _CreateBookDialog extends StatefulWidget {
  const _CreateBookDialog();

  @override
  State<_CreateBookDialog> createState() => _CreateBookDialogState();
}

class _CreateBookDialogState extends State<_CreateBookDialog> {
  final TextEditingController _nameCtrl = TextEditingController();
  String _color = kBookPalette[1];
  String? _error;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return AlertDialog(
      backgroundColor: c.surface,
      title: const Text('新建本地通讯录'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const Key('new-book-name'),
              controller: _nameCtrl,
              autofocus: true,
              maxLength: 30,
              decoration: InputDecoration(
                labelText: '通讯录名称',
                hintText: '如：客户、大学同学',
                errorText: _error,
              ),
            ),
            const SizedBox(height: 4),
            Text('颜色', style: TextStyle(fontSize: 11, color: c.textSub)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final hex in kBookPalette)
                  InkWell(
                    onTap: () => setState(() => _color = hex),
                    borderRadius: BorderRadius.circular(100),
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: bookColor(hex),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _color == hex ? c.text : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text('本地通讯录仅保存在本机；可在联系人编辑中勾选它，或之后把联系人「同步到通讯录」。',
                style: TextStyle(fontSize: 10, color: c.textSub, height: 1.4)),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          key: const Key('new-book-save'),
          onPressed: () {
            final v = _nameCtrl.text.trim();
            if (v.isEmpty) {
              setState(() => _error = '请输入通讯录名称');
              return;
            }
            Navigator.pop(context, _NewBookResult(v, _color));
          },
          child: const Text('创建'),
        ),
      ],
    );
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
    final books = ref.watch(visibleAddressBooksProvider);
    if (books.isEmpty) return;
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
    final books = ref.watch(visibleAddressBooksProvider);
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
                        final readOnly = isReadOnlyBook(b);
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
