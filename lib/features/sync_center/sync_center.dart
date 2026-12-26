import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/platform/native_calendar.dart';
import '../../core/platform/native_contacts.dart';
import '../../core/platform/system_account.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/sync/sync_source_share.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';
import '../../shared/widgets/sync_status.dart';
import '../calendars/calendar_lists_dialog.dart';
import '../contacts/address_books_dialog.dart';
import 'account_repair_dialog.dart';
import 'sync_source_qr.dart';

class SyncCenterView extends ConsumerWidget {
  const SyncCenterView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final mobile = width < 600;
    final accounts = ref.watch(syncAccountsProvider).value ?? [];
    final allBooks = ref.watch(addressBooksProvider).value ?? const <Map<String, Object?>>[];
    final sync = ref.watch(syncControllerProvider);
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    final androidAccount = SystemAccountBridge.instance.isSupported;
    final nativeAccounts = accounts.where((a) => a['protocol'] == 'native').toList();
    final visibleAccounts = androidAccount
        ? accounts.where((a) => a['protocol'] != 'native').toList()
        : accounts;

    return ListView(
      padding: EdgeInsets.all(mobile ? 12 : 20),
      children: [
        _SyncHeader(c: c, mobile: mobile, sync: sync),
        const SizedBox(height: 12),
        // v0.1.0：统一实时状态横幅（阶段、进度、逐源状态、最近成功时间）
        const SyncStatusBanner(),
        const SizedBox(height: 16),
        _SyncBusCard(
          c: c,
          mobile: mobile,
          androidAccount: androidAccount,
          accounts: accounts,
          sync: sync,
        ),
        const SizedBox(height: 16),
        if (androidAccount) ...[
          _SystemAccountCard(
            c: c,
            mobile: mobile,
            account: nativeAccounts.isNotEmpty ? nativeAccounts.first : null,
            settings: settings,
          ),
          const SizedBox(height: 16),
        ],
        _BackgroundSyncCard(c: c, mobile: mobile, settings: settings),
        const SizedBox(height: 16),
        _SyncPolicyCard(c: c, settings: settings, mobile: mobile),
        const SizedBox(height: 16),
        Text('已配置同步源 (${visibleAccounts.length})',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
        const SizedBox(height: 4),
        Text('每个同步源显示最近一次成功同步时间；失败时保留上一次成功时间并在卡片上提示错误。',
            style: TextStyle(fontSize: 11, color: c.textSub)),
        const SizedBox(height: 10),
        if (visibleAccounts.isEmpty)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.divider)),
            child: Column(children: [
              Icon(Icons.cloud_off_outlined, size: 40, color: c.divider),
              const SizedBox(height: 10),
              Text('尚未配置同步源', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
              const SizedBox(height: 6),
              Text(
                  androidAccount
                      ? '可添加群晖 Calendar（日程/任务）、群晖 Contacts（联系人 CardDAV）、WebDAV，或在上方接入系统账号'
                      : '可添加群晖 Calendar（日程/任务）、群晖 Contacts（联系人 CardDAV）、WebDAV 或系统原生日历',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: c.textSub)),
            ]),
          ),
        for (final acc in visibleAccounts)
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
              mobile: mobile,
              syncing: sync.running,
              onSync: () => ref.read(syncControllerProvider.notifier).syncOne(acc),
              onRename: () => _renameAccount(context, ref, acc),
              onQr: () => showSyncSourceQrDialog(context, ref, acc),
              onToggleBook: (book, enabled) => _toggleBook(context, ref, acc, book, enabled),
              onDelete: () async {
                final id = acc['id'] as String;
                await AppDatabase.instance.deleteSyncAccount(id);
                await ref.read(syncEngineProvider).removeSecret(id);
                ref.read(syncRevisionProvider.notifier).state++;
              },
            ),
          ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            _TonalAction(
                c: c,
                icon: Icons.dns_outlined,
                label: '添加群晖 Calendar',
                onTap: () => _showAddDialog(context, ref, 'synology')),
            _TonalAction(
                c: c,
                icon: Icons.contacts_outlined,
                label: '添加群晖 CardDAV（通讯录）',
                onTap: () => _showAddDialog(context, ref, 'carddav')),
            _TonalAction(
                c: c,
                icon: Icons.event_repeat,
                label: '添加通用 CalDAV',
                onTap: () => _showAddDialog(context, ref, 'caldav')),
            _TonalAction(
                c: c,
                icon: Icons.folder_shared_outlined,
                label: '添加 WebDAV 目录',
                onTap: () => _showAddDialog(context, ref, 'webdav')),
            if (!androidAccount)
              _TonalAction(
                  c: c,
                  icon: Icons.phone_android_outlined,
                  label: '启用系统日历双向同步',
                  onTap: () => _showAddDialog(context, ref, 'native')),
          ],
        ),
        if (!androidAccount) ...[
          const SizedBox(height: 16),
          _SystemContactsCard(c: c, mobile: mobile),
        ],
        const SizedBox(height: 16),
        _SyncTipsCard(c: c, androidAccount: androidAccount),
      ],
    );
  }
}

/// 页头：桌面保留「标题 + 说明 + 按钮同行」，移动端纵向堆叠、按钮换行不溢出。
class _SyncHeader extends ConsumerWidget {
  final ScheduleColors c;
  final bool mobile;
  final SyncState sync;
  const _SyncHeader({required this.c, required this.mobile, required this.sync});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final buttons = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _OutlinedAction(
          c: c,
          icon: Icons.tune,
          label: '管理日历清单',
          onTap: () => showCalendarListsDialog(context, ref),
        ),
        _OutlinedAction(
          c: c,
          icon: Icons.library_books_outlined,
          label: '通讯录与别名',
          onTap: () => showAddressBooksDialog(context, ref),
        ),
        _PrimaryAction(
          c: c,
          icon: sync.running ? Icons.hourglass_top : Icons.sync,
          label: sync.running ? '同步中…' : '立即全部同步',
          onTap: sync.running ? null : () => ref.read(syncControllerProvider.notifier).syncAll(),
        ),
      ],
    );
    final desc = Text(
      '本地 SQLite 为唯一事实源；本地修改立即生效并实时推送到 CalDAV / CardDAV / WebDAV，冲突时保留本地与远端副本。',
      style: TextStyle(fontSize: 12, color: c.textSub, height: 1.4),
    );
    if (mobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [desc, const SizedBox(height: 10), buttons],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('同步中心', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 4),
            desc,
          ]),
        ),
        const SizedBox(width: 12),
        buttons,
      ],
    );
  }
}

/// v0.0.8：Android 系统账号同步卡片（账号「神奇日程」+ 联系人/日历双向 + 只读导入其他日历）。
class _SystemAccountCard extends ConsumerStatefulWidget {
  final ScheduleColors c;
  final bool mobile;
  final Map<String, Object?>? account;
  final Map<String, String> settings;
  const _SystemAccountCard({
    required this.c,
    required this.mobile,
    required this.account,
    required this.settings,
  });

  @override
  ConsumerState<_SystemAccountCard> createState() => _SystemAccountCardState();
}

class _SystemAccountCardState extends ConsumerState<_SystemAccountCard> {
  SystemAccountStatus? _status;
  bool _busy = false;

  bool get _enabled => widget.account != null;
  bool _on(String key) => (widget.settings[key] ?? '1') != '0';

  /// v0.0.9：账号已接入但系统侧关键状态异常（标签/日历名称、同步开关或自动同步）时提示修复。
  bool get _needsRepair {
    final st = _status;
    if (st == null || !st.accountExists) return false;
    final cal = st.calendarDisplayName?.trim();
    return !st.contactsSyncable ||
        !st.calendarSyncable ||
        !st.autoSync ||
        cal == null ||
        cal.isEmpty ||
        cal != '神奇日程';
  }

  Future<void> _openRepair() async {
    await showSystemAccountRepairDialog(context);
    if (!mounted) return;
    await _loadStatus();
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    try {
      final st = await ref.read(systemAccountSyncProvider).status();
      if (mounted) setState(() => _status = st);
    } catch (_) {}
  }

  Future<void> _run(Future<String> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    String msg;
    try {
      msg = await action();
    } catch (e) {
      msg = '操作失败：$e';
    }
    if (!mounted) return;
    await _loadStatus();
    if (!mounted) return;
    setState(() => _busy = false);
    if (msg.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  Future<void> _enable() async {
    final contactsOk = await NativeContactsBridge.instance.requestPermission();
    final calOk = await NativeCalendarBridge.instance.requestPermission();
    if (!mounted) return;
    if (!contactsOk || !calOk) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('需要授予系统通讯录与系统日历读写权限，才能接入「神奇日程」系统账号')));
      return;
    }
    await _run(() async {
      final r = await ref.read(syncControllerProvider.notifier).enableSystemAccount(
            contacts: _on('system_account_contacts_enabled'),
            calendar: _on('system_account_calendar_enabled'),
            importOther: _on('system_account_import_other'),
          );
      return r.toString();
    });
  }

  Future<void> _syncNow() async {
    await _run(() async {
      final r = await ref.read(syncControllerProvider.notifier).syncSystemAccount();
      return r.toString();
    });
  }

  Future<void> _remove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final dc = colorsOf(ctx);
        return AlertDialog(
          title: const Text('移除系统账号「神奇日程」？'),
          content: SizedBox(
            width: 400,
            child: Text(
              '将从系统设置中移除「神奇日程」账号及其在系统通讯录/系统日历中的数据；本应用内的联系人与日程数据保留，不影响已有同步源。',
              style: TextStyle(fontSize: 12, color: dc.text, height: 1.5),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(
              key: const Key('system-account-remove-confirm'),
              style: FilledButton.styleFrom(backgroundColor: dc.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('移除账号'),
            ),
          ],
        );
      },
    );
    if (ok != true) return;
    await _run(() async {
      await ref.read(syncControllerProvider.notifier).removeSystemAccount();
      return '已移除系统账号「神奇日程」';
    });
  }

  Future<void> _importOther() async {
    await _run(() async {
      final n = await ref.read(syncControllerProvider.notifier).importOtherAccountContacts();
      return n == 0 ? '没有发现其他账号的新联系人' : '已从系统其他账号导入 $n 位联系人';
    });
  }

  Future<void> _toggleSetting(String key, bool value, String? accountName) async {
    await ref.read(itemActionsProvider).updateSetting(key, value ? '1' : '0');
    if (!mounted) return;
    setState(() {});
    if (value && _enabled) {
      unawaited(_syncNow());
    } else if (value && accountName != null) {
      await _loadStatus();
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    // v0.0.9：系统侧数据在后台/同步总线完成后刷新数量与诊断，不再停留在首次打开时的快照
    ref.listen<int>(syncRevisionProvider, (prev, next) {
      if (prev != next) _loadStatus();
    });
    ref.listen<SyncState>(syncControllerProvider, (prev, next) {
      if (prev?.lastRun != next.lastRun) _loadStatus();
    });
    final c = widget.c;
    final mobile = widget.mobile;
    final st = _status;
    final exists = st?.accountExists ?? _enabled;
    final cs = exists;
    final container = Container(
      key: const Key('system-account-card'),
      padding: EdgeInsets.all(mobile ? 14 : 16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: mobile ? 34 : 40,
                height: mobile ? 34 : 40,
                decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(9)),
                child: Icon(Icons.account_circle_outlined, size: 20, color: c.primary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('系统账号同步',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
                  const SizedBox(height: 2),
                  Text(
                    exists
                        ? '账号「${st?.accountName ?? kSystemAccountName}」· 系统日历「${st?.calendarDisplayName?.trim().isNotEmpty == true ? st!.calendarDisplayName!.trim() : '神奇日程'}」'
                        : '未接入系统账号：联系人/日程仅保存在本应用，系统通讯录与日历不会自动同步',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: exists ? c.success : c.textSub),
                  ),
                ]),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: exists
                      ? (_needsRepair ? c.warning.withValues(alpha: 0.14) : c.success.withValues(alpha: 0.12))
                      : c.surfaceAlt,
                  borderRadius: BorderRadius.circular(100),
                ),
                child: Text(exists ? (_needsRepair ? '需修复' : '已接入并修复') : '未接入',
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: exists ? (_needsRepair ? c.warning : c.success) : c.textSub)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '在系统通讯录/日历中直接编辑「神奇日程」账号下的内容，会实时回写本应用；在本应用修改联系人或日程，会实时写入系统账号，不再需要手动同步。系统其他账号的日历会只读导入到「系统日历（仅导入）」。',
            style: TextStyle(fontSize: 11, color: c.textSub, height: 1.5),
          ),
          if (exists && st != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                _MetricTile(c: c, value: '${st.contactsCount} 位', label: '联系人'),
                const SizedBox(width: 6),
                _MetricTile(c: c, value: '${st.eventsCount} 个', label: '系统日历事件'),
                const SizedBox(width: 6),
                _MetricTile(
                  c: c,
                  value: formatLastSyncTime(widget.account?['last_sync_at'] as int?),
                  label: '上次成功同步',
                  valueColor: c.success,
                ),
              ],
            ),
          ],
          if (exists && _needsRepair) ...[
            const SizedBox(height: 10),
            Container(
              key: const Key('system-account-repair-banner'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text('系统账号或日历名称显示异常，可一键修复（不影响本地数据）',
                        style: TextStyle(fontSize: 10, color: c.warning, height: 1.45)),
                  ),
                  const SizedBox(width: 8),
                  _OutlinedAction(
                    c: c,
                    key: const Key('system-account-repair-banner-btn'),
                    icon: Icons.build_outlined,
                    label: '修复账号',
                    onTap: _busy ? null : _openRepair,
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          _SwitchRow(
            c: c,
            title: '联系人同步（双向）',
            subtitle: '系统通讯录里「神奇日程」账号下的联系人实时互通',
            value: _on('system_account_contacts_enabled'),
            onChanged: (v) => _toggleSetting('system_account_contacts_enabled', v, st?.accountName),
            switchKey: const Key('system-account-contacts-switch'),
          ),
          _SwitchRow(
            c: c,
            title: '日历同步（双向）',
            subtitle: '「神奇日程」系统日历中的事件与本地日程实时互通',
            value: _on('system_account_calendar_enabled'),
            onChanged: (v) => _toggleSetting('system_account_calendar_enabled', v, st?.accountName),
            switchKey: const Key('system-account-calendar-switch'),
          ),
          _SwitchRow(
            c: c,
            title: '导入系统其他日历（只读）',
            subtitle: '小米账号等其他日历中的事件只读导入，不参与回写',
            value: _on('system_account_import_other'),
            onChanged: (v) => _toggleSetting('system_account_import_other', v, st?.accountName),
            switchKey: const Key('system-account-import-switch'),
          ),
          if ((widget.account?['last_error'] as String?)?.isNotEmpty == true) ...[
            const SizedBox(height: 4),
            Text('上次失败：${widget.account!['last_error']}',
                style: TextStyle(fontSize: 10, color: c.danger)),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!exists)
                _PrimaryAction(
                  c: c,
                  key: const Key('system-account-enable'),
                  icon: Icons.link,
                  label: _busy ? '正在接入…' : '接入系统账号并同步',
                  onTap: _busy ? null : _enable,
                )
              else ...[
                _PrimaryAction(
                  c: c,
                  key: const Key('system-account-sync'),
                  icon: _busy ? Icons.hourglass_top : Icons.sync,
                  label: _busy ? '同步中…' : '立即同步',
                  onTap: _busy ? null : _syncNow,
                ),
                _OutlinedAction(
                  c: c,
                  key: const Key('system-account-repair'),
                  icon: Icons.build_outlined,
                  label: '修复账号',
                  onTap: _busy ? null : _openRepair,
                ),
                _OutlinedAction(
                  c: c,
                  key: const Key('system-account-remove'),
                  icon: Icons.link_off,
                  label: '移除账号',
                  color: c.danger,
                  onTap: _busy ? null : _remove,
                ),
                _OutlinedAction(
                  c: c,
                  icon: Icons.settings_outlined,
                  label: '打开系统设置',
                  onTap: () => ref.read(syncControllerProvider.notifier).openSystemAccountSettings(),
                ),
                _OutlinedAction(
                  c: c,
                  key: const Key('system-account-import-others'),
                  icon: Icons.person_search_outlined,
                  label: '导入其他账号联系人',
                  onTap: _busy ? null : _importOther,
                ),
              ],
            ],
          ),
        ],
      ),
    );
    return cs ? container : container;
  }
}

class _MetricTile extends StatelessWidget {
  final ScheduleColors c;
  final String value;
  final String label;
  final Color? valueColor;
  const _MetricTile({required this.c, required this.value, required this.label, this.valueColor});

  @override
  Widget build(BuildContext context) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(8)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700, color: valueColor ?? c.text)),
              const SizedBox(height: 2),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: c.textSub)),
            ],
          ),
        ),
      );
}

class _SwitchRow extends StatelessWidget {
  final ScheduleColors c;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Key? switchKey;
  const _SwitchRow({
    required this.c,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.switchKey,
  });

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                const SizedBox(height: 1),
                Text(subtitle, style: TextStyle(fontSize: 10, color: c.textSub, height: 1.35)),
              ]),
            ),
            const SizedBox(width: 8),
            Switch(key: switchKey, value: value, onChanged: onChanged),
          ],
        ),
      );
}

class _PrimaryAction extends StatelessWidget {
  final ScheduleColors c;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const _PrimaryAction({super.key, required this.c, required this.icon, required this.label, this.onTap});

  @override
  Widget build(BuildContext context) => FilledButton.icon(
        onPressed: onTap,
        icon: Icon(icon, size: 16),
        label: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
      );
}

class _OutlinedAction extends StatelessWidget {
  final ScheduleColors c;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color? color;
  const _OutlinedAction({
    super.key,
    required this.c,
    required this.icon,
    required this.label,
    this.onTap,
    this.color,
  });

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
        onPressed: onTap,
        icon: Icon(icon, size: 16, color: color),
        label: Text(label,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color ?? c.text)),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          foregroundColor: color ?? c.text,
          side: BorderSide(color: c.divider),
        ),
      );
}

class _TonalAction extends StatelessWidget {
  final ScheduleColors c;
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _TonalAction({required this.c, required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) => FilledButton.tonalIcon(
        onPressed: onTap,
        icon: Icon(icon, size: 18),
        label: Text(label),
      );
}

class _SyncTipsCard extends StatelessWidget {
  final ScheduleColors c;
  final bool androidAccount;
  const _SyncTipsCard({required this.c, required this.androidAccount});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Synology Calendar / Contacts 适配要点',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
          const SizedBox(height: 8),
          for (final tip in [
            ...SyncEngine.synologyHelp,
            ...SyncEngine.synologyCardDavHelp,
            if (androidAccount) '系统账号同步：在系统设置中允许「自启动 / 后台运行 / 无限制省电」，后台实时同步更稳定',
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.check_circle_outline, size: 14, color: c.success),
                const SizedBox(width: 8),
                Expanded(child: Text(tip, style: TextStyle(fontSize: 11, color: c.textSub))),
              ]),
            ),
        ]),
      );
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
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('已启用「$name」，正在同步该通讯录')));
  } else if (!enabled) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('已停用「$name」：不再同步，也不会显示在联系人中')));
  }
}

class _AccountCard extends StatelessWidget {
  final Map<String, Object?> account;
  final List<Map<String, Object?>> books;
  final ScheduleColors c;
  final bool mobile;
  final bool syncing;
  final VoidCallback onSync;
  final VoidCallback onRename;
  final VoidCallback onQr;
  final void Function(Map<String, Object?> book, bool enabled) onToggleBook;
  final VoidCallback onDelete;
  const _AccountCard({
    super.key,
    required this.account,
    required this.books,
    required this.c,
    required this.mobile,
    required this.syncing,
    required this.onSync,
    required this.onRename,
    required this.onQr,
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
                  Wrap(
                    spacing: 6,
                    runSpacing: 3,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(account['display_name'] as String? ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration:
                            BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(4)),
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
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10, color: c.danger)),
                    ),
                ]),
              ),
              if (mobile) ...[
                IconButton(
                  onPressed: syncing ? null : onSync,
                  tooltip: '立即同步',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.sync, color: syncing ? c.textSub : c.primary),
                ),
                PopupMenuButton<String>(
                  key: Key('account-more-${account['id']}'),
                  tooltip: '更多操作',
                  icon: Icon(Icons.more_vert, color: c.textSub),
                  onSelected: (v) {
                    switch (v) {
                      case 'qr':
                        onQr();
                      case 'rename':
                        onRename();
                      case 'sync':
                        if (!syncing) onSync();
                      case 'delete':
                        onDelete();
                    }
                  },
                  itemBuilder: (_) => [
                    if (protocol != 'native')
                      const PopupMenuItem(
                          value: 'qr', child: Text('二维码与分享', style: TextStyle(fontSize: 13))),
                    const PopupMenuItem(
                        value: 'rename', child: Text('编辑名称', style: TextStyle(fontSize: 13))),
                    const PopupMenuItem(
                        value: 'sync', child: Text('立即同步', style: TextStyle(fontSize: 13))),
                    PopupMenuItem(
                        value: 'delete',
                        child: Text('移除同步源', style: TextStyle(fontSize: 13, color: c.danger))),
                  ],
                ),
              ] else ...[
                if (protocol != 'native')
                  IconButton(
                    key: Key('account-qr-${account['id']}'),
                    onPressed: onQr,
                    tooltip: '二维码与分享',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.qr_code_2, size: 19, color: c.textSub),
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
            ],
          ),
          if (protocol == 'carddav') ...[
            Divider(height: 22, color: c.divider),
            if (mobile)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(Icons.library_books_outlined, size: 15, color: c.primary),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text('同步的通讯录 ($enabledBooks/${books.length})',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w700, color: c.text)),
                    ),
                  ]),
                  const SizedBox(height: 2),
                  Text('关闭后不同步、不显示',
                      style: TextStyle(fontSize: 10, color: c.textSub)),
                ],
              )
            else
              Row(
                children: [
                  Icon(Icons.library_books_outlined, size: 15, color: c.primary),
                  const SizedBox(width: 6),
                  Text('同步的通讯录 ($enabledBooks/${books.length})',
                      style:
                          TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.text)),
                  const Spacer(),
                  Text('关闭后不同步、不显示', style: TextStyle(fontSize: 10, color: c.textSub)),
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
                                          fontSize: 9, color: readOnly ? c.warning : c.textSub),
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
                                    fontSize: 10, color: enabled ? c.success : c.textSub),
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
  SyncSourceShare? imported;
  var importError = '';
  var importing = false;
  final c = colorsOf(context);

  final ok = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
              builder: (ctx, setState) {
            void applyShare(SyncSourceShare s) {
              setState(() {
                imported = s;
                importError = '';
                importing = false;
                nameCtrl.text = s.displayName;
                hostCtrl.text = s.baseUrl;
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

            final effectiveProtocol = isNative
                ? 'native'
                : (imported?.protocol ??
                    (isWebDav ? 'webdav' : (isCardDav ? 'carddav' : 'caldav')));
            final effectiveCardDav = effectiveProtocol == 'carddav';
            final effectiveSynology = imported != null
                ? imported!.provider == 'synology'
                : (isSynology || isCardDav);
            return AlertDialog(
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
                    if (!isNative) ...[
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: c.bg,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: imported != null ? c.primary.withValues(alpha: 0.5) : c.divider),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.qr_code_2, size: 16, color: c.primary),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    imported == null
                                        ? '快速导入同步源（扫码 / 上传二维码 / 粘贴加密字符串）'
                                        : '已导入：${imported!.protocolLabel} · ${imported!.displayName}',
                                    style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: imported == null ? c.textSub : c.primary),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                OutlinedButton.icon(
                                  key: const Key('sync-import-string'),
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
                                OutlinedButton.icon(
                                  key: const Key('sync-import-scan'),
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
                                  key: const Key('sync-import-upload'),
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
                                child: Text(importError, style: TextStyle(fontSize: 11, color: c.danger)),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    TextField(
                        key: const Key('sync-add-name'),
                        controller: nameCtrl,
                        decoration: const InputDecoration(labelText: '显示名称')),
                    const SizedBox(height: 10),
                    if (!isNative) ...[
                      TextField(
                          key: const Key('sync-add-host'),
                          controller: hostCtrl,
                          decoration: InputDecoration(
                              labelText: effectiveCardDav
                                  ? 'CardDAV 地址簿 URL'
                                  : effectiveSynology
                                      ? 'NAS 地址或完整 CalDAV URL'
                                      : '服务器 URL',
                              hintText: effectiveCardDav
                                  ? 'https://nas.example.com:5001/carddav/用户/地址簿ID/'
                                  : effectiveSynology
                                      ? 'https://nas.example.com:5001/caldav/'
                                      : 'https://...')),
                      const SizedBox(height: 10),
                      TextField(
                          key: const Key('sync-add-user'),
                          controller: userCtrl,
                          decoration: const InputDecoration(labelText: '用户名（建议 ASCII）')),
                      const SizedBox(height: 10),
                      TextField(
                          key: const Key('sync-add-pass'),
                          controller: passCtrl,
                          obscureText: true,
                          decoration: const InputDecoration(labelText: '密码 / 应用专用密码')),
                      if (effectiveSynology) ...[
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
                            effectiveCardDav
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
                FilledButton(
                    key: const Key('sync-add-save'),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('保存并同步')),
              ],
            );
          }));
  if (ok != true) return;
  final id = const Uuid().v4();
  final protocol = isNative ? 'native' : (imported?.protocol ?? (isWebDav ? 'webdav' : isCardDav ? 'carddav' : 'caldav'));
  final provider = isNative ? 'native' : (imported?.provider ?? ((isSynology || isCardDav) ? 'synology' : 'generic'));
  final baseUrl = isNative ? '' : hostCtrl.text.trim();
  final url = baseUrl.isEmpty && protocol == 'caldav' && provider == 'synology' && userCtrl.text.isNotEmpty
      ? SyncEngine.guessSynologyCalDav(hostCtrl.text, userCtrl.text)
      : baseUrl;
  final account = <String, Object?>{
    'id': id,
    'protocol': protocol,
    'provider': provider,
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

/// v0.0.9：三方同步总线说明卡（系统账号 / 本应用 SQLite / 远程服务）。
class _SyncBusCard extends StatelessWidget {
  final ScheduleColors c;
  final bool mobile;
  final bool androidAccount;
  final List<Map<String, Object?>> accounts;
  final SyncState sync;
  const _SyncBusCard({
    required this.c,
    required this.mobile,
    required this.androidAccount,
    required this.accounts,
    required this.sync,
  });

  @override
  Widget build(BuildContext context) {
    final sysOn = androidAccount &&
        accounts.any((a) => a['protocol'] == 'native' && (a['enabled'] as int? ?? 1) == 1);
    final remoteCount = accounts
        .where((a) => a['protocol'] != 'native' && (a['enabled'] as int? ?? 1) == 1)
        .length;
    final remoteColor = c.calendarColors.length > 4 ? c.calendarColors[4] : c.primary;
    final bullets = <String>[
      sysOn
          ? '系统侧改动：2 秒内回写应用，并继续推送到远程服务'
          : '接入系统账号后：系统侧联系人/日历改动自动回写应用并推送到远程服务',
      remoteCount > 0
          ? '远程改动：自动拉取后写入应用，并回写系统账号'
          : '添加远程同步源后：远端改动自动拉取并回写系统账号',
      '应用内改动：立即写入系统账号与远程服务',
    ];
    return Container(
      key: const Key('sync-bus-card'),
      padding: EdgeInsets.all(mobile ? 14 : 16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('三方同步总线',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
              const Spacer(),
              Text(
                sync.running
                    ? '同步中…'
                    : (sysOn && remoteCount > 0 ? '自动 · 实时推送' : '自动 · 等待接入'),
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.primary),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '系统、应用、远程服务以本地 SQLite 为中转：任意一端修改都会自动收敛到另外两端。',
            style: TextStyle(fontSize: 11, color: c.textSub, height: 1.45),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _BusNode(
                  c: c,
                  title: '系统账号',
                  subtitle: sysOn ? '通讯录 · 日历' : '未接入',
                  color: c.success,
                  bg: c.success.withValues(alpha: 0.12),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _BusNode(
                  c: c,
                  title: '本应用',
                  subtitle: 'SQLite 事实源',
                  color: c.primary,
                  bg: c.primary.withValues(alpha: 0.12),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _BusNode(
                  c: c,
                  title: '远程服务',
                  subtitle: remoteCount > 0 ? '已连接 $remoteCount 个' : '未配置',
                  color: remoteColor,
                  bg: remoteColor.withValues(alpha: 0.12),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(8)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final b in bullets)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(color: c.primary, shape: BoxShape.circle),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(b,
                              style: TextStyle(fontSize: 10, color: c.textSub, height: 1.45)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '一致性规则：按修改时间最新者生效；双方同时修改时保留冲突副本，不静默覆盖；拉取异常时不会传播删除。',
            style: TextStyle(fontSize: 10, color: c.textSub, height: 1.45),
          ),
        ],
      ),
    );
  }
}

class _BusNode extends StatelessWidget {
  final ScheduleColors c;
  final String title;
  final String subtitle;
  final Color color;
  final Color bg;
  const _BusNode({
    required this.c,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.bg,
  });

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
        child: Column(
          children: [
            Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
            const SizedBox(height: 3),
            Text(subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 9, color: c.textSub)),
          ],
        ),
      );
}

/// v0.0.9：后台自动同步说明卡（关闭应用仍生效 / 前台实时 / 恢复刷新 + 周期说明）。
class _BackgroundSyncCard extends StatelessWidget {
  final ScheduleColors c;
  final bool mobile;
  final Map<String, String> settings;
  const _BackgroundSyncCard({required this.c, required this.mobile, required this.settings});

  @override
  Widget build(BuildContext context) {
    final autoSync = (settings['auto_sync_enabled'] ?? '1') != '0';
    final realtime = settings['sync_mode'] != 'scheduled';
    final interval = int.tryParse(settings['sync_interval_minutes'] ?? '15') ?? 15;
    final intervalText = interval >= 60 && interval % 60 == 0 ? '${interval ~/ 60} 小时' : '$interval 分钟';
    final rows = <(String, String, bool)>[
      ('关闭应用后仍自动同步', '系统变更由 SyncAdapter 唤醒无界面引擎；周期同步由后台任务执行，无需打开应用', autoSync),
      ('应用在前台时实时推送', '本地修改 300ms 防抖后立即写入系统账号与远程服务', realtime),
      ('应用恢复时刷新数据', '从后台回来先刷新界面，再按需补一次同步（20 秒节流）', true),
    ];
    return Container(
      key: const Key('background-sync-card'),
      padding: EdgeInsets.all(mobile ? 14 : 16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('后台自动同步',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: autoSync ? c.success.withValues(alpha: 0.12) : c.surfaceAlt,
                  borderRadius: BorderRadius.circular(100),
                ),
                child: Text(autoSync ? '已开启' : '已关闭',
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: autoSync ? c.success : c.textSub)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final r in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(r.$3 ? Icons.check_circle_outline : Icons.remove_circle_outline,
                      size: 15, color: r.$3 ? c.success : c.textSub),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(r.$1,
                            style: TextStyle(
                                fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                        const SizedBox(height: 2),
                        Text(r.$2,
                            style: TextStyle(fontSize: 10, color: c.textSub, height: 1.45)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(8)),
            child: Text(
              autoSync
                  ? '后台周期：每 15 分钟（受系统最小周期限制）；前台按设置间隔（当前 $intervalText，范围 1–1440 分钟）'
                  : '自动同步已关闭：仅手动同步时才会更新系统账号与远程服务',
              style: TextStyle(fontSize: 10, color: c.textSub, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

class _SyncPolicyCard extends ConsumerWidget {
  final ScheduleColors c;
  final Map<String, String> settings;
  final bool mobile;
  const _SyncPolicyCard({required this.c, required this.settings, required this.mobile});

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
    final intervalTitle = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('自动同步间隔（定时 / 轮询）',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
        Text('应用隐藏到托盘或后台服务运行时同样生效',
            style: TextStyle(fontSize: 10, color: c.textSub)),
      ],
    );
    final intervalDropdown = DropdownButton<int>(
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
    );
    return Container(
      padding: EdgeInsets.all(mobile ? 14 : 16),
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
          SizedBox(
            width: mobile ? double.infinity : null,
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              expandedInsets: mobile ? EdgeInsets.zero : null,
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
          if (mobile) ...[
            intervalTitle,
            const SizedBox(height: 6),
            Align(alignment: Alignment.centerLeft, child: intervalDropdown),
          ] else
            Row(
              children: [
                Expanded(child: intervalTitle),
                intervalDropdown,
              ],
            ),
        ],
      ),
    );
  }
}

class _SystemContactsCard extends ConsumerStatefulWidget {
  final ScheduleColors c;
  final bool mobile;
  const _SystemContactsCard({required this.c, required this.mobile});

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
    final info = Column(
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
    );
    final button = FilledButton.tonalIcon(
      onPressed: supported && !_busy ? _sync : null,
      icon: _busy
          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.sync_alt, size: 18),
      label: Text(_busy ? '同步中…' : '同步系统通讯录'),
    );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.divider)),
      child: widget.mobile
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Icon(Icons.contacts_outlined, size: 20, color: c.primary),
                  const SizedBox(width: 10),
                  Expanded(child: info),
                ]),
                const SizedBox(height: 10),
                Align(alignment: Alignment.centerLeft, child: button),
              ],
            )
          : Row(
              children: [
                Icon(Icons.contacts_outlined, size: 20, color: c.primary),
                const SizedBox(width: 10),
                Expanded(child: info),
                const SizedBox(width: 10),
                button,
              ],
            ),
    );
  }
}
