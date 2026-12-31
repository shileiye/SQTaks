import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_status.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/sq.dart';
import '../console/remote_account_dialog.dart';
import '../sync_center/account_repair_dialog.dart';
import '../sync_center/sync_source_qr.dart';

/// 同步源页（更多 › 同步源）：系统账号 + 远程账户列表、单独同步、诊断与二维码。
class SourcesPage extends ConsumerWidget {
  const SourcesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final accounts = ref.watch(syncAccountsProvider).value ?? const [];
    final sync = ref.watch(syncStatusProvider);
    final remote = accounts.where((a) => a['protocol'] != 'native').toList();
    final native = accounts.where((a) => a['protocol'] == 'native').firstOrNull;

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SqPageHeader(
        title: '同步源',
        subtitle: '系统账号与远程 CalDAV / CardDAV 服务，全部双向同步',
        actions: [
          SqSoftButton(
            label: '添加远程账户',
            icon: Icons.add_rounded,
            onPressed: () => showRemoteAccountDialog(context, ref),
          ),
        ],
      ),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 40),
          children: [
            if (native != null)
              _AccountCard(
                c: c,
                title: (native['name'] as String?) ?? '系统账号',
                sub: '系统日历 · 任务 · 通讯录（本机）',
                icon: Icons.smartphone_rounded,
                accent: c.success,
                status: sync.sources[native['id']],
                onRepair: () => showSystemAccountRepairDialog(context),
              )
            else
              SqCard(
                child: Row(children: [
                  Icon(Icons.info_outline_rounded, size: 18, color: c.textFaint),
                  const SizedBox(width: 8),
                  Expanded(child: Text('尚未接入系统账号，可在「更多 › 设置 › 桌面与后台」或诊断中开启。',
                      style: TextStyle(fontSize: 12, color: c.textSub))),
                ]),
              ),
            const SizedBox(height: 12),
            for (final acc in remote) ...[
              _AccountCard(
                c: c,
                title: (acc['name'] as String?) ?? (acc['host'] as String?) ?? '远程账户',
                sub: '${acc['protocol'] == 'carddav' ? 'CardDAV 通讯录' : 'CalDAV / WebDAV 日程'} · ${(acc['host'] as String?) ?? ''}',
                icon: Icons.dns_outlined,
                accent: c.primary,
                status: sync.sources[acc['id']],
              ),
              const SizedBox(height: 12),
            ],
            if (remote.isEmpty) ...[
              SqCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('还没有远程账户', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
                  const SizedBox(height: 6),
                  Text('添加群晖 / Nextcloud 等 CalDAV / CardDAV 服务后，系统与远端即可双向同步。',
                      style: TextStyle(fontSize: 12, color: c.textSub)),
                  const SizedBox(height: 12),
                  SqSoftButton(
                    label: '添加远程账户',
                    icon: Icons.add_rounded,
                    onPressed: () => showRemoteAccountDialog(context, ref),
                  ),
                ]),
              ),
            ],
            const SizedBox(height: 12),
            SqCard(
              child: Row(children: [
                Icon(Icons.qr_code_rounded, size: 20, color: c.primary),
                const SizedBox(width: 10),
                Expanded(child: Text('在另一台设备上快速接入同一同步源：扫码或粘贴加密配对串。',
                    style: TextStyle(fontSize: 12, color: c.textSub))),
                const SizedBox(width: 8),
                SqSoftButton(
                  label: '生成配对二维码',
                  icon: Icons.qr_code_2_rounded,
                  onPressed: remote.isEmpty
                      ? null
                      : () => showSyncSourceQrDialog(context, ref, remote.first),
                ),
              ]),
            ),
          ],
        ),
      ),
    ]);
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.c,
    required this.title,
    required this.sub,
    required this.icon,
    required this.accent,
    this.status,
    this.onRepair,
  });

  final ScheduleColors c;
  final String title;
  final String sub;
  final IconData icon;
  final Color accent;
  final SourceSyncStatus? status;
  final VoidCallback? onRepair;

  @override
  Widget build(BuildContext context) {
    final st = status?.state;
    final (label, color) = switch (st) {
      (SourceSyncState.running) => ('同步中', c.primary),
      (SourceSyncState.success) => ('正常', c.success),
      (SourceSyncState.error) => ('异常', c.danger),
      _ => ('待机', c.textFaint),
    };
    return SqCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: accent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, size: 20, color: accent),
          ),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 2),
            Text(sub, style: TextStyle(fontSize: 11.5, color: c.textFaint), maxLines: 1, overflow: TextOverflow.ellipsis),
          ])),
          SqTag(label, color: color),
        ]),
        if (status?.lastError != null && status!.lastError!.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: c.danger.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(status!.lastError!, style: TextStyle(fontSize: 11.5, color: c.danger), maxLines: 3, overflow: TextOverflow.ellipsis),
          ),
        ] else if (status?.lastSuccessAt != null) ...[
          const SizedBox(height: 10),
          Text('最近成功：${_fmtTime(status!.lastSuccessAt!)}',
              style: TextStyle(fontSize: 11, color: c.textFaint)),
        ],
        if (onRepair != null) ...[
          const SizedBox(height: 10),
          SqSoftButton(label: '诊断与修复', icon: Icons.healing_rounded, onPressed: onRepair),
        ],
      ]),
    );
  }
}

String _fmtTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}
