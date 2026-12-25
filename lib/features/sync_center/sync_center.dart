import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/platform/native_calendar.dart';
import '../../core/platform/native_contacts.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';
import '../calendars/calendar_lists_dialog.dart';
import '../contacts/address_books_dialog.dart';

class SyncCenterView extends ConsumerWidget {
  const SyncCenterView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final accounts = ref.watch(syncAccountsProvider).value ?? [];
    final allBooks = ref.watch(addressBooksProvider).value ?? const <Map<String, Object?>>[];
    final sync = ref.watch(syncControllerProvider);
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('同步中心', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: c.text)),
                const SizedBox(height: 4),
                Text('本地 SQLite 为唯一事实源；本地修改立即生效并实时推送到 CalDAV / CardDAV / WebDAV，冲突时保留本地与远端副本。',
                    style: TextStyle(fontSize: 12, color: c.textSub)),
              ]),
            ),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => showCalendarListsDialog(context, ref),
                  icon: const Icon(Icons.tune, size: 18),
                  label: const Text('管理日历清单'),
                ),
                OutlinedButton.icon(
                  onPressed: () => showAddressBooksDialog(context, ref),
                  icon: const Icon(Icons.library_books_outlined, size: 18),
                  label: const Text('通讯录与别名'),
                ),
                FilledButton.icon(
                  onPressed: sync.running ? null : () => ref.read(syncControllerProvider.notifier).syncAll(),
                  icon: Icon(sync.running ? Icons.hourglass_top : Icons.sync, size: 18),
                  label: Text(sync.running ? '同步中…' : '立即全部同步'),
                ),
              ],
            ),
          ],
        ),
        if (sync.message != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(8)),
            child: Text(sync.message!, style: TextStyle(fontSize: 12, color: c.text)),
          ),
        ],
        const SizedBox(height: 16),
        _SyncPolicyCard(c: c, settings: settings),
        const SizedBox(height: 20),
        Text('已配置同步源 (${accounts.length})', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
        const SizedBox(height: 4),
        Text('每个同步源显示最近一次成功同步时间；失败时保留上一次成功时间并在卡片上提示错误。',
            style: TextStyle(fontSize: 11, color: c.textSub)),
        const SizedBox(height: 10),
        if (accounts.isEmpty)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
                color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
            child: Column(children: [
              Icon(Icons.cloud_off_outlined, size: 40, color: c.divider),
              const SizedBox(height: 10),
              Text('尚未配置同步源', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
              const SizedBox(height: 6),
              Text('可添加群晖 Calendar（日程/任务）、群晖 Contacts（联系人 CardDAV）、WebDAV 或系统原生日历',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: c.textSub)),
            ]),
          ),
        for (final acc in accounts)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _AccountCard(
              key: ValueKey('account-card-${acc['id']}'),
              account: acc,
              books: [
                for (final b in allBooks)
                  if (b['account_id'] == acc['id']) b,
              ],
              c: c,
              syncing: sync.running,
              onSync: () => ref.read(syncControllerProvider.notifier).syncOne(acc),
              onRename: () => _renameAccount(context, ref, acc),
              onToggleBook: (book, enabled) => _toggleBook(context, ref, acc, book, enabled),
              onDelete: () async {
                final id = acc['id'] as String;
                await AppDatabase.instance.deleteSyncAccount(id);
                await ref.read(syncEngineProvider).removeSecret(id);
                ref.read(syncRevisionProvider.notifier).state++;
              },
            ),
          ),
        const SizedBox(height: 20),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
                onPressed: () => _showAddDialog(context, ref, 'synology'),
                icon: const Icon(Icons.dns_outlined, size: 18),
                label: const Text('添加群晖 Calendar')),
            FilledButton.tonalIcon(
                onPressed: () => _showAddDialog(context, ref, 'carddav'),
                icon: const Icon(Icons.contacts_outlined, size: 18),
                label: const Text('添加群晖 CardDAV（通讯录）')),
            FilledButton.tonalIcon(
                onPressed: () => _showAddDialog(context, ref, 'caldav'),
                icon: const Icon(Icons.event_repeat, size: 18),
                label: const Text('添加通用 CalDAV')),
            FilledButton.tonalIcon(
                onPressed: () => _showAddDialog(context, ref, 'webdav'),
                icon: const Icon(Icons.folder_shared_outlined, size: 18),
                label: const Text('添加 WebDAV 目录')),
            FilledButton.tonalIcon(
                onPressed: () => _showAddDialog(context, ref, 'native'),
                icon: const Icon(Icons.phone_android_outlined, size: 18),
                label: const Text('启用系统日历双向同步')),
          ],
        ),
        const SizedBox(height: 20),
        _SystemContactsCard(c: c),
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
              color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Synology Calendar / Contacts 适配要点',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 8),
            for (final tip in [...SyncEngine.synologyHelp, ...SyncEngine.synologyCardDavHelp])
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(Icons.check_circle_outline, size: 14, color: c.success),
                  const SizedBox(width: 8),
                  Expanded(child: Text(tip, style: TextStyle(fontSize: 11, color: c.textSub))),
                ]),
              ),
          ]),
        ),
      ],
    );
  }
}

Future<void> _renameAccount(
    BuildContext context, WidgetRef ref, Map<String, Object?> account) async {
  final id = account['id'] as String;
  final current = account['display_name'] as String? ?? '';
  final value = await showDialog<String>(
    context: context,
    builder: (_) => TextPromptDialog(
      title: '编辑同步源名称',
      description: '仅修改本机显示名称，不会改变服务器地址或账号。',
      label: '显示名称',
      initialValue: current,
      confirmLabel: '保存',
      maxLength: 40,
      requiredMessage: '名称不能为空',
      fieldKey: const Key('rename-account-field'),
      confirmKey: const Key('rename-account-save'),
    ),
  );
  if (value == null || value.isEmpty || value == current) return;
  await ref.read(syncAccountActionsProvider).rename(id, value);
}

Future<void> _toggleBook(BuildContext context, WidgetRef ref, Map<String, Object?> account,
    Map<String, Object?> book, bool enabled) async {
  final id = book['id'] as String;
  final name = addressBookDisplayName(book);
  await ref.read(addressBookActionsProvider).setEnabled(id, enabled);
  if (!context.mounted) return;
  if (enabled && (account['enabled'] as int? ?? 1) == 1) {
    unawaited(ref.read(syncControllerProvider.notifier).syncOne(account));
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已启用「$name」，正在同步该通讯录')));
  } else if (!enabled) {
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已停用「$name」：不再同步，也不会显示在联系人中')));
  }
}

class _AccountCard extends StatelessWidget {
  final Map<String, Object?> account;
  final List<Map<String, Object?>> books;
  final ScheduleColors c;
  final bool syncing;
  final VoidCallback onSync;
  final VoidCallback onRename;
  final void Function(Map<String, Object?> book, bool enabled) onToggleBook;
  final VoidCallback onDelete;
  const _AccountCard({
    super.key,
    required this.account,
    required this.books,
    required this.c,
    required this.syncing,
    required this.onSync,
    required this.onRename,
    required this.onToggleBook,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final protocol = account['protocol'] as String? ?? '';
    final last = account['last_sync_at'] as int?;
    final error = account['last_error'] as String?;
    final protoLabel = switch (protocol) {
      'caldav' => 'CalDAV · 日程/任务',
      'carddav' => 'CardDAV · 联系人',
      'webdav' => 'WebDAV · 文件',
      'native' => '系统日历',
      _ => protocol.toUpperCase(),
    };
    final icon = switch (protocol) {
      'native' => Icons.calendar_today,
      'webdav' => Icons.folder_shared,
      'carddav' => Icons.contacts_outlined,
      _ => account['provider'] == 'synology' ? Icons.dns : Icons.cloud_outlined,
    };
    final location = protocol == 'native'
        ? NativeCalendarBridge.instance.platformLabel
        : (account['base_url'] as String? ?? '');
    final enabledBooks = books.where((b) => (b['enabled'] as int? ?? 1) == 1).length;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
        children: [
          Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, size: 20, color: c.primary)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(
                children: [
                  Flexible(
                    child: Text(account['display_name'] as String? ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(4)),
                    child: Text(protoLabel, style: TextStyle(fontSize: 9, color: c.textSub)),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text('${account['provider'] == 'synology' ? '群晖 · ' : ''}$location',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: c.textSub)),
              const SizedBox(height: 4),
              Row(
                children: [
                  Icon(last == null ? Icons.schedule : Icons.check_circle_outline,
                      size: 13, color: last == null ? c.textSub : c.success),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text('上次成功同步：${formatLastSyncTime(last)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: last == null ? c.textSub : c.success)),
                  ),
                ],
              ),
              if (error != null && error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('上次失败：$error',
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: c.danger)),
                ),
            ]),
          ),
          IconButton(
            key: Key('rename-account-${account['id']}'),
            onPressed: onRename,
            tooltip: '编辑名称',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.edit_outlined, size: 18, color: c.textSub),
          ),
          IconButton(
            onPressed: syncing ? null : onSync,
            tooltip: '立即同步',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.sync, color: syncing ? c.textSub : c.primary),
          ),
          IconButton(
            onPressed: onDelete,
            tooltip: '移除同步源',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.delete_outline, color: c.textSub),
          ),
        ],
          ),
          if (protocol == 'carddav') ...[
            Divider(height: 22, color: c.divider),
            Row(
              children: [
                Icon(Icons.library_books_outlined, size: 15, color: c.primary),
                const SizedBox(width: 6),
                Text('同步的通讯录 ($enabledBooks/${books.length})',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.text)),
                const Spacer(),
                Text('关闭后不同步、不显示',
                    style: TextStyle(fontSize: 10, color: c.textSub)),
              ],
            ),
            const SizedBox(height: 3),
            Text('可按通讯录单独启用或停用；停用后不再拉取与推送，也不会显示在联系人中，本地已有数据保留，可随时重新启用。',
                style: TextStyle(fontSize: 10, color: c.textSub, height: 1.4)),
            const SizedBox(height: 8),
            if (books.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text('尚未发现通讯录，点击「立即同步」后显示可同步的通讯录。',
                    style: TextStyle(fontSize: 11, color: c.textSub)),
              )
            else
              for (final b in books)
                Builder(builder: (context) {
                  final id = b['id'] as String;
                  final enabled = (b['enabled'] as int? ?? 1) == 1;
                  final readOnly = b['kind'] == 'carddav' && (b['read_only'] as int? ?? 0) == 1;
                  return Container(
                    key: Key('sync-book-row-$id'),
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                    decoration: BoxDecoration(
                      color: enabled ? c.bg : c.surfaceAlt,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: enabled
                                ? bookColor(b['color_hex'] as String?)
                                : c.textSub.withValues(alpha: 0.45),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(addressBookDisplayName(b),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: enabled ? c.text : c.textSub)),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: c.surface,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      readOnly ? 'CardDAV · 只读' : 'CardDAV',
                                      style: TextStyle(
                                          fontSize: 9,
                                          color: readOnly ? c.warning : c.textSub),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                enabled
                                    ? '上次同步：${formatLastSyncTime(b['last_synced_at'])}'
                                    : '已停用 · 不同步、不显示',
                                style: TextStyle(
                                    fontSize: 10,
                                    color: enabled ? c.success : c.textSub),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          key: Key('book-toggle-$id'),
                          value: enabled,
                          onChanged: (v) => onToggleBook(b, v),
                        ),
                      ],
                    ),
                  );
                }),
          ],
        ],
      ),
    );
  }
}

void _showAddDialog(BuildContext context, WidgetRef ref, String preset) async {
  final isNative = preset == 'native';
  final isSynology = preset == 'synology';
  final isWebDav = preset == 'webdav';
  final isCardDav = preset == 'carddav';
  final nameCtrl = TextEditingController(
      text: isSynology
          ? '群晖 Calendar'
          : isCardDav
              ? '群晖 Contacts'
              : isNative
                  ? NativeCalendarBridge.instance.platformLabel
                  : isWebDav
                      ? 'WebDAV 目录'
                      : 'CalDAV 账户');
  final hostCtrl = TextEditingController();
  final userCtrl = TextEditingController();
  final passCtrl = TextEditingController();
  bool allowSelfSigned = true;
  final c = colorsOf(context);

  final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
              builder: (ctx, setState) => AlertDialog(
            backgroundColor: c.surface,
            title: Text(isNative
                ? '启用系统日历双向同步'
                : isSynology
                    ? '添加 Synology Calendar'
                    : isCardDav
                        ? '添加群晖 CardDAV（通讯录）'
                        : '添加同步账户'),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: '显示名称')),
                  const SizedBox(height: 10),
                  if (!isNative) ...[
                    TextField(
                        controller: hostCtrl,
                        decoration: InputDecoration(
                            labelText: isCardDav
                                ? 'CardDAV 地址簿 URL'
                                : isSynology
                                    ? 'NAS 地址或完整 CalDAV URL'
                                    : '服务器 URL',
                            hintText: isCardDav
                                ? 'https://nas.example.com:5001/carddav/用户/地址簿ID/'
                                : isSynology
                                    ? 'https://nas.example.com:5001/caldav/'
                                    : 'https://...')),
                    const SizedBox(height: 10),
                    TextField(
                        controller: userCtrl,
                        decoration: const InputDecoration(labelText: '用户名（建议 ASCII）')),
                    const SizedBox(height: 10),
                    TextField(
                        controller: passCtrl,
                        obscureText: true,
                        decoration: const InputDecoration(labelText: '密码 / 应用专用密码')),
                    if (isSynology) ...[
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                            onPressed: () {
                              final h = hostCtrl.text.trim();
                              final u = userCtrl.text.trim();
                              if (h.isNotEmpty && u.isNotEmpty) {
                                hostCtrl.text = SyncEngine.guessSynologyCalDav(h, u);
                              }
                            },
                            icon: const Icon(Icons.auto_fix_high, size: 16),
                            label: const Text('推断群晖 CalDAV 地址（默认 5001，保留自定义端口）')),
                      ),
                    ],
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: allowSelfSigned,
                      onChanged: (v) => setState(() => allowSelfSigned = v ?? true),
                      title: Text('忽略证书校验（自签/内网证书）',
                          style: TextStyle(fontSize: 12, color: c.text)),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                          isCardDav
                              ? '提示：群晖 Contacts 仅支持 vCard 3.0；地址簿 URL 以套件设置中复制的 CardDAV 地址为准，不支持 QuickConnect。'
                              : '提示：以套件设置 → CalDAV 账号中复制的 URL 为准；不支持 QuickConnect。',
                          style: TextStyle(fontSize: 11, color: c.textSub)),
                    ),
                  ] else
                    Text('将请求 ${NativeCalendarBridge.instance.platformLabel} 访问权限，并实现日程双向同步。',
                        style: TextStyle(fontSize: 12, color: c.textSub)),
                ]),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存并同步')),
            ],
          )));
  if (ok != true) return;
  final id = const Uuid().v4();
  final protocol = isNative
      ? 'native'
      : isWebDav
          ? 'webdav'
          : isCardDav
              ? 'carddav'
              : 'caldav';
  final baseUrl = isNative ? '' : hostCtrl.text.trim();
  final url = baseUrl.isEmpty && isSynology && userCtrl.text.isNotEmpty
      ? SyncEngine.guessSynologyCalDav(hostCtrl.text, userCtrl.text)
      : baseUrl;
  final account = <String, Object?>{
    'id': id,
    'protocol': protocol,
    'provider': isSynology || isCardDav ? 'synology' : isNative ? 'native' : 'generic',
    'display_name': nameCtrl.text.trim().isEmpty ? '同步账户' : nameCtrl.text.trim(),
    'base_url': url,
    'username': userCtrl.text.trim(),
    'secret_ref': 'sync_secret_$id',
    'enabled': 1,
    'allow_self_signed': allowSelfSigned ? 1 : 0,
  };
  await AppDatabase.instance.upsertSyncAccount(account);
  if (!isNative && passCtrl.text.isNotEmpty) {
    await ref.read(syncEngineProvider).saveSecret(id, passCtrl.text);
  }
  ref.read(syncRevisionProvider.notifier).state++;
  if (isNative) {
    final granted = await NativeCalendarBridge.instance.requestPermission();
    if (!granted && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未获得系统日历权限，请在系统设置中授权')));
    }
  }
  unawaited(ref.read(syncControllerProvider.notifier).syncOne(account));
}


class _SyncPolicyCard extends ConsumerWidget {
  final ScheduleColors c;
  final Map<String, String> settings;
  const _SyncPolicyCard({required this.c, required this.settings});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = settings['sync_mode'] == 'scheduled' ? 'scheduled' : 'realtime';
    final autoSync = (settings['auto_sync_enabled'] ?? '1') != '0';
    final interval = int.tryParse(settings['sync_interval_minutes'] ?? '15') ?? 15;
    final options = <int>[1, 5, 15, 30, 60, 120, 360, 720, 1440];
    if (!options.contains(interval)) {
      options.add(interval);
      options.sort();
    }
    final actions = ref.read(itemActionsProvider);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.tune, size: 18, color: c.primary),
              const SizedBox(width: 8),
              Text('同步策略', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
              const Spacer(),
              Text(mode == 'scheduled' ? '定时同步' : '实时同步',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.primary)),
            ],
          ),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                  value: 'realtime',
                  label: Text('实时同步'),
                  icon: Icon(Icons.bolt, size: 16)),
              ButtonSegment(
                  value: 'scheduled',
                  label: Text('定时同步'),
                  icon: Icon(Icons.schedule, size: 16)),
            ],
            selected: {mode},
            onSelectionChanged: (selection) async {
              final next = selection.first;
              await actions.updateSetting('sync_mode', next);
              if (next == 'realtime') {
                ref.read(syncControllerProvider.notifier).triggerRealtime();
              }
            },
          ),
          const SizedBox(height: 10),
          Text(
            mode == 'realtime'
                ? '本地新增、修改、删除成功后 300ms 防抖立即推送到所有同步源；同时按下方间隔自动拉取远端变更，保证多端一致。'
                : '本地修改立即保存并刷新界面，在下方间隔到达或手动「立即全部同步」时统一推送与拉取；定时拉取由下方开关控制。',
            style: TextStyle(fontSize: 11, color: c.textSub, height: 1.45),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: c.surfaceAlt,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(Icons.autorenew, size: 16, color: autoSync ? c.primary : c.textSub),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('定时自动同步远端变更到本地',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                      Text(
                        autoSync
                            ? '已开启：每 ${interval >= 60 && interval % 60 == 0 ? '${interval ~/ 60} 小时' : '$interval 分钟'}自动拉取并同步，隐藏到托盘/后台同样生效'
                            : '已关闭：远端变更仅在手动同步时拉取',
                        style: TextStyle(fontSize: 10, color: c.textSub),
                      ),
                    ],
                  ),
                ),
                Switch(
                  key: const Key('auto-sync-switch'),
                  value: autoSync,
                  onChanged: (v) => actions.updateSetting('auto_sync_enabled', v ? '1' : '0'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('自动同步间隔（定时 / 轮询）',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                    Text('应用隐藏到托盘或后台服务运行时同样生效',
                        style: TextStyle(fontSize: 10, color: c.textSub)),
                  ],
                ),
              ),
              DropdownButton<int>(
                key: const Key('auto-sync-interval'),
                value: interval,
                underline: const SizedBox.shrink(),
                style: TextStyle(fontSize: 12, color: c.text),
                items: [
                  for (final m in options)
                    DropdownMenuItem(
                      value: m,
                      child: Text(m >= 60 && m % 60 == 0 ? '每 ${m ~/ 60} 小时' : '每 $m 分钟'),
                    ),
                ],
                onChanged: (v) async {
                  if (v == null) return;
                  await actions.updateSetting('sync_interval_minutes', '$v');
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SystemContactsCard extends ConsumerStatefulWidget {
  final ScheduleColors c;
  const _SystemContactsCard({required this.c});

  @override
  ConsumerState<_SystemContactsCard> createState() => _SystemContactsCardState();
}

class _SystemContactsCardState extends ConsumerState<_SystemContactsCard> {
  bool _busy = false;

  Future<void> _sync() async {
    setState(() => _busy = true);
    final result = await ref.read(syncControllerProvider.notifier).syncSystemContacts();
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(result.toString())));
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final supported = NativeContactsBridge.instance.isSupported;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
      child: Row(
        children: [
          Icon(Icons.contacts_outlined, size: 20, color: c.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('系统通讯录（本机）',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
                const SizedBox(height: 3),
                Text(
                  supported
                      ? '双向同步本机通讯录：系统联系人导入软件并经 CardDAV 同步到云端；软件联系人写回系统通讯录并自动去重。'
                      : '仅 Android / iOS 支持同步本机通讯录；桌面端请使用 CardDAV 同步。',
                  style: TextStyle(fontSize: 11, color: c.textSub, height: 1.4),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          FilledButton.tonalIcon(
            onPressed: supported && !_busy ? _sync : null,
            icon: _busy
                ? const SizedBox(
                    width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync_alt, size: 18),
            label: Text(_busy ? '同步中…' : '同步系统通讯录'),
          ),
        ],
      ),
    );
  }
}
