import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/system_account.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';

/// v0.0.9：系统账号修复与诊断页（移动端全屏 / 桌面弹窗）。
/// 说明 MIUI 账号与同步不可见 / 名称显示 null 的原因，并一键执行幂等修复：
/// 账号标签资源化后的系统刷新、系统日历名称/可见性修复、同步开关与周期下发。
Future<void> showSystemAccountRepairDialog(BuildContext context) async {
  final wide = MediaQuery.sizeOf(context).width >= 600;
  if (wide) {
    await showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 480, maxHeight: 640),
          child: _RepairPanel(inDialog: true),
        ),
      ),
    );
  } else {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => const _RepairPage(),
    ));
  }
}

class _RepairPage extends StatelessWidget {
  const _RepairPage();

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return Scaffold(
      key: const Key('account-repair-page'),
      backgroundColor: c.bg,
      appBar: AppBar(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        title: Text('系统账号修复',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
      ),
      body: const SafeArea(child: _RepairPanel(inDialog: false)),
    );
  }
}

class _RepairPanel extends ConsumerStatefulWidget {
  final bool inDialog;
  const _RepairPanel({required this.inDialog});

  @override
  ConsumerState<_RepairPanel> createState() => _RepairPanelState();
}

class _RepairPanelState extends ConsumerState<_RepairPanel> {
  SystemAccountStatus? _status;
  bool _busy = false;
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final st = await ref.read(systemAccountSyncProvider).status();
      if (mounted) setState(() => _status = st);
    } catch (_) {}
  }

  Future<void> _repair() async {
    if (_busy) return;
    setState(() => _busy = true);
    String message;
    try {
      final st = await ref.read(syncControllerProvider.notifier).repairSystemAccount();
      if (mounted) setState(() => _status = st);
      message = st.accountExists
          ? '已修复系统账号、日历与通讯录显示设置。请重新打开 系统设置 → 账号与同步 / 通讯录 → 分账号显示 查看；如仍不可见，请在系统设置中允许自启动与后台运行。'
          : '尚未接入系统账号，请先在同步中心接入。';
    } catch (e) {
      message = '修复失败：$e';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  /// v0.3.3：刷新系统通讯录中其他账号（小米账号、Google、本机等，排除「神奇通讯录」）的
  /// 分账号缓存；仅写入对应系统账号通讯录，不同步远程。
  Future<void> _importOther() async {
    if (_importing) return;
    setState(() => _importing = true);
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
    setState(() => _importing = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final st = _status;
    final calName = st?.calendarDisplayName;
    final exists = st?.accountExists ?? false;
    final diagnostics = <(String, String, bool)>[
      ('日历账号', exists ? (st?.accountName ?? kSystemAccountName) : '未接入', exists),
      (
        '通讯录账号',
        (st?.contactsAccountExists ?? false)
            ? (st?.contactsAccountName ?? kContactsAccountName)
            : '未创建',
        st?.contactsAccountExists ?? false,
      ),
      (
        '通讯录权限',
        (st?.contactsPermission ?? false) ? '已授权' : '未授权 · 联系人同步已跳过',
        st?.contactsPermission ?? false,
      ),
      (
        '分账号显示',
        (st?.contactsSettingsVisible ?? false) && (st?.contactsGroupVisible ?? false)
            ? '已开启 · 神奇通讯录可见（含可见分组）'
            : '未写入显示设置/可见分组 · 点击「立即修复账号」',
        (st?.contactsSettingsVisible ?? false) && (st?.contactsGroupVisible ?? false),
      ),
      (
        '系统日历',
        exists
            ? (calName != null && calName.trim().isNotEmpty && calName.trim() == '神奇日程'
                ? '$calName · 可见 · 同步开启'
                : '${calName ?? '名称缺失'} · 需要修复')
            : '未创建',
        exists && calName != null && calName.trim() == '神奇日程'
      ),
      ('联系人同步', (st?.contactsSyncable ?? false) ? '已开启 · 双向' : '未开启', st?.contactsSyncable ?? false),
      ('日历同步', (st?.calendarSyncable ?? false) ? '已开启 · 双向' : '未开启', st?.calendarSyncable ?? false),
      ('后台自动同步', (st?.autoSync ?? false) ? '系统账号已开启' : '未开启', st?.autoSync ?? false),
    ];

    final content = ListView(
      shrinkWrap: widget.inDialog,
      padding: EdgeInsets.all(widget.inDialog ? 16 : 16),
      children: [
        _card(
          c,
          children: [
            Text('为什么小米系统里看不到账号？',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 8),
            Text(
              'v0.0.8 的账号认证器使用了字面量标签，Android 无法解析账号名称，导致「账号与同步」不显示账号、联系人分账号与日历名称显示为 null。v0.0.9 已改为字符串资源，并对旧安装自动修复。',
              style: TextStyle(fontSize: 11, color: c.textSub, height: 1.55),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _card(
          c,
          key: const Key('account-repair-diagnostics'),
          children: [
            Text('当前诊断', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 4),
            for (final d in diagnostics)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    SizedBox(
                      width: 78,
                      child: Text(d.$1, style: TextStyle(fontSize: 11, color: c.textSub)),
                    ),
                    Expanded(
                      child: Text(d.$2,
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.text)),
                    ),
                    Icon(d.$3 ? Icons.check_circle_outline : Icons.error_outline,
                        size: 15, color: d.$3 ? c.success : c.warning),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        _card(
          c,
          children: [
            Text('修复步骤（自动执行，可手动重试）',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 8),
            for (final s in const [
              ('1', '以字符串资源注册「神奇日程」（日历）与「神奇通讯录」（联系人）账号名称与图标'),
              ('2', '校验并修复系统日历「神奇日程」名称、可见性与同步开关'),
              ('3', '写入「神奇通讯录」显示设置（UNGROUPED_VISIBLE / 取消隐藏）与可见默认分组，下发自动同步与周期'),
              ('4', '若仍受系统限制，前往自启动 / 后台运行 / 省电白名单'),
            ])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 18,
                      height: 18,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: c.primary, shape: BoxShape.circle),
                      child: Text(s.$1,
                          style: TextStyle(
                              fontSize: 10, fontWeight: FontWeight.w700, color: c.onPrimary)),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(s.$2,
                          style: TextStyle(fontSize: 11, color: c.text, height: 1.5)),
                    ),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: FilledButton(
                key: const Key('account-repair-run'),
                onPressed: _busy ? null : _repair,
                style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                child: Text(_busy ? '正在修复…' : '立即修复账号'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                onPressed: () => ref.read(syncControllerProvider.notifier).openSystemAccountSettings(),
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)),
                child: const Text('打开系统设置'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('system-account-import-others'),
          onPressed: _importing ? null : _importOther,
          style: OutlinedButton.styleFrom(minimumSize: const Size(double.infinity, 40)),
          icon: _importing
              ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.group_add_outlined, size: 17),
          label: Text(_importing ? '正在导入…' : '导入其他账号联系人'),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: c.warning.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            '说明：本应用不接管小米账号等第三方账号自带的同步；「导入其他账号联系人」按系统分账号把其他账号联系人作为系统通讯录缓存（排除「神奇通讯录」防死循环），'
            '可在应用中增删改查并写回原系统账号，如需推送到远程请手动「复制到远程通讯录」。其他系统日历只读导入到「系统日历（仅导入）」。',
            style: TextStyle(fontSize: 10, color: c.warning, height: 1.5),
          ),
        ),
      ],
    );

    return content;
  }

  Widget _card(ScheduleColors c, {Key? key, required List<Widget> children}) => Container(
        key: key,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.divider),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );
}
