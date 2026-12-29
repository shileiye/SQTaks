import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';

/// 新增远程 DAV 账户：CalDAV / CardDAV / WebDAV。
/// 密码只写入 flutter_secure_storage，SQLite 仅保存 secret_ref。
Future<void> showRemoteAccountDialog(BuildContext context, WidgetRef ref) async {
  final c = colorsOf(context);
  final nameCtrl = TextEditingController(text: '远程同步账户');
  final urlCtrl = TextEditingController();
  final userCtrl = TextEditingController();
  final passCtrl = TextEditingController();
  var protocol = 'caldav';
  var allowSelfSigned = true;

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: const Text('添加远程同步账户'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('协议', style: TextStyle(fontSize: 12, color: c.textSub)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                for (final p in ['caldav', 'carddav', 'webdav'])
                  ChoiceChip(
                    label: Text(p.toUpperCase()),
                    selected: protocol == p,
                    onSelected: (v) => setState(() => protocol = p),
                  ),
              ]),
              const SizedBox(height: 12),
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: '账户名称', isDense: true)),
              const SizedBox(height: 8),
              TextField(
                controller: urlCtrl,
                decoration: const InputDecoration(
                  labelText: '服务地址',
                  hintText: 'https://nas.local:5001/caldav/user/',
                  isDense: true,
                ),
                onChanged: (v) {
                  if (v.contains('carddav') && protocol == 'caldav') {
                    setState(() => protocol = 'carddav');
                  }
                },
              ),
              const SizedBox(height: 8),
              TextField(controller: userCtrl, decoration: const InputDecoration(labelText: '用户名', isDense: true)),
              const SizedBox(height: 8),
              TextField(
                controller: passCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: '应用专用密码', isDense: true),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: allowSelfSigned,
                onChanged: (v) => setState(() => allowSelfSigned = v ?? true),
                title: const Text('忽略自签证书（群晖内网常用）', style: TextStyle(fontSize: 12)),
              ),
              const SizedBox(height: 8),
              Text(
                '群晖 CalDAV 端口 5000/5001，不支持 QuickConnect；密码仅存系统安全存储。',
                style: TextStyle(fontSize: 11, color: c.textSub),
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存并同步')),
        ],
      ),
    ),
  );
  if (ok != true) return;

  final id = const Uuid().v4();
  final baseUrl = urlCtrl.text.trim();
  final account = <String, Object?>{
    'id': id,
    'protocol': protocol,
    'provider': baseUrl.contains('synology') ? 'synology' : 'generic',
    'display_name': nameCtrl.text.trim().isEmpty ? '远程同步账户' : nameCtrl.text.trim(),
    'base_url': baseUrl,
    'username': userCtrl.text.trim(),
    'secret_ref': 'sync_secret_$id',
    'enabled': 1,
    'allow_self_signed': allowSelfSigned ? 1 : 0,
  };
  await AppDatabase.instance.upsertSyncAccount(account);
  if (passCtrl.text.isNotEmpty) {
    await ref.read(syncEngineProvider).saveSecret(id, passCtrl.text);
  }
  ref.read(syncRevisionProvider.notifier).state++;
  unawaited(ref.read(syncControllerProvider.notifier).syncOne(account));
}

/// 删除远程账户及其安全存储中的密码。
Future<void> deleteRemoteAccount(WidgetRef ref, String id) async {
  await ref.read(syncEngineProvider).deleteSecret(id);
  await AppDatabase.instance.deleteSyncAccount(id);
  ref.read(syncRevisionProvider.notifier).state++;
}
