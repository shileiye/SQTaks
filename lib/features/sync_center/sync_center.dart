import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/platform/native_calendar.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/theme/app_theme.dart';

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
                Text('本地 SQLite 为唯一事实源；冲突时保留本地副本，绝不静默覆盖。',
                    style: TextStyle(fontSize: 12, color: c.textSub)),
              ]),
            ),
            FilledButton.icon(
              onPressed: sync.running ? null : () => ref.read(syncControllerProvider.notifier).syncAll(),
              icon: Icon(sync.running ? Icons.hourglass_top : Icons.sync, size: 18),
              label: Text(sync.running ? '同步中…' : '立即全部同步'),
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
        const SizedBox(height: 10),
        if (accounts.isEmpty)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.divider)),
            child: Column(children: [
              Icon(Icons.cloud_off_outlined, size: 40, color: c.divider),
              const SizedBox(height: 10),
              Text('尚未配置同步源', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
              const SizedBox(height: 6),
              Text('可添加群晖 Calendar、WebDAV 目录或系统原生日历',
                  style: TextStyle(fontSize: 12, color: c.textSub)),
            ]),
          ),
        for (final acc in accounts)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _AccountCard(
              account: acc,
              c: c,
              onSync: () => ref.read(syncControllerProvider.notifier).syncOne(acc),
              onDelete: () async {
                await AppDatabase.instance.deleteSyncAccount(acc['id'] as String);
                await ref.read(syncEngineProvider).removeSecret(acc['id'] as String);
                ref.invalidate(syncAccountsProvider);
              },
            ),
          ),
        const SizedBox(height: 20),
        Wrap(
          spacing: 10,
          children: [
            FilledButton.tonalIcon(
                onPressed: () => _showAddDialog(context, ref, 'synology'),
                icon: const Icon(Icons.dns_outlined, size: 18),
                label: const Text('添加群晖 Calendar')),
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
          decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.divider)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Synology Calendar 适配要点', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 8),
            for (final tip in SyncEngine.synologyHelp)
              Padding(padding: const EdgeInsets.only(bottom: 5),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(Icons.check_circle_outline, size: 14, color: c.success),
                    const SizedBox(width: 8),
                    Expanded(child: Text(tip, style: TextStyle(fontSize: 11, color: c.textSub))),
                  ])),
          ]),
        ),
      ],
    );
  }
}

class _AccountCard extends StatelessWidget {
  final Map<String, Object?> account;
  final ScheduleColors c;
  final VoidCallback onSync;
  final VoidCallback onDelete;
  const _AccountCard({required this.account, required this.c, required this.onSync, required this.onDelete});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.divider)),
        child: Row(
          children: [
            Container(width: 40, height: 40,
                decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(10)),
                child: Icon(account['protocol'] == 'native' ? Icons.calendar_today
                    : (account['protocol'] == 'webdav' ? Icons.folder_shared : Icons.dns),
                    size: 20, color: c.primary)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(account['display_name'] as String? ?? '',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
                const SizedBox(height: 3),
                Text('${(account['protocol'] as String? ?? '').toUpperCase()}  ·  ${account['base_url'] ?? NativeCalendarBridge.instance.platformLabel}',
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: c.textSub)),
                if ((account['allow_self_signed'] as int? ?? 1) == 1 && account['protocol'] != 'native')
                  Text('已启用自签证书兼容', style: TextStyle(fontSize: 10, color: c.warning)),
                if (account['last_error'] != null && (account['last_error'] as String).isNotEmpty)
                  Text('错误：${account['last_error']}', maxLines: 2,
                      style: TextStyle(fontSize: 10, color: c.danger)),
              ]),
            ),
            IconButton(onPressed: onSync, tooltip: '同步', icon: Icon(Icons.sync, color: c.primary)),
            IconButton(onPressed: onDelete, tooltip: '移除', icon: Icon(Icons.delete_outline, color: c.textSub)),
          ],
        ),
      );
}

void _showAddDialog(BuildContext context, WidgetRef ref, String preset) async {
  final isNative = preset == 'native';
  final isSynology = preset == 'synology';
  final isWebDav = preset == 'webdav';
  final nameCtrl = TextEditingController(text: isSynology ? '群晖 Calendar'
      : isNative ? NativeCalendarBridge.instance.platformLabel
      : isWebDav ? 'WebDAV 目录' : 'CalDAV 账户');
  final hostCtrl = TextEditingController();
  final userCtrl = TextEditingController();
  final passCtrl = TextEditingController();
  bool allowSelfSigned = true;
  final c = colorsOf(context);

  final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
    builder: (ctx, setState) => AlertDialog(
    backgroundColor: c.surface,
    title: Text(isNative ? '启用系统日历双向同步' : isSynology ? '添加 Synology Calendar' : '添加同步账户'),
    content: SizedBox(
      width: 460,
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: '显示名称')),
          const SizedBox(height: 10),
          if (!isNative) ...[
            TextField(controller: hostCtrl,
                decoration: InputDecoration(labelText: isSynology ? 'NAS 地址或完整 CalDAV URL' : '服务器 URL',
                    hintText: isSynology ? 'https://nas.example.com:5001/caldav/t1/' : 'https://...')),
            const SizedBox(height: 10),
            TextField(controller: userCtrl, decoration: const InputDecoration(labelText: '用户名（建议 ASCII）')),
            const SizedBox(height: 10),
            TextField(controller: passCtrl, obscureText: true,
                decoration: const InputDecoration(labelText: '密码 / 应用专用密码')),
            if (isSynology) ...[
              const SizedBox(height: 6),
              Align(alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                      onPressed: () {
                        final h = hostCtrl.text.trim();
                        final u = userCtrl.text.trim();
                        if (h.isNotEmpty && u.isNotEmpty) {
                          hostCtrl.text = SyncEngine.guessSynologyCalDav(h, u);
                        }
                      },
                      icon: const Icon(Icons.auto_fix_high, size: 16),
                      label: const Text('推断群晖 CalDAV 地址（默认 5001，保留自定义端口）'))),
            ],
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: allowSelfSigned,
              onChanged: (v) => setState(() => allowSelfSigned = v ?? true),
              title: Text('忽略证书校验（自签/内网证书）', style: TextStyle(fontSize: 12, color: c.text)),
            ),
            Align(alignment: Alignment.centerLeft,
                child: Text('提示：以套件设置 → CalDAV 账号中复制的 URL 为准；不支持 QuickConnect。',
                    style: TextStyle(fontSize: 11, color: c.textSub))),
          ] else
            Text('将请求 ${NativeCalendarBridge.instance.platformLabel} 访问权限，并实现日程双向同步。',
                style: TextStyle(fontSize: 12, color: c.textSub)),
        ]),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
    ],
  )));
  if (ok != true) return;
  final id = const Uuid().v4();
  final protocol = isNative ? 'native' : isWebDav ? 'webdav' : 'caldav';
  final baseUrl = isNative ? '' : hostCtrl.text.trim();
  final url = baseUrl.isEmpty && isSynology && userCtrl.text.isNotEmpty
      ? SyncEngine.guessSynologyCalDav(hostCtrl.text, userCtrl.text)
      : baseUrl;
  await AppDatabase.instance.upsertSyncAccount({
    'id': id,
    'protocol': protocol,
    'provider': isSynology ? 'synology' : isNative ? 'native' : 'generic',
    'display_name': nameCtrl.text.trim().isEmpty ? '同步账户' : nameCtrl.text.trim(),
    'base_url': url,
    'username': userCtrl.text.trim(),
    'secret_ref': 'sync_secret_$id',
    'enabled': 1,
    'allow_self_signed': allowSelfSigned ? 1 : 0,
  });
  if (!isNative && passCtrl.text.isNotEmpty) {
    await ref.read(syncEngineProvider).saveSecret(id, passCtrl.text);
  }
  ref.invalidate(syncAccountsProvider);
  if (isNative) {
    final granted = await NativeCalendarBridge.instance.requestPermission();
    if (!granted && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未获得系统日历权限，请在系统设置中授权')));
    }
  }
}
