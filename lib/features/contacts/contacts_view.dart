import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/contact.dart';
import '../../core/platform/native_contacts.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';
import 'contact_editor.dart';

const _avatarPalette = ['#2563EB', '#16806A', '#C2790A', '#B45373', '#0E7490', '#6D4AC4', '#B45359', '#3B729F'];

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
  bool _syncingSystem = false;

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _syncSystemContacts() async {
    setState(() => _syncingSystem = true);
    final result = await ref.read(syncControllerProvider.notifier).syncSystemContacts();
    if (!mounted) return;
    setState(() => _syncingSystem = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(result.toString())));
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final async = ref.watch(contactsProvider);
    final width = MediaQuery.sizeOf(context).width;
    final twoPane = width >= 860;
    final accounts = ref.watch(syncAccountsProvider).value ?? [];
    final cardAccounts = accounts.where((a) => a['protocol'] == 'carddav').toList();
    int? lastSync;
    for (final a in cardAccounts) {
      final t = a['last_sync_at'] as int?;
      if (t != null && (lastSync == null || t > lastSync)) lastSync = t;
    }

    return async.when(
      loading: () => const LoadingSkeleton(),
      error: (e, _) => EmptyState(title: '读取联系人失败', subtitle: '$e'),
      data: (contacts) {
        final q = _query.trim().toLowerCase();
        final filtered = q.isEmpty
            ? contacts
            : contacts.where((ct) {
                return ct.displayName.toLowerCase().contains(q) ||
                    ct.company.toLowerCase().contains(q) ||
                    ct.title.toLowerCase().contains(q) ||
                    ct.phones.any((p) => p.value.contains(q)) ||
                    ct.emails.any((e) => e.value.toLowerCase().contains(q));
              }).toList();
        final selected = filtered.where((ct) => ct.uid == _selectedUid).firstOrNull ??
            (filtered.isNotEmpty ? filtered.first : null);

        final listPanel = _ContactListPanel(
          contacts: filtered,
          total: contacts.length,
          selectedUid: selected?.uid,
          searchController: _search,
          searchFocus: _searchFocus,
          query: _query,
          c: c,
          lastSync: lastSync,
          hasCardDav: cardAccounts.isNotEmpty,
          onQueryChanged: (v) => setState(() => _query = v),
          onSelect: (ct) {
            if (twoPane) {
              setState(() => _selectedUid = ct.uid);
            } else {
              Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => _ContactDetailPage(uid: ct.uid),
              ));
            }
          },
          onAdd: () => showContactEditorDialog(context),
          showSystemSync: NativeContactsBridge.instance.isSupported,
          syncingSystem: _syncingSystem,
          onSyncSystem: _syncSystemContacts,
        );

        if (!twoPane) return listPanel;

        return Row(
          children: [
            SizedBox(width: 340, child: listPanel),
            Expanded(
              child: selected == null
                  ? EmptyState(
                      title: contacts.isEmpty ? '还没有联系人' : '没有匹配的联系人',
                      subtitle: contacts.isEmpty
                          ? '点击新建，或在同步中心添加群晖 CardDAV 同步通讯录'
                          : '试试更换搜索关键词',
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
  final String? selectedUid;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final String query;
  final ScheduleColors c;
  final int? lastSync;
  final bool hasCardDav;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<Contact> onSelect;
  final VoidCallback onAdd;
  final bool showSystemSync;
  final bool syncingSystem;
  final VoidCallback onSyncSystem;

  const _ContactListPanel({
    required this.contacts,
    required this.total,
    required this.selectedUid,
    required this.searchController,
    required this.searchFocus,
    required this.query,
    required this.c,
    required this.lastSync,
    required this.hasCardDav,
    required this.onQueryChanged,
    required this.onSelect,
    required this.onAdd,
    this.showSystemSync = false,
    this.syncingSystem = false,
    required this.onSyncSystem,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: c.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('联系人', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
                    const SizedBox(width: 6),
                    Text('$total 位', style: TextStyle(fontSize: 11, color: c.textSub)),
                    const Spacer(),
                    if (showSystemSync)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: IconButton(
                          tooltip: '同步系统通讯录',
                          visualDensity: VisualDensity.compact,
                          onPressed: syncingSystem ? null : onSyncSystem,
                          icon: syncingSystem
                              ? const SizedBox(
                                  width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                              : Icon(Icons.sync_alt, size: 18, color: c.primary),
                        ),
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
                      hintText: '搜索姓名、公司、电话或邮箱',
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
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(Icons.cloud_outlined, size: 13, color: hasCardDav ? c.success : c.textSub),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        hasCardDav
                            ? 'CardDAV 上次成功同步：${formatLastSyncTime(lastSync)}'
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
                    subtitle: total == 0 ? '新建联系人或同步群晖 CardDAV 通讯录' : '换一个关键词试试',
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
                        selected: ct.uid == selectedUid,
                        c: c,
                        onTap: () => onSelect(ct),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _ContactTile extends StatelessWidget {
  final Contact contact;
  final bool selected;
  final ScheduleColors c;
  final VoidCallback onTap;
  const _ContactTile({required this.contact, required this.selected, required this.c, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final sub = [contact.company, contact.title].where((s) => s.isNotEmpty).join(' · ');
    final hasBirthday = contact.birthday != null;
    final eventCount = contact.events.length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? c.surfaceAlt : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: selected ? c.primary.withValues(alpha: 0.35) : Colors.transparent),
          ),
          child: Row(
            children: [
              _Avatar(uid: contact.uid, initials: contact.initials, size: 40),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(contact.displayName,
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
                    if (hasBirthday || eventCount > 0) ...[
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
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
              Icon(Icons.chevron_right, size: 18, color: c.textSub),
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
  const _MiniTag({required this.icon, required this.label, required this.active, required this.c});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: active ? c.primary.withValues(alpha: 0.10) : c.surfaceAlt,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11, color: active ? c.primary : c.textSub),
            const SizedBox(width: 3),
            Text(label, style: TextStyle(fontSize: 9, color: active ? c.primary : c.textSub)),
          ],
        ),
      );
}

class _Avatar extends StatelessWidget {
  final String uid;
  final String initials;
  final double size;
  const _Avatar({required this.uid, required this.initials, required this.size});

  @override
  Widget build(BuildContext context) {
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
        title: Text(contact?.displayName ?? '联系人详情',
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
    final sub = [contact.company, contact.title].where((s) => s.isNotEmpty).join(' · ');
    final now = DateTime.now();
    final nextBirthday = contact.birthday?.nextOccurrence(now);
    final activeEvents = contact.events.where((e) => e.date.isValid).toList();

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Avatar(uid: contact.uid, initials: contact.initials, size: 56),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(contact.displayName,
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: c.text)),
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
              onPressed: () => showContactEditorDialog(context, contact: contact),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: const Text('编辑'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _InfoCard(
          c: c,
          children: [
            if (contact.phones.isNotEmpty) ...[
              for (final p in contact.phones) _InfoRow(icon: Icons.phone_outlined, label: _typeLabel(p.type), value: p.value, c: c),
            ],
            if (contact.emails.isNotEmpty)
              for (final e in contact.emails) _InfoRow(icon: Icons.mail_outline, label: _typeLabel(e.type), value: e.value, c: c),
            if (contact.address.isNotEmpty) _InfoRow(icon: Icons.location_on_outlined, label: '地址', value: contact.address, c: c),
            if (contact.note.isNotEmpty) _InfoRow(icon: Icons.notes_outlined, label: '备注', value: contact.note, c: c),
            if (contact.phones.isEmpty && contact.emails.isEmpty && contact.address.isEmpty && contact.note.isEmpty)
              Padding(
                padding: const EdgeInsets.all(14),
                child: Text('暂无联系方式，点击「编辑」补充电话、邮箱、地址或备注。',
                    style: TextStyle(fontSize: 12, color: c.textSub)),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Text('同步到日程', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
        const SizedBox(height: 4),
        Text('开启后自动在「生日与纪念日」日历生成每年全天事件，修改立即生效。',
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
                title: Text('生日同步到日程', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
                subtitle: Text(
                  contact.birthday == null
                      ? '未填写生日，在编辑中添加后生效'
                      : contact.syncBirthday
                          ? '每年 ${contact.birthday!.format()} · 下次：${nextBirthday!.year}年${nextBirthday.month}月${nextBirthday.day}日'
                          : '已关闭：生成的事件已从日程移除',
                  style: TextStyle(fontSize: 11, color: c.textSub),
                ),
                value: contact.syncBirthday,
                onChanged: (v) async {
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
                title: Text('事件同步到日程', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
                subtitle: Text(
                  activeEvents.isEmpty
                      ? '暂无事件，在编辑中添加纪念日或重要事件'
                      : contact.syncEvents
                          ? '${activeEvents.length} 个事件已生成每年全天事件'
                          : '已关闭：生成的事件已从日程移除',
                  style: TextStyle(fontSize: 11, color: c.textSub),
                ),
                value: contact.syncEvents,
                onChanged: (v) async {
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
            decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
            child: Column(
              children: [
                for (final ev in activeEvents)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      children: [
                        Container(width: 8, height: 8, decoration: BoxDecoration(color: c.calendarColor('#B45373', 0), shape: BoxShape.circle)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text('${contact.displayName} · ${ev.label}',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                        ),
                        Text('每年 ${ev.date.format()}',
                            style: TextStyle(fontSize: 11, color: c.textSub)),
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

  String _typeLabel(String type) => switch (type) {
        'cell' => '手机',
        'work' => '工作',
        'home' => '个人',
        'fax' => '传真',
        _ => '其他',
      };
}

class _InfoCard extends StatelessWidget {
  final ScheduleColors c;
  final List<Widget> children;
  const _InfoCard({required this.c, required this.children});

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
        child: Column(children: children),
      );
}

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final ScheduleColors c;
  const _InfoRow({required this.icon, required this.label, required this.value, required this.c});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 17, color: c.textSub),
            const SizedBox(width: 10),
            SizedBox(
              width: 44,
              child: Text(label, style: TextStyle(fontSize: 10, color: c.textSub)),
            ),
            Expanded(child: SelectableText(value, style: TextStyle(fontSize: 13, color: c.text))),
          ],
        ),
      );
}
