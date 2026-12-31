import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/models/contact.dart';
import '../../core/models/contact_type_mapping.dart';
import '../../core/platform/system_account.dart';
import '../../core/navigation/navigation_provider.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/edit_guard.dart';
import '../../core/sync/sync_status.dart';
import '../../core/sync/system_contact_cache.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/adaptive_scaffold.dart';
import '../../shared/widgets/common.dart';
import 'address_books_dialog.dart';
import 'contact_editor.dart';
import 'copy_to_remote_dialog.dart';

const _avatarPalette = ['#2563EB', '#16806A', '#C2790A', '#B45373', '#0E7490', '#6D4AC4', '#B45359', '#3B729F'];

Uri contactPhoneUri(String raw) =>
    Uri(scheme: 'tel', path: raw.replaceAll(RegExp(r'\s+'), ''));

Uri contactEmailUri(String raw) => Uri(scheme: 'mailto', path: raw.trim());

Uri? contactWebUri(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return null;
  if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(s)) s = 'https://$s';
  final u = Uri.tryParse(s);
  if (u == null || (u.scheme != 'http' && u.scheme != 'https')) return null;
  return u;
}

Future<void> openContactLink(BuildContext context, Uri uri) async {
  var ok = false;
  try {
    ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {}
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('未找到可处理该链接的应用')));
  }
}

Future<void> copyContactText(BuildContext context, String value) async {
  final text = value.trim();
  if (text.isEmpty) return;
  await Clipboard.setData(ClipboardData(text: text));
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text('已复制：${text.length > 30 ? '${text.substring(0, 30)}…' : text}'),
  ));
}

Color _avatarColor(String uid) {
  var sum = 0;
  for (final r in uid.runes) {
    sum = (sum * 31 + r) & 0x7fffffff;
  }
  return _hexColor(_avatarPalette[sum % _avatarPalette.length]);
}

Color _hexColor(String hex) {
  final s = hex.replaceFirst('#', '');
  final v = int.tryParse('FF$s', radix: 16);
  return v == null ? const Color(0xFF2563EB) : Color(v);
}

Future<void> _openSyncBooks(BuildContext context, WidgetRef ref, List<Contact> contacts) async {
  if (contacts.any((c) => c.isSystemCached)) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('系统通讯录缓存联系人不能加入同步；请使用「复制到远程通讯录」生成独立副本'),
    ));
    return;
  }
  final ok = await showSyncToAddressBooksDialog(context, ref, contacts);
  if (ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(contacts.length == 1
          ? '已更新「${contacts.first.displayName}」所属通讯录并同步'
          : '已将 ${contacts.length} 位联系人同步到所选通讯录'),
    ));
  }
}

class ContactsView extends ConsumerStatefulWidget {
  const ContactsView({super.key});

  @override
  ConsumerState<ContactsView> createState() => _ContactsViewState();
}

class _ContactsViewState extends ConsumerState<ContactsView> {
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  String _query = '';
  String? _selectedUid;
  String? _bookFilter;
  bool _selectionMode = false;
  final Set<String> _selectedUids = {};
  bool _syncingSystem = false;
  bool _importingOther = false;

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  /// v0.3.2：一次性导入系统通讯录中其他账号（小米账号、Google、本地等）的联系人。
  Future<void> _importOtherAccountContacts() async {
    if (_importingOther) return;
    setState(() => _importingOther = true);
    String message;
    try {
      final n = await ref.read(syncControllerProvider.notifier).importOtherAccountContacts();
      message = n > 0
          ? '已刷新系统通讯录缓存，新增 $n 位联系人（按系统分账号归类，不同步远程）'
          : '没有发现可导入的其他账号联系人（已排除「神奇通讯录」；请确认已授予通讯录权限）';
    } catch (e) {
      message = '导入失败：$e';
    }
    if (!mounted) return;
    setState(() => _importingOther = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _syncSystemContacts() async {
    setState(() => _syncingSystem = true);
    final ctrl = ref.read(syncControllerProvider.notifier);
    String message;
    if (SystemAccountBridge.instance.isSupported) {
      // v0.3.0：Android 统一走系统账号（AccountManager + SyncAdapter）对账系统通讯录
      final result = await ctrl.syncSystemAccount();
      message = result.toString();
    } else {
      await ctrl.syncAll();
      message = '已触发全部同步源同步';
    }
    if (!mounted) return;
    setState(() => _syncingSystem = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  void _exitSelection() {
    setState(() {
      _selectionMode = false;
      _selectedUids.clear();
    });
  }

  Future<void> _copySelectedToRemote() async {
    final chosen = ref
        .read(visibleContactsProvider)
        .where((ct) => _selectedUids.contains(ct.uid))
        .toList();
    if (chosen.isEmpty) return;
    await showCopyContactsToRemoteDialog(context, ref, chosen);
    if (mounted) _exitSelection();
  }

  Future<void> _batchDelete() async {
    final chosen = ref
        .read(visibleContactsProvider)
        .where((ct) => _selectedUids.contains(ct.uid))
        .toList();
    if (chosen.isEmpty) return;
    final books = ref.read(addressBooksProvider).value ?? const <Map<String, Object?>>[];
    final remoteIds = books
        .where((b) => b['kind'] == 'carddav')
        .map((b) => b['id'] as String)
        .toSet();
    final remoteCount = chosen.where((c) => c.bookIds.any(remoteIds.contains)).length;
    final cacheCount = chosen.where((c) => c.isSystemCached).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final dc = colorsOf(ctx);
        return AlertDialog(
          title: Text('删除所选 ${chosen.length} 位联系人？'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '将删除本地记录${remoteCount > 0 ? '，并在下次同步时从所属 $remoteCount 个 CardDAV 通讯录移除对应 vCard' : ''}。',
                  style: TextStyle(fontSize: 12, color: dc.text, height: 1.5),
                ),
                const SizedBox(height: 8),
                Text(
                  cacheCount > 0
                      ? '其中 $cacheCount 位属于系统通讯录缓存，将同时从手机系统通讯录对应账号中删除；'
                          '远程通讯录中的独立副本不受影响。'
                      : '同时移除由这些联系人生成的生日与纪念日日程；不会删除手机系统通讯录中的联系人。',
                  style: TextStyle(fontSize: 12, color: dc.textSub, height: 1.5),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: dc.danger.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text('此操作不可恢复，请确认后继续。',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: dc.danger)),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(
              key: const Key('batch-delete-confirm'),
              style: FilledButton.styleFrom(backgroundColor: dc.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('删除 ${chosen.length} 位'),
            ),
          ],
        );
      },
    );
    if (ok != true) return;
    final removed = await ref.read(contactActionsProvider).deleteMany(chosen);
    if (!mounted) return;
    _exitSelection();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已删除 $removed 位联系人')));
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final async = ref.watch(contactsProvider);
    final width = MediaQuery.sizeOf(context).width;
    final twoPane = width >= 860;
    final accounts = ref.watch(syncAccountsProvider).value ?? [];
    // 已禁用（不显示）的远程通讯录不在联系人页出现；仅属于禁用通讯录的联系人同样不显示
    final books = ref.watch(visibleAddressBooksProvider);
    final cardAccounts = accounts.where((a) => a['protocol'] == 'carddav').toList();
    // v0.1.0：统一消费同步状态，避免各页面各自拼装最近同步时间
    final syncStatus = ref.watch(syncStatusProvider);

    return async.when(
      loading: () => const LoadingSkeleton(),
      error: (e, _) => EmptyState(title: '读取联系人失败', subtitle: '$e'),
      data: (_) {
        final contacts = ref.watch(visibleContactsProvider);
        final q = _query.trim().toLowerCase();
        final validBookIds = books.map((b) => b['id'] as String).toSet();
        // v0.0.9：预计算通讯录 id → 名称，避免搜索过滤时在联系人循环内重复线性查找
        final bookNames = <String, String>{
          for (final b in books) b['id'] as String: addressBookDisplayName(b).toLowerCase(),
        };
        final effectiveFilter =
            _bookFilter != null && validBookIds.contains(_bookFilter) ? _bookFilter : null;
        // 清理已不存在的选中项
        final validUids = contacts.map((e) => e.uid).toSet();
        _selectedUids.removeWhere((uid) => !validUids.contains(uid));
        final filtered = contacts.where((ct) {
          if (effectiveFilter != null && !ct.bookIds.contains(effectiveFilter)) return false;
          if (q.isEmpty) return true;
          return ct.displayName.toLowerCase().contains(q) ||
              ct.company.toLowerCase().contains(q) ||
              ct.department.toLowerCase().contains(q) ||
              ct.title.toLowerCase().contains(q) ||
                  ct.note.toLowerCase().contains(q) ||
              ct.phones.any((p) => p.value.contains(q)) ||
              ct.emails.any((e) => e.value.toLowerCase().contains(q)) ||
              ct.extraFields.any((f) =>
                  f.key.toLowerCase().contains(q) ||
                  f.displayValue.toLowerCase().contains(q) ||
                  (f.label ?? '').toLowerCase().contains(q)) ||
              ct.bookIds.any((id) => (bookNames[id] ?? '').contains(q));
        }).toList();
        final selected = filtered.where((ct) => ct.uid == _selectedUid).firstOrNull ??
            (filtered.isNotEmpty ? filtered.first : null);

        final listPanel = _ContactListPanel(
          contacts: filtered,
          total: contacts.length,
          books: books,
          bookFilter: effectiveFilter,
          selectedUid: selected?.uid,
          searchController: _search,
          searchFocus: _searchFocus,
          query: _query,
          c: c,
          syncStatus: syncStatus,
          hasCardDav: cardAccounts.isNotEmpty,
          selectionMode: _selectionMode,
          selectedUids: _selectedUids,
          onToggleSelect: (ct) {
            setState(() {
              if (!_selectedUids.remove(ct.uid)) _selectedUids.add(ct.uid);
            });
          },
          onEnterSelection: () => setState(() {
            _selectionMode = true;
            _selectedUids.clear();
          }),
          onExitSelection: _exitSelection,
          onSelectAll: () => setState(() {
            if (_selectedUids.length == filtered.length && filtered.isNotEmpty) {
              _selectedUids.clear();
            } else {
              _selectedUids
                ..clear()
                ..addAll(filtered.map((e) => e.uid));
            }
          }),
          onBatchCopyRemote: _copySelectedToRemote,
          onBatchSync: () {
            final chosen = contacts.where((ct) => _selectedUids.contains(ct.uid)).toList();
            if (chosen.isEmpty) return;
            showSyncToAddressBooksDialog(context, ref, chosen, batch: true).then((ok) {
              if (ok == true && mounted) _exitSelection();
            });
          },
          onBatchDelete: _batchDelete,
          onManageBooks: () => showAddressBooksDialog(context, ref),
          onQueryChanged: (v) => setState(() => _query = v),
          onBookFilterChanged: (id) => setState(() => _bookFilter = id),
          onSelect: (ct) {
            if (_selectionMode) {
              setState(() {
                if (!_selectedUids.remove(ct.uid)) _selectedUids.add(ct.uid);
              });
              return;
            }
            if (twoPane) {
              setState(() => _selectedUid = ct.uid);
            } else {
              Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => _ContactDetailPage(uid: ct.uid),
              ));
            }
          },
          onAdd: () => showContactEditorDialog(context),
          showSystemSync: SystemAccountBridge.instance.isSupported,
          syncingSystem: _syncingSystem,
          onSyncSystem: _syncSystemContacts,
          onImportOther: _importingOther ? null : _importOtherAccountContacts,
        );

        if (!twoPane) return listPanel;

        return Row(
          children: [
            SizedBox(width: 360, child: listPanel),
            Expanded(
              child: selected == null
                  ? EmptyState(
                      title: contacts.isEmpty ? '还没有联系人' : '没有匹配的联系人',
                      subtitle: contacts.isEmpty
                          ? '点击新建，或在同步中心添加群晖 CardDAV 同步通讯录'
                          : '试试更换搜索关键词或通讯录筛选',
                      onAction: () => showContactEditorDialog(context),
                      actionLabel: '新建联系人',
                    )
                  : ContactDetailPanel(contact: selected),
            ),
          ],
        );
      },
    );
  }
}

class _ContactListPanel extends StatelessWidget {
  final List<Contact> contacts;
  final int total;
  final List<Map<String, Object?>> books;
  final String? bookFilter;
  final String? selectedUid;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final String query;
  final ScheduleColors c;
  final SyncStatus syncStatus;
  final bool hasCardDav;
  final bool selectionMode;
  final Set<String> selectedUids;
  final ValueChanged<Contact> onToggleSelect;
  final VoidCallback onEnterSelection;
  final VoidCallback onExitSelection;
  final VoidCallback onSelectAll;
  final VoidCallback onBatchSync;
  final VoidCallback? onBatchCopyRemote;
  final VoidCallback onBatchDelete;
  final VoidCallback onManageBooks;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<String?> onBookFilterChanged;
  final ValueChanged<Contact> onSelect;
  final VoidCallback onAdd;
  final bool showSystemSync;
  final bool syncingSystem;
  final VoidCallback onSyncSystem;

  /// v0.3.2：导入系统通讯录其他账号联系人（仅 Android 系统账号通道可用时提供）。
  final VoidCallback? onImportOther;

  const _ContactListPanel({
    required this.contacts,
    required this.total,
    required this.books,
    required this.bookFilter,
    required this.selectedUid,
    required this.searchController,
    required this.searchFocus,
    required this.query,
    required this.c,
    required this.syncStatus,
    required this.hasCardDav,
    required this.selectionMode,
    required this.selectedUids,
    required this.onToggleSelect,
    required this.onEnterSelection,
    required this.onExitSelection,
    required this.onSelectAll,
    required this.onBatchSync,
    this.onBatchCopyRemote,
    required this.onBatchDelete,
    required this.onManageBooks,
    required this.onQueryChanged,
    required this.onBookFilterChanged,
    required this.onSelect,
    required this.onAdd,
    this.showSystemSync = false,
    this.syncingSystem = false,
    required this.onSyncSystem,
    this.onImportOther,
  });

  @override
  Widget build(BuildContext context) {
    final bookMap = <String, Map<String, Object?>>{
      for (final b in books) b['id'] as String: b,
    };
    return Container(
      color: c.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('联系人', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
                    const SizedBox(width: 6),
                    Text('$total 位', style: TextStyle(fontSize: 11, color: c.textSub)),
                    const Spacer(),
                    if (showSystemSync && onImportOther != null)
                      IconButton(
                        key: const Key('contacts-import-other-accounts'),
                        tooltip: '导入其他账号联系人（小米账号 / 本地等）',
                        visualDensity: VisualDensity.compact,
                        onPressed: onImportOther,
                        icon: Icon(Icons.group_add_outlined, size: 18, color: c.textSub),
                      ),
                    if (showSystemSync)
                      IconButton(
                        tooltip: '同步系统通讯录',
                        visualDensity: VisualDensity.compact,
                        onPressed: syncingSystem ? null : onSyncSystem,
                        icon: syncingSystem
                            ? const SizedBox(
                                width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                            : Icon(Icons.sync_alt, size: 18, color: c.primary),
                      ),
                    IconButton(
                      key: const Key('contacts-manage-books'),
                      tooltip: '通讯录管理',
                      visualDensity: VisualDensity.compact,
                      onPressed: onManageBooks,
                      icon: Icon(Icons.library_books_outlined, size: 18, color: c.textSub),
                    ),
                    if (!selectionMode)
                      IconButton(
                        key: const Key('contacts-batch-mode'),
                        tooltip: '批量选择',
                        visualDensity: VisualDensity.compact,
                        onPressed: contacts.isEmpty ? null : onEnterSelection,
                        icon: Icon(Icons.checklist_rtl, size: 18, color: c.textSub),
                      ),
                    FilledButton.tonalIcon(
                      onPressed: onAdd,
                      icon: const Icon(Icons.person_add_alt_1_outlined, size: 16),
                      label: const Text('新建'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        textStyle: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 36,
                  child: TextField(
                    controller: searchController,
                    focusNode: searchFocus,
                    onChanged: onQueryChanged,
                    style: TextStyle(fontSize: 12, color: c.text),
                    decoration: InputDecoration(
                      hintText: '搜索姓名、公司、部门、电话、邮箱或动态字段',
                      prefixIcon: Icon(Icons.search, size: 17, color: c.textSub),
                      suffixIcon: query.isEmpty
                          ? null
                          : InkWell(
                              onTap: () {
                                searchController.clear();
                                onQueryChanged('');
                              },
                              child: Icon(Icons.close, size: 16, color: c.textSub),
                            ),
                      isDense: true,
                    ),
                  ),
                ),
                if (books.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _HorizontalChipStrip(
                    key: const Key('contacts-book-filter-strip'),
                    chips: [
                      _BookFilterChip(
                        label: '全部',
                        color: c.textSub,
                        selected: bookFilter == null,
                        c: c,
                        onTap: () => onBookFilterChanged(null),
                      ),
                      for (final b in books)
                        _BookFilterChip(
                          label: addressBookDisplayName(b),
                          color: bookColor(b['color_hex'] as String?),
                          selected: bookFilter == b['id'],
                          c: c,
                          onTap: () => onBookFilterChanged(
                              bookFilter == b['id'] ? null : b['id'] as String),
                        ),
                    ],
                  ),
                ],
                if (selectionMode) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: c.surfaceAlt,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        TextButton(
                          onPressed: onSelectAll,
                          style: TextButton.styleFrom(
                              minimumSize: const Size(0, 28),
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              textStyle: const TextStyle(fontSize: 11)),
                          child: Text(
                            selectedUids.length == contacts.length && contacts.isNotEmpty ? '取消全选' : '全选',
                            style: TextStyle(color: c.primary),
                          ),
                        ),
                        Text('已选 ${selectedUids.length} 人',
                            style: TextStyle(fontSize: 11, color: c.textSub)),
                        const Spacer(),
                        if (onBatchCopyRemote != null)
                          TextButton.icon(
                            key: const Key('contacts-batch-copy-remote'),
                            onPressed: selectedUids.isEmpty ? null : onBatchCopyRemote,
                            style: TextButton.styleFrom(
                              minimumSize: const Size(0, 28),
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              textStyle: const TextStyle(fontSize: 11),
                            ),
                            icon: Icon(Icons.content_copy, size: 14, color: c.primary),
                            label: const Text('复制到远程'),
                          ),
                        FilledButton.tonal(
                          key: const Key('contacts-batch-sync'),
                          onPressed: selectedUids.isEmpty ? null : onBatchSync,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 28),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            textStyle: const TextStyle(fontSize: 11),
                          ),
                          child: const Text('同步到通讯录'),
                        ),
                        TextButton.icon(
                          key: const Key('contacts-batch-delete'),
                          onPressed: selectedUids.isEmpty ? null : onBatchDelete,
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 28),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            foregroundColor: c.danger,
                            textStyle: const TextStyle(fontSize: 11),
                          ),
                          icon: Icon(Icons.delete_outline, size: 14, color: c.danger),
                          label: const Text('删除'),
                        ),
                        TextButton(
                          onPressed: onExitSelection,
                          style: TextButton.styleFrom(
                              minimumSize: const Size(0, 28),
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              textStyle: const TextStyle(fontSize: 11)),
                          child: Text('完成', style: TextStyle(color: c.textSub)),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(Icons.cloud_outlined, size: 13, color: hasCardDav ? c.success : c.textSub),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        hasCardDav
                            ? 'CardDAV · ${formatSyncStatus(syncStatus)}'
                            : '未配置 CardDAV · 本地 SQLite 存储',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10, color: hasCardDav ? c.success : c.textSub),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Divider(height: 1, color: c.divider),
          Expanded(
            child: contacts.isEmpty
                ? EmptyState(
                    title: total == 0 ? '还没有联系人' : '没有匹配的联系人',
                    subtitle: total == 0 ? '新建联系人或同步群晖 CardDAV 通讯录' : '换一个关键词或通讯录筛选试试',
                    onAction: total == 0 ? onAdd : null,
                    actionLabel: '新建联系人',
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
                    itemCount: contacts.length,
                    itemBuilder: (_, i) {
                      final ct = contacts[i];
                      return _ContactTile(
                        contact: ct,
                        books: [for (final id in ct.bookIds) if (bookMap[id] != null) bookMap[id]!],
                        selected: selectionMode ? selectedUids.contains(ct.uid) : ct.uid == selectedUid,
                        selectionMode: selectionMode,
                        c: c,
                        onTap: () => onSelect(ct),
                        onToggleSelect: () => onToggleSelect(ct),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _BookFilterChip extends StatelessWidget {
  final String label;
  final Color color;
  final bool selected;
  final ScheduleColors c;
  final VoidCallback onTap;
  const _BookFilterChip({
    required this.label,
    required this.color,
    required this.selected,
    required this.c,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(100),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: selected ? c.primary.withValues(alpha: 0.12) : c.surfaceAlt,
              borderRadius: BorderRadius.circular(100),
              border: Border.all(color: selected ? c.primary : c.divider),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                const SizedBox(width: 5),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 112),
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                          color: selected ? c.primary : c.textSub)),
                ),
              ],
            ),
          ),
        ),
      );
}

/// 横向滚动标签条（v0.0.8，复用组件 HorizontalChipStrip）：
/// - 单行不换行，触摸滑动 / 桌面鼠标拖动 / 横向滚轮均可滚动；
/// - 左/右可继续滚动的一侧显示渐隐提示，避免「看着被截断」。
class _HorizontalChipStrip extends StatefulWidget {
  final List<Widget> chips;
  final double height;
  const _HorizontalChipStrip({
    super.key,
    required this.chips,
    this.height = 30,
  });

  @override
  State<_HorizontalChipStrip> createState() => _HorizontalChipStripState();
}

class _HorizontalChipStripState extends State<_HorizontalChipStrip> {
  final ScrollController _controller = ScrollController();
  bool _canLeft = false;
  bool _canRight = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_updateEdges);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateEdges());
  }

  @override
  void didUpdateWidget(covariant _HorizontalChipStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateEdges());
  }

  @override
  void dispose() {
    _controller.removeListener(_updateEdges);
    _controller.dispose();
    super.dispose();
  }

  void _updateEdges() {
    if (!mounted || !_controller.hasClients) return;
    final pos = _controller.position;
    final left = pos.pixels > 0.5;
    final right = pos.pixels < pos.maxScrollExtent - 0.5;
    if (left != _canLeft || right != _canRight) {
      setState(() {
        _canLeft = left;
        _canRight = right;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final base = c.surface;
    return SizedBox(
      height: widget.height,
      child: Stack(
        children: [
          Positioned.fill(
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                dragDevices: const {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.trackpad,
                  PointerDeviceKind.stylus,
                  PointerDeviceKind.invertedStylus,
                },
              ),
              child: SingleChildScrollView(
                key: const Key('horizontal-chip-scroll'),
                controller: _controller,
                scrollDirection: Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                padding: const EdgeInsets.only(right: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: widget.chips,
                ),
              ),
            ),
          ),
          if (_canLeft)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 28,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [base, base.withValues(alpha: 0)],
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                    ),
                  ),
                ),
              ),
            ),
          if (_canRight)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: 28,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [base.withValues(alpha: 0), base],
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ContactTile extends ConsumerWidget {
  final Contact contact;
  final List<Map<String, Object?>> books;
  final bool selected;
  final bool selectionMode;
  final ScheduleColors c;
  final VoidCallback onTap;
  final VoidCallback onToggleSelect;

  const _ContactTile({
    required this.contact,
    required this.books,
    required this.selected,
    required this.selectionMode,
    required this.c,
    required this.onTap,
    required this.onToggleSelect,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sub = [contact.company, contact.department, contact.title]
        .where((s) => s.isNotEmpty)
        .join(' · ');
    final hasBirthday = contact.birthday != null;
    final eventCount = contact.events.length;
    final hasTags = hasBirthday || eventCount > 0 || books.isNotEmpty;
    // 列表最多直接展示 2 个通讯录标签；其余折叠为 +N，点击查看全部
    final shownBooks = books.take(2).toList();
    final hiddenBookCount = books.length - shownBooks.length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? c.surfaceAlt : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: selected ? c.primary.withValues(alpha: 0.35) : Colors.transparent),
          ),
          child: Row(
            children: [
              if (selectionMode)
                Checkbox(
                  value: selected,
                  onChanged: (_) => onToggleSelect(),
                  visualDensity: VisualDensity.compact,
                ),
              _Avatar(uid: contact.uid, initials: contact.initials, avatar: contact.avatar, size: 40),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(displayContactName(contact.displayName),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
                    if (sub.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: c.textSub)),
                    ],
                    if (hasTags) ...[
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        children: [
                          // 所属通讯录标签（最多 2 个，其余折叠为 +N 弹层）
                          for (final b in shownBooks)
                            _MiniTag(
                              icon: Icons.folder_outlined,
                              label: addressBookDisplayName(b),
                              active: true,
                              c: c,
                              color: bookColor(b['color_hex'] as String?),
                              maxWidth: 96,
                            ),
                          if (hiddenBookCount > 0)
                            _OverflowTag(
                              key: Key('book-overflow-${contact.uid}'),
                              count: hiddenBookCount,
                              c: c,
                              onTap: () => showContactBooksPopup(
                                  context, ref, contact, contact.displayName),
                            ),
                          if (hasBirthday)
                            _MiniTag(
                              icon: Icons.cake_outlined,
                              label: contact.birthday!.format(),
                              active: contact.syncBirthday,
                              c: c,
                            ),
                          if (eventCount > 0)
                            _MiniTag(
                              icon: Icons.celebration_outlined,
                              label: '$eventCount 个事件',
                              active: contact.syncEvents,
                              c: c,
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (!selectionMode) Icon(Icons.chevron_right, size: 18, color: c.textSub),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniTag extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final ScheduleColors c;
  final Color? color;
  final double maxWidth;
  const _MiniTag({
    required this.icon,
    required this.label,
    required this.active,
    required this.c,
    this.color,
    this.maxWidth = double.infinity,
  });

  @override
  Widget build(BuildContext context) {
    final accent = color ?? c.primary;
    return Tooltip(
      message: label,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        constraints: BoxConstraints(maxWidth: maxWidth),
        decoration: BoxDecoration(
          color: active ? accent.withValues(alpha: 0.10) : c.surfaceAlt,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11, color: active ? accent : c.textSub),
            const SizedBox(width: 3),
            Flexible(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 9, color: active ? accent : c.textSub)),
            ),
          ],
        ),
      ),
    );
  }
}

/// 折叠的通讯录数量胶囊：点击弹出该联系人的完整通讯录列表。
class _OverflowTag extends StatelessWidget {
  final int count;
  final ScheduleColors c;
  final VoidCallback onTap;
  const _OverflowTag({super.key, required this.count, required this.c, required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(5),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: c.surfaceAlt,
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: c.divider),
          ),
          child: Text('+$count',
              style: TextStyle(fontSize: 9, fontWeight: FontWeight.w600, color: c.textSub)),
        ),
      );
}

class _Avatar extends StatelessWidget {
  final String uid;
  final String initials;
  final String avatar;
  final double size;
  const _Avatar({
    required this.uid,
    required this.initials,
    this.avatar = '',
    required this.size,
  });

  Widget _fallback() {
    final color = _avatarColor(uid);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(size * 0.28)),
      child: Text(
        initials,
        style: TextStyle(
          fontSize: size * 0.36,
          fontWeight: FontWeight.w700,
          color: color.computeLuminance() > 0.6 ? const Color(0xFF17202E) : Colors.white,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final src = avatar.trim();
    if (src.isEmpty) return _fallback();
    final bytes = decodeAvatarBytes(src);
    if (bytes != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.28),
        child: Image.memory(
          bytes,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _fallback(),
        ),
      );
    }
    if (src.startsWith('http://') || src.startsWith('https://')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.28),
        child: Image.network(
          src,
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => _fallback(),
        ),
      );
    }
    return _fallback();
  }
}

class _ContactDetailPage extends ConsumerWidget {
  final String uid;
  const _ContactDetailPage({required this.uid});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final contacts = ref.watch(contactsProvider).value ?? [];
    final contact = contacts.where((e) => e.uid == uid).firstOrNull;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        title: Text(displayContactName(contact?.displayName ?? '联系人详情'),
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
      ),
      body: contact == null
          ? const EmptyState(title: '联系人已删除', subtitle: '返回列表查看其他联系人')
          : ContactDetailPanel(contact: contact),
    );
  }
}

class ContactDetailPanel extends ConsumerWidget {
  final Contact contact;
  const ContactDetailPanel({super.key, required this.contact});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final mappings = ref.watch(contactTypeMappingsProvider).value ?? ContactTypeMappings.defaults;
    final sub = [contact.company, contact.department, contact.title]
        .where((s) => s.isNotEmpty)
        .join(' · ');
    final now = DateTime.now();
    final age = contact.ageAt(now);
    final nextBirthday = contact.birthday?.nextOccurrence(now);
    final activeEvents = contact.events.where((e) => e.date.isValid).toList();
    final books = ref.watch(visibleAddressBooksProvider);
    final myBooks = [for (final id in contact.bookIds) if (books.where((b) => b['id'] == id).firstOrNull != null) books.where((b) => b['id'] == id).first];

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Avatar(uid: contact.uid, initials: contact.initials, avatar: contact.avatar, size: 56),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Flexible(
                        child: Text(displayContactName(contact.displayName),
                            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: c.text)),
                      ),
                      if (age != null) ...[
                        const SizedBox(width: 6),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Text('$age岁',
                              key: const Key('contact-age'),
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: c.textSub)),
                        ),
                      ],
                    ],
                  ),
                  if (contact.nickname.isNotEmpty)
                    Text('昵称：${contact.nickname}', style: TextStyle(fontSize: 11, color: c.textSub)),
                  if (sub.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(sub, style: TextStyle(fontSize: 12, color: c.textSub)),
                  ],
                ],
              ),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                // v0.3.0：待裁决差异条目禁止直接编辑，先到差异审阅裁决
                final allowed = await guardConflictEdit(context, contact.uid,
                    onGoReview: () {
                      ref.read(appViewProvider.notifier).state = AppView.more;
                      ref.read(moreRouteProvider.notifier).state = 'review';
                    });
                if (!allowed || !context.mounted) return;
                showContactEditorDialog(context, contact: contact);
              },
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: const Text('编辑'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (contact.isSystemCached) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.divider),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '系统通讯录缓存 · 来源账号：${SystemContactCacheBooks.labelFor(contact.nativeAccountType ?? '', contact.nativeAccountName ?? '')}',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.text),
                ),
                const SizedBox(height: 4),
                Text(
                  '不参与远程通讯录自动同步，也不镜像到「神奇通讯录」。'
                  '在此处编辑/删除会写回系统通讯录对应账号；如需推送到远程，请点「复制到远程通讯录」生成独立副本。',
                  style: TextStyle(fontSize: 10, color: c.textSub, height: 1.5),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
        // 所属通讯录（支持多通讯录标签；单联系人同步到指定通讯录）
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.divider),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('所属通讯录', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                    const SizedBox(height: 6),
                    if (myBooks.isEmpty)
                      Text('未归属任何通讯录', style: TextStyle(fontSize: 11, color: c.textSub))
                    else ...[
                      // v0.0.8：所属通讯录单行横向滚动，标签多时不换行撑高卡片
                      _HorizontalChipStrip(
                        key: const Key('contact-detail-books-strip'),
                        height: 28,
                        chips: [
                          for (final b in myBooks)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: bookColor(b['color_hex'] as String?).withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(100),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 7,
                                      height: 7,
                                      decoration: BoxDecoration(
                                          color: bookColor(b['color_hex'] as String?), shape: BoxShape.circle),
                                    ),
                                    const SizedBox(width: 5),
                                    Text(addressBookDisplayName(b),
                                        style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                            color: c.text)),
                                    if (b['kind'] == 'carddav' && (b['read_only'] as int? ?? 0) == 1) ...[
                                      const SizedBox(width: 4),
                                      Icon(Icons.lock_outline, size: 11, color: c.warning),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                      if (myBooks.length > 3) ...[
                        const SizedBox(height: 4),
                        Text('标签较多时可左右滑动查看全部',
                            style: TextStyle(fontSize: 10, color: c.textSub)),
                      ],
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (contact.isSystemCached)
                OutlinedButton.icon(
                  key: const Key('contact-copy-to-remote'),
                  onPressed: () => showCopyContactsToRemoteDialog(context, ref, [contact]),
                  icon: const Icon(Icons.content_copy, size: 16),
                  label: const Text('复制到远程通讯录'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                )
              else
                OutlinedButton.icon(
                  key: const Key('contact-sync-books'),
                  onPressed: () => _openSyncBooks(context, ref, [contact]),
                  icon: const Icon(Icons.drive_file_move_outline, size: 16),
                  label: const Text('同步到通讯录'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _buildDynamicInfoCard(context, contact, c, mappings),
        const SizedBox(height: 16),
        Text('同步到日程', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
        const SizedBox(height: 4),
        Text(contact.isSystemCached
            ? '系统通讯录缓存联系人不参与生日/事件派生，复制到远程通讯录后的独立副本可按需开启。'
            : '开启后自动在「生日与纪念日」日历生成每年全天事件，修改立即生效。',
            style: TextStyle(fontSize: 11, color: c.textSub)),
        const SizedBox(height: 10),
        Material(
          color: c.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: c.divider),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: Icon(Icons.cake_outlined, color: contact.syncBirthday ? c.primary : c.textSub),
                  title: Text('生日同步到日程',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
                  subtitle: Text(
                    contact.birthday == null
                        ? '未填写生日，在编辑中添加后生效'
                        : contact.syncBirthday
                            ? '每年 ${contact.birthday!.format()} · 下次：${nextBirthday!.year}年${nextBirthday.month}月${nextBirthday.day}日'
                            : '已关闭：生成的事件已从日程移除',
                    style: TextStyle(fontSize: 11, color: c.textSub),
                  ),
                  value: contact.syncBirthday,
                  onChanged: contact.isSystemCached
                      ? null
                      : (v) async {
                    await ref.read(contactActionsProvider).setSyncBirthday(contact, v);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text(v
                            ? '已开启生日同步：${contact.displayName}的生日将显示在日程中'
                            : '已关闭生日同步：已从日程移除生成的事件（联系人保留）'),
                      ));
                    }
                  },
                ),
                Divider(height: 1, color: c.divider),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: Icon(Icons.celebration_outlined, color: contact.syncEvents ? c.primary : c.textSub),
                  title: Text('事件同步到日程',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
                  subtitle: Text(
                    activeEvents.isEmpty
                        ? '暂无事件，在编辑中添加纪念日或重要事件'
                        : contact.syncEvents
                            ? '${activeEvents.length} 个事件已生成每年全天事件'
                            : '已关闭：生成的事件已从日程移除',
                    style: TextStyle(fontSize: 11, color: c.textSub),
                  ),
                  value: contact.syncEvents,
                  onChanged: contact.isSystemCached
                      ? null
                      : (v) async {
                    await ref.read(contactActionsProvider).setSyncEvents(contact, v);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text(v
                            ? '已开启事件同步：${activeEvents.length} 个事件将显示在日程中'
                            : '已关闭事件同步：已从日程移除生成的事件（联系人保留）'),
                      ));
                    }
                  },
                ),
              ],
            ),
          ),
        ),
        if (activeEvents.isNotEmpty && contact.syncEvents) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
            child: Column(
              children: [
                for (final ev in activeEvents)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      children: [
                        Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                                color: c.calendarColor('#B45373', 0), shape: BoxShape.circle)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text('${contact.displayName} · ${ev.label}',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                        ),
                        Text('每年 ${ev.date.format()}', style: TextStyle(fontSize: 11, color: c.textSub)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        Text('说明：日程事件为单向生成；在日历中修改或删除不会回写联系人。删除联系人、关闭开关会移除生成事件。'
            '2 月 29 日在平年按 3 月 1 日重复。',
            style: TextStyle(fontSize: 10, color: c.textSub, height: 1.45)),
      ],
    );
  }

  /// 按分组展示三方来源的全部动态字段，不遗漏任意 vCard / 系统通讯录扩展。
  Widget _buildDynamicInfoCard(
      BuildContext context, Contact contact, ScheduleColors c, ContactTypeMappings mappings) {
    final rows = <Widget>[];
    void section(String title, IconData icon, List<Widget> items) {
      if (items.isEmpty) return;
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
        child: Row(
          children: [
            Icon(icon, size: 13, color: c.primary),
            const SizedBox(width: 6),
            Text(title, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c.primary)),
          ],
        ),
      ));
      rows.addAll(items);
    }

    section('电话', Icons.phone_outlined, [
      for (final p in contact.phones)
        _InfoRow(
          icon: Icons.phone_outlined,
          label: mappings.valueLabel(p),
          value: p.value,
          c: c,
          actionIcon: Icons.call_outlined,
          onTap: () => openContactLink(context, contactPhoneUri(p.value)),
        ),
    ]);
    section('邮箱', Icons.mail_outline, [
      for (final e in contact.emails)
        _InfoRow(
          icon: Icons.mail_outline,
          label: mappings.valueLabel(e),
          value: e.value,
          c: c,
          actionIcon: Icons.open_in_new,
          onTap: () => openContactLink(context, contactEmailUri(e.value)),
        ),
    ]);
    section('地址', Icons.location_on_outlined, [
      for (final f in contact.addresses)
        Builder(builder: (context) {
          final line = mappings.addressLine(f);
          return _InfoRow(
            icon: Icons.location_on_outlined,
            label: '',
            value: line,
            c: c,
            actionIcon: Icons.copy_outlined,
            onTap: () => copyContactText(context, line),
          );
        }),
    ]);
    section('网址', Icons.link_outlined, [
      for (final f in contact.urls)
        _InfoRow(
          icon: Icons.link_outlined,
          label: mappings.fieldCategory(f),
          value: f.displayValue,
          c: c,
          actionIcon: Icons.open_in_new,
          onTap: () {
            final uri = contactWebUri(f.displayValue);
            if (uri != null) {
              openContactLink(context, uri);
            } else {
              copyContactText(context, f.displayValue);
            }
          },
        ),
    ]);
    section('社交工具', Icons.chat_bubble_outline, [
      for (final f in contact.socials)
        _InfoRow(
          icon: Icons.chat_bubble_outline,
          label: mappings.fieldCategory(f),
          value: f.displayValue,
          c: c,
          actionIcon: Icons.copy_outlined,
          onTap: () => copyContactText(context, f.displayValue),
        ),
    ]);
    section('其它字段', Icons.tune_outlined, [
      for (final f in contact.customFields)
        Builder(builder: (context) {
          final catRaw = mappings.categoryRaw(f);
          final label = catRaw.isNotEmpty ? mappings.label(catRaw) : _keyLabel(f.key);
          return _InfoRow(
            icon: Icons.tune_outlined,
            label: label,
            value: f.displayValue,
            c: c,
            actionIcon: Icons.copy_outlined,
            onTap: () => copyContactText(context, f.displayValue),
          );
        }),
      if (contact.note.isNotEmpty)
        _InfoRow(
          icon: Icons.notes_outlined,
          label: '备注',
          value: contact.note,
          c: c,
          actionIcon: Icons.copy_outlined,
          onTap: () => copyContactText(context, contact.note),
        ),
    ]);
    if (rows.isEmpty) {
      return _InfoCard(
        c: c,
        children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text('暂无联系方式，点击「编辑」补充电话、邮箱、部门、地址、网址、社交工具或备注。',
                style: TextStyle(fontSize: 12, color: c.textSub)),
          ),
        ],
      );
    }
    return _InfoCard(c: c, children: rows);
  }

  static String _keyLabel(String key) => switch (key) {
        'ROLE' => '角色',
        'CATEGORIES' => '分类',
        'EVENT' => '事件',
        'PHOTO' => '照片',
        'RELATED' => '关系',
        'IMPP' => '即时通讯',
        'URL' => '网址',
        'ADR' => '地址',
        _ => key,
      };
}

class _InfoCard extends StatelessWidget {
  final ScheduleColors c;
  final List<Widget> children;
  const _InfoCard({required this.c, required this.children});

  @override
  Widget build(BuildContext context) => Container(
        decoration:
            BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
        child: Column(children: children),
      );
}

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final ScheduleColors c;
  final VoidCallback? onTap;
  final IconData? actionIcon;
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.c,
    this.onTap,
    this.actionIcon,
  });

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: c.textSub),
          const SizedBox(width: 10),
          if (label.isNotEmpty) ...[
            SizedBox(
              width: 76,
              child: Text(label, maxLines: 2, style: TextStyle(fontSize: 10, color: c.textSub)),
            ),
            const SizedBox(width: 6),
          ] else
            const SizedBox(width: 4),
          Expanded(child: Text(value, style: TextStyle(fontSize: 13, color: c.text))),
          if (actionIcon != null)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Icon(actionIcon, size: 15, color: c.textSub.withValues(alpha: 0.75)),
            ),
        ],
      ),
    );
    if (onTap == null) return row;
    return Material(
      color: Colors.transparent,
      child: InkWell(onTap: onTap, child: row),
    );
  }
}
