import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/navigation/navigation_provider.dart';
import '../../core/platform/desktop_integration.dart';
import '../../core/platform/native_calendar.dart';
import '../../core/platform/system_account.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/adaptive_scaffold.dart';
import '../../shared/widgets/sync_status.dart';
import '../sync_center/account_repair_dialog.dart';
import '../sync_center/sync_source_qr.dart';
import '../calendars/calendar_lists_dialog.dart';
import '../contacts/address_books_dialog.dart';
import 'remote_account_dialog.dart';

/// v0.2.0 同步控制台：系统通讯录/日程/任务 ↔ 本地缓存 ↔ 远程 DAV 的集中管理与状态总览。
class ConsoleDashboard extends ConsumerWidget {
  const ConsoleDashboard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final stats = ref.watch(cacheStatsProvider).value ?? const {};
    final accounts = ref.watch(syncAccountsProvider).value ?? const [];
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    final sync = ref.watch(syncControllerProvider);
    final bgOn = (settings['background_service_enabled'] ?? '1') != '0';
    final conflicts = stats['conflicts'] ?? 0;
    final remoteAccounts = accounts.where((a) => a['protocol'] != 'native').toList();
    final nativeAcc = accounts.where((a) => a['protocol'] == 'native').firstOrNull;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _Card(
          c: c,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(width: 10, height: 10, decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: sync.running ? c.primary : c.success,
              )),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  sync.running ? '后台自动同步中' : '后台自动同步已就绪',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text),
                ),
              ),
              if (bgOn) _Tag(c: c, text: '后台常驻已开启', color: c.success),
            ]),
            const SizedBox(height: 10),
            const SyncStatusBanner(compact: true),
            const SizedBox(height: 8),
            _metricRow(c, stats),
          ]),
        ),
        const SizedBox(height: 14),
        _Card(
          c: c,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('双向同步通道', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: _sideBox(c, '系统内容', '日历 · 任务 · 通讯录', c.surfaceAlt, c.text)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.swap_horiz, size: 22, color: c.primary),
              ),
              Expanded(child: _sideBox(c, '本地缓存', '对账 · 指纹 · 冲突队列',
                  c.success.withValues(alpha: 0.10), c.success)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.swap_horiz, size: 22, color: c.primary),
              ),
              Expanded(child: _sideBox(c, '远程 DAV', 'CalDAV · CardDAV · WebDAV',
                  c.primary.withValues(alpha: 0.10), c.primary)),
            ]),
            const SizedBox(height: 10),
            Text('本地数据库仅作缓存与对账，不独立维护通讯录与日程；冲突由用户逐条裁决。',
                style: TextStyle(fontSize: 11, color: c.textSub)),
          ]),
        ),
        const SizedBox(height: 14),
        InkWell(
          onTap: () => ref.read(appViewProvider.notifier).state = AppView.review,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: c.warning.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: c.warning.withValues(alpha: 0.45)),
            ),
            child: Row(children: [
              Icon(Icons.compare_arrows_rounded, color: c.warning),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('$conflicts 条差异待裁决',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
                const SizedBox(height: 2),
                Text('系统与远端同时修改，逐条选择保留来源或批量应用',
                    style: TextStyle(fontSize: 11, color: c.textSub)),
              ])),
              const Icon(Icons.chevron_right),
            ]),
          ),
        ),
        const SizedBox(height: 14),
        _Card(
          c: c,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('免打开后台同步', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text))),
              Switch(
                value: bgOn,
                onChanged: (v) async {
                  await ref.read(syncControllerProvider.notifier).setBackgroundServiceEnabled(v);
                },
              ),
            ]),
            Text('Android 常驻通知服务监听本地改动 + 周期轮询远端；Windows 每 15 分钟无界面计划任务；开机自启。',
                style: TextStyle(fontSize: 11, color: c.textSub)),
          ]),
        ),
        const SizedBox(height: 14),
        _CategorySyncCard(c: c),
        const SizedBox(height: 14),
        InkWell(
          onTap: () => ref.read(appViewProvider.notifier).state = AppView.cache,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.divider),
            ),
            child: Row(children: [
              Icon(Icons.search, size: 18, color: c.textSub),
              const SizedBox(width: 10),
              Expanded(child: Text('检索缓存（只读）：日程 / 任务 / 联系人',
                  style: TextStyle(fontSize: 12, color: c.textSub))),
              const Icon(Icons.chevron_right, size: 18),
            ]),
          ),
        ),
        const SizedBox(height: 14),
        _Card(
          c: c,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('同步来源', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text))),
              FilledButton.tonalIcon(
                onPressed: () => showRemoteAccountDialog(context, ref),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('添加远程账户'),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 34)),
              ),
            ]),
            const SizedBox(height: 10),
            _SystemAccountTile(c: c, nativeAcc: nativeAcc),
            for (final acc in remoteAccounts) _RemoteAccountTile(c: c, account: acc),
            if (nativeAcc == null && remoteAccounts.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text('尚未配置系统账号或远程账户，请先添加以启用双向同步。',
                    style: TextStyle(fontSize: 12, color: c.textSub)),
              ),
          ]),
        ),
      ],
    );
  }

  Widget _metricRow(ScheduleColors c, Map<String, int> s) => Row(children: [
        for (final e in [
          ('日程', '${s['events'] ?? 0}'),
          ('任务', '${s['tasks'] ?? 0}'),
          ('联系人', '${s['contacts'] ?? 0}'),
          ('待裁决', '${s['conflicts'] ?? 0}'),
        ]) ...[
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(e.$1, style: TextStyle(fontSize: 11, color: c.textSub)),
              const SizedBox(height: 2),
              Text(e.$2, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: c.text)),
            ]),
          ),
        ],
      ]);

  Widget _sideBox(ScheduleColors c, String title, String sub, Color bg, Color accent) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: accent)),
          const SizedBox(height: 3),
          Text(sub, style: TextStyle(fontSize: 10, color: c.textSub)),
        ]),
      );
}

/// v0.3.0：分类同步总览——日程/任务分类与远程通讯录的启用/停用入口。
class _CategorySyncCard extends ConsumerWidget {
  final ScheduleColors c;
  const _CategorySyncCard({required this.c});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cals = ref.watch(calendarsProvider).value ?? const <Map<String, Object?>>[];
    final books = ref.watch(addressBooksProvider).value ?? const <Map<String, Object?>>[];
    final eventCals = cals.where((x) => x['kind'] == 'event').toList();
    final taskCals = cals.where((x) => x['kind'] == 'task').toList();
    int enabledCount(List<Map<String, Object?>> list) =>
        list.where((x) => (x['sync_enabled'] as int? ?? 1) == 1).length;
    final remoteBooks = books.where((b) => b['kind'] == 'carddav').toList();
    final enabledBooks = remoteBooks.where((b) => (b['enabled'] as int? ?? 1) == 1).length;
    return _Card(
      c: c,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text('分类同步',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text))),
          _Tag(c: c, text: '可逐项启用/停用', color: c.primary),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: _stat('日程分类', '${enabledCount(eventCals)}/${eventCals.length}')),
          Expanded(child: _stat('任务分类', '${enabledCount(taskCals)}/${taskCals.length}')),
          Expanded(child: _stat('远程通讯录', '$enabledBooks/${remoteBooks.length}')),
        ]),
        const SizedBox(height: 8),
        Text('停用后不拉取、不推送、不删除远端与缓存，并从系统日历移除已镜像事件；缓存保留并隐藏，重新启用后自动恢复。',
            style: TextStyle(fontSize: 11, color: c.textSub, height: 1.35)),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => showCalendarListsDialog(context, ref),
              icon: const Icon(Icons.tune, size: 16),
              label: const Text('管理日历分类'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 34)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => showAddressBooksDialog(context, ref),
              icon: const Icon(Icons.library_books_outlined, size: 16),
              label: const Text('管理远程通讯录'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 34)),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _stat(String label, String value) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: 11, color: c.textSub)),
        const SizedBox(height: 2),
        Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: c.text)),
      ]);
}

class _Card extends StatelessWidget {
  final ScheduleColors c;
  final Widget child;
  const _Card({required this.c, required this.child});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.divider),
        ),
        child: child,
      );
}

class _Tag extends StatelessWidget {
  final ScheduleColors c;
  final String text;
  final Color color;
  const _Tag({required this.c, required this.text, required this.color});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(text, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: color)),
      );
}

class _SystemAccountTile extends ConsumerWidget {
  final ScheduleColors c;
  final Map<String, Object?>? nativeAcc;
  const _SystemAccountTile({required this.c, required this.nativeAcc});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!SystemAccountBridge.instance.isSupported && !DesktopIntegration.isDesktop) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(10)),
        child: Row(children: [
          Icon(Icons.phone_android, size: 18, color: c.primary),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('系统账号 · 神奇日程（日历）/ 神奇通讯录（联系人）',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
            Text(nativeAcc == null ? '未启用，点击启用后自动同步系统通讯录/日历/任务' : '已启用 · 联系人镜像到「神奇通讯录」账号，本地监听 + 周期兜底',
                style: TextStyle(fontSize: 10, color: c.textSub)),
          ])),
          if (nativeAcc == null)
            TextButton(
              onPressed: () async {
                if (SystemAccountBridge.instance.isSupported) {
                  await ref.read(syncControllerProvider.notifier).enableSystemAccount();
                } else {
                  await NativeCalendarBridge.instance.requestPermission();
                  await AppDatabase.instance.upsertSyncAccount({
                    'id': 'native_desktop',
                    'protocol': 'native',
                    'provider': 'native',
                    'display_name': '系统日历',
                    'base_url': '',
                    'username': '',
                    'secret_ref': 'sync_secret_native_desktop',
                    'enabled': 1,
                    'allow_self_signed': 1,
                  });
                  ref.read(syncRevisionProvider.notifier).state++;
                  unawaited(ref.read(syncControllerProvider.notifier).syncAll());
                }
              },
              child: const Text('启用'),
            )
          else ...[
            if (SystemAccountBridge.instance.isSupported)
              IconButton(
                tooltip: '系统账号诊断与修复',
                icon: Icon(Icons.build_outlined, size: 18, color: c.textSub),
                onPressed: () => showSystemAccountRepairDialog(context),
              ),
            IconButton(
              tooltip: '立即同步',
              icon: Icon(Icons.sync, size: 18, color: c.primary),
              onPressed: () => unawaited(ref.read(syncControllerProvider.notifier).syncAll()),
            ),
          ],
        ]),
      ),
    );
  }
}

class _RemoteAccountTile extends ConsumerWidget {
  final ScheduleColors c;
  final Map<String, Object?> account;
  const _RemoteAccountTile({required this.c, required this.account});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = account['display_name']?.toString() ?? '远程账户';
    final protocol = (account['protocol'] as String? ?? '').toUpperCase();
    final error = account['last_error'] as String?;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(10)),
        child: Row(children: [
          Icon(Icons.cloud_sync_outlined, size: 18, color: c.primary),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$name · $protocol',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
            Text(error ?? (account['base_url'] as String? ?? ''),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: error == null ? c.textSub : c.danger)),
          ])),
          IconButton(
            key: Key('remote-qr-${account['id']}'),
            tooltip: '服务器二维码（另一台设备扫码导入）',
            icon: Icon(Icons.qr_code_2, size: 18, color: c.textSub),
            onPressed: () => showSyncSourceQrDialog(context, ref, account),
          ),
          IconButton(
            tooltip: '同步此账户',
            icon: Icon(Icons.sync, size: 18, color: c.primary),
            onPressed: () => unawaited(ref.read(syncControllerProvider.notifier).syncOne(account)),
          ),
          IconButton(
            tooltip: '删除账户',
            icon: Icon(Icons.delete_outline, size: 18, color: c.danger),
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('删除远程账户'),
                  content: Text('确定删除「$name」及其本地缓存密码吗？'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
                  ],
                ),
              );
              if (ok == true) await deleteRemoteAccount(ref, account['id'] as String);
            },
          ),
        ]),
      ),
    );
  }
}
