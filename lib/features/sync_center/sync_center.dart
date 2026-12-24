import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/platform/native_calendar.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';
import '../calendars/calendar_lists_dialog.dart';

class SyncCenterView extends ConsumerWidget {
  const SyncCenterView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final accounts = ref.watch(syncAccountsProvider).value ?? [];
    final sync = ref.watch(syncControllerProvider);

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
              account: acc,
              c: c,
              syncing: sync.running,
              onSync: () => ref.read(syncControllerProvider.notifier).syncOne(acc),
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
        const SizedBox(height: 24),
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

class _AccountCard extends StatelessWidget {
  final Map<String, Object?> account;
  final ScheduleColors c;
  final bool syncing;
  final VoidCallback onSync;
  final VoidCallback onDelete;
  const _AccountCard({
    required this.account,
    required this.c,
    required this.syncing,
    required this.onSync,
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
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
      child: Row(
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
            onPressed: syncing ? null : onSync,
            tooltip: '立即同步',
            icon: Icon(Icons.sync, color: syncing ? c.textSub : c.primary),
          ),
          IconButton(
            onPressed: onDelete,
            tooltip: '移除同步源',
            icon: Icon(Icons.delete_outline, color: c.textSub),
          ),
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
