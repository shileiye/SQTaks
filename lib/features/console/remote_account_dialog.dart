import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_source_share.dart';
import '../../core/theme/app_theme.dart';
import '../sync_center/sync_source_qr.dart';

/// 新增远程 DAV 账户：CalDAV / CardDAV / WebDAV。
/// 密码只写入 flutter_secure_storage，SQLite 仅保存 secret_ref。
/// v0.3.1：恢复 V1 的快捷导入——导入加密字符串 / 扫码（Android）/ 上传二维码图片，
/// 自动识别协议并填写地址、账号与密码。
Future<void> showRemoteAccountDialog(BuildContext context, WidgetRef ref) async {
  final c = colorsOf(context);
  final nameCtrl = TextEditingController(text: '远程同步账户');
  final urlCtrl = TextEditingController();
  final userCtrl = TextEditingController();
  final passCtrl = TextEditingController();
  var protocol = 'caldav';
  var allowSelfSigned = true;
  SyncSourceShare? imported;
  var importError = '';
  var importing = false;

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        void applyShare(SyncSourceShare s) {
          setState(() {
            imported = s;
            importError = '';
            importing = false;
            protocol = s.protocol;
            nameCtrl.text = s.displayName;
            urlCtrl.text = s.baseUrl;
            userCtrl.text = s.username;
            passCtrl.text = s.password;
            allowSelfSigned = s.allowSelfSigned;
          });
        }

        Future<void> applyToken(String token) async {
          try {
            final s = await SyncSourceShareCodec.decode(token);
            if (!ctx.mounted) return;
            applyShare(s);
          } catch (e) {
            if (!ctx.mounted) return;
            setState(() {
              importing = false;
              importError = e is FormatException ? e.message : '导入失败：$e';
            });
          }
        }

        String importErrorText(Object e) =>
            e is FormatException ? e.message : '识别失败：$e';

        final canScan = Platform.isAndroid || Platform.isIOS;
        return AlertDialog(
          title: const Text('添加远程同步账户'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.bg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: imported != null ? c.primary.withValues(alpha: 0.5) : c.divider),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.qr_code_2, size: 16, color: c.primary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          imported == null
                              ? '快速导入远程服务器（导入字符串 / 扫码 / 上传二维码）'
                              : '已导入：${imported!.protocolLabel} · ${imported!.displayName}',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: imported == null ? c.textSub : c.primary),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('remote-import-string'),
                          onPressed: importing
                              ? null
                              : () async {
                                  final token = await showSyncSourceTokenInputDialog(ctx);
                                  if (token == null || token.trim().isEmpty) return;
                                  setState(() {
                                    importing = true;
                                    importError = '';
                                  });
                                  await applyToken(token);
                                },
                          icon: const Icon(Icons.keyboard_alt_outlined, size: 15),
                          label: const Text('导入字符串', style: TextStyle(fontSize: 12)),
                          style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 32),
                              padding: const EdgeInsets.symmetric(horizontal: 10)),
                        ),
                        if (canScan)
                          OutlinedButton.icon(
                            key: const Key('remote-import-scan'),
                            onPressed: importing
                                ? null
                                : () async {
                                    setState(() {
                                      importing = true;
                                      importError = '';
                                    });
                                    try {
                                      final s = await scanSyncSourceShare(ctx);
                                      if (!ctx.mounted) return;
                                      if (s == null) {
                                        setState(() => importing = false);
                                      } else {
                                        applyShare(s);
                                      }
                                    } catch (e) {
                                      if (!ctx.mounted) return;
                                      setState(() {
                                        importing = false;
                                        importError = importErrorText(e);
                                      });
                                    }
                                  },
                            icon: const Icon(Icons.qr_code_scanner, size: 15),
                            label: const Text('扫码', style: TextStyle(fontSize: 12)),
                            style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 32),
                                padding: const EdgeInsets.symmetric(horizontal: 10)),
                          ),
                        OutlinedButton.icon(
                          key: const Key('remote-import-image'),
                          onPressed: importing
                              ? null
                              : () async {
                                  setState(() {
                                    importing = true;
                                    importError = '';
                                  });
                                  try {
                                    final s = await pickSyncSourceShareFromImage();
                                    if (!ctx.mounted) return;
                                    if (s == null) {
                                      setState(() => importing = false);
                                    } else {
                                      applyShare(s);
                                    }
                                  } catch (e) {
                                    if (!ctx.mounted) return;
                                    setState(() {
                                      importing = false;
                                      importError = importErrorText(e);
                                    });
                                  }
                                },
                          icon: const Icon(Icons.image_outlined, size: 15),
                          label: const Text('上传二维码', style: TextStyle(fontSize: 12)),
                          style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 32),
                              padding: const EdgeInsets.symmetric(horizontal: 10)),
                        ),
                      ],
                    ),
                    if (importError.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(importError,
                            style: TextStyle(fontSize: 11, color: c.danger)),
                      ),
                  ]),
                ),
                const SizedBox(height: 12),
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
                TextField(
                    key: const Key('remote-name'),
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: '账户名称', isDense: true)),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('remote-url'),
                  controller: urlCtrl,
                  decoration: const InputDecoration(
                    labelText: '服务地址',
                    hintText: 'https://nas.local:5001/caldav/user/',
                    isDense: true,
                  ),
                  onChanged: (v) {
                    if (imported != null) return;
                    if (v.contains('carddav') && protocol == 'caldav') {
                      setState(() => protocol = 'carddav');
                    }
                  },
                ),
                const SizedBox(height: 8),
                TextField(
                    key: const Key('remote-user'),
                    controller: userCtrl,
                    decoration: const InputDecoration(labelText: '用户名', isDense: true)),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('remote-pass'),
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
            FilledButton(
                key: const Key('remote-save'),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('保存并同步')),
          ],
        );
      },
    ),
  );
  if (ok != true) return;

  final id = const Uuid().v4();
  final baseUrl = urlCtrl.text.trim();
  final account = <String, Object?>{
    'id': id,
    'protocol': protocol,
    'provider': imported?.provider ?? (baseUrl.contains('synology') ? 'synology' : 'generic'),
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
