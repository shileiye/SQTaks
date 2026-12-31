import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/models/contact_type_mapping.dart';
import '../../core/notifications/notification_service.dart';
import '../../core/platform/desktop_integration.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/update/app_version.dart';
import '../../core/update/update_controller.dart';
import '../../core/navigation/navigation_provider.dart';
import '../../shared/widgets/sq.dart';
import '../contacts/contact_type_mapping_dialog.dart';
import 'update_dialog.dart';
import 'update_section.dart';

/// 设置页（更多 › 设置）：按重要性与使用频次分六组，左侧分组导航 + 右侧内容。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  String _hexInput = '';

  static const _groups = <(String, String, IconData)>[
    ('sync', '同步与后台', Icons.sync_rounded),
    ('appearance', '外观与主题', Icons.palette_outlined),
    ('notify', '通知与提醒', Icons.notifications_outlined),
    ('fields', '字段映射', Icons.rule_rounded),
    ('desktop', '桌面与开机', Icons.desktop_windows_outlined),
    ('about', '关于与更新', Icons.system_update_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    final group = ref.watch(settingsGroupProvider);
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final update = ref.watch(updateControllerProvider);
    final info = ref.watch(appInfoProvider).value;
    final versionLabel = info?.versionLabel ?? 'v$kAppFallbackVersion';
    final hasUpdate = update.phase == UpdatePhase.available ||
        update.phase == UpdatePhase.readyToInstall;
    final seed = settings['theme_seed'] ??
        (settings['theme_id'] != null ? ScheduleColors.legacySeed(settings['theme_id']!) : '#2E7D6B');

    Future<void> set(String key, String value) async {
      await AppDatabase.instance.setSetting(key, value);
      ref.invalidate(settingsProvider);
    }

    final nav = _groups
        .map((g) => Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: InkWell(
                onTap: () => ref.read(settingsGroupProvider.notifier).state = g.$1,
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: group == g.$1 ? c.tint : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(children: [
                    Icon(g.$3, size: 17, color: group == g.$1 ? c.primary : c.textSub),
                    const SizedBox(width: 9),
                    Expanded(child: Text(g.$2, style: TextStyle(
                        fontSize: 13, fontWeight: group == g.$1 ? FontWeight.w700 : FontWeight.w500,
                        color: group == g.$1 ? c.primary : c.text))),
                    if (g.$1 == 'about' && hasUpdate) SqBadge(1, color: c.gold),
                  ]),
                ),
              ),
            ))
        .toList();

    final body = switch (group) {
      'sync' => _syncGroup(c, settings, set),
      'appearance' => _appearanceGroup(c, settings, seed, set),
      'notify' => _notifyGroup(c, settings, set),
      'fields' => _fieldsGroup(c),
      'desktop' => _desktopGroup(c, settings, set),
      _ => _aboutGroup(c, versionLabel, seed, set),
    };

    if (!wide) {
      return Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final g in _groups)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(g.$2, style: TextStyle(fontSize: 12, color: group == g.$1 ? c.onPrimary : c.textSub)),
                      selected: group == g.$1,
                      showCheckmark: false,
                      labelPadding: const EdgeInsets.symmetric(horizontal: 10),
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => ref.read(settingsGroupProvider.notifier).state = g.$1,
                      backgroundColor: c.surfaceAlt,
                      selectedColor: c.primary,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99)),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Expanded(child: body),
      ]);
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 0, 0, 0),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 190, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: nav)),
        Expanded(child: body),
      ]),
    );
  }

  // ---------- 分组：同步与后台 ----------
  Widget _syncGroup(ScheduleColors c, Map<String, String> settings,
      Future<void> Function(String, String) set) {
    final auto = (settings['auto_sync_enabled'] ?? '1') != '0';
    final interval = int.tryParse(settings['sync_interval_minutes'] ?? '15') ?? 15;
    final mode = settings['sync_mode'] ?? 'realtime';
    final bgOn = (settings['background_service_enabled'] ?? '1') != '0';
    return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
      SqSectionTitle('实时同步', icon: Icons.bolt_rounded),
      SqCard(child: _switchTile(
        c,
        title: '实时同步',
        desc: '本地修改后立即推送到远端，远端变化自动拉回',
        value: mode != 'scheduled',
        onChanged: (v) => set('sync_mode', v ? 'realtime' : 'scheduled'),
      )),
      const SizedBox(height: 14),
      SqSectionTitle('定时同步', icon: Icons.schedule_rounded),
      SqCard(child: Column(children: [
        _switchTile(c,
            title: '自动定时同步',
            desc: '按固定间隔在后台同步全部来源（免打开应用）',
            value: auto,
            onChanged: (v) => set('auto_sync_enabled', v ? '1' : '0')),
        Divider(color: c.divider, height: 1),
        ListTile(
          dense: true,
          title: Text('同步间隔', style: TextStyle(fontSize: 13.5, color: c.text)),
          subtitle: Text('每 $interval 分钟一次', style: TextStyle(fontSize: 12, color: c.textFaint)),
          trailing: SizedBox(
            width: 130,
            child: DropdownButtonFormField<String>(
              initialValue: '$interval',
              isDense: true,
              decoration: const InputDecoration(border: InputBorder.none, isDense: true),
              items: const [
                ('15', '15 分钟'), ('30', '30 分钟'), ('60', '1 小时'),
                ('120', '2 小时'), ('360', '6 小时'),
              ].map((e) => DropdownMenuItem(value: e.$1, child: Text(e.$2, style: const TextStyle(fontSize: 13)))).toList(),
              onChanged: (v) { if (v != null) set('sync_interval_minutes', v); },
            ),
          ),
        ),
      ])),
      const SizedBox(height: 14),
      SqSectionTitle('免打开后台', icon: Icons.all_inclusive_rounded),
      SqCard(child: _switchTile(
        c,
        title: '后台常驻服务',
        desc: 'Android 常驻通知监听本地改动；Windows 计划任务每 15 分钟同步',
        value: bgOn,
        onChanged: (v) => ref.read(syncControllerProvider.notifier).setBackgroundServiceEnabled(v),
      )),
    ]);
  }

  // ---------- 分组：外观与主题 ----------
  Widget _appearanceGroup(ScheduleColors c, Map<String, String> settings, String seed,
      Future<void> Function(String, String) set) {
    final brightness = settings['brightness'] ?? 'system';
    final preview = ScheduleColors.fromSeed(seed, dark: brightness == 'dark');
    return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
      SqSectionTitle('主题种子色', icon: Icons.palette_outlined),
      SqCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('只保存一个种子色，整套色板（主色、背景、文字、语义色与日历五色）随明暗实时派生。',
              style: TextStyle(fontSize: 12, color: c.textSub)),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final (_, name, hex) in kThemePresets)
              InkWell(
                onTap: () => set('theme_seed', hex),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: seed.toUpperCase() == hex.toUpperCase() ? c.primary : c.divider,
                        width: seed.toUpperCase() == hex.toUpperCase() ? 2 : 1),
                  ),
                  child: Column(children: [
                    Container(width: 44, height: 30, decoration: BoxDecoration(
                        color: Color(int.tryParse(hex.replaceFirst('#', '0xFF')) ?? 0xFF2E7D6B),
                        borderRadius: BorderRadius.circular(8))),
                    const SizedBox(height: 6),
                    Text(name.split('·').first.trim(), style: TextStyle(
                        fontSize: 11, fontWeight: FontWeight.w600, color: c.textSub)),
                  ]),
                ),
              ),
          ]),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: TextField(
              controller: TextEditingController(text: _hexInput),
              decoration: InputDecoration(hintText: '自定义 HEX，如 #3D5A80', isDense: true),
              style: const TextStyle(fontSize: 13),
              onChanged: (v) => _hexInput = v,
            )),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () {
                final v = _hexInput.trim();
                if (RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(v)) {
                  set('theme_seed', v.toUpperCase());
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('HEX 格式不正确，应为 #RRGGBB')));
                }
              },
              child: const Text('应用'),
            ),
          ]),
          const SizedBox(height: 14),
          // 派生预览条
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: preview.bg, borderRadius: BorderRadius.circular(12),
                border: Border.all(color: preview.divider)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('派生预览', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: preview.textSub)),
              const SizedBox(height: 8),
              Row(children: [
                _swatch(preview.primary, '主色'),
                const SizedBox(width: 8),
                _swatch(preview.primarySoft, '容器'),
                const SizedBox(width: 8),
                _swatch(preview.surface, '表面'),
                const SizedBox(width: 8),
                _swatch(preview.bg, '背景'),
                const SizedBox(width: 8),
                for (var i = 0; i < 5; i++) ...[
                  _swatch(preview.calendarColors[i], '日历${i + 1}', small: true),
                  if (i < 4) const SizedBox(width: 6),
                ],
              ]),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 14),
      SqSectionTitle('明暗模式', icon: Icons.dark_mode_outlined),
      SqCard(child: SqSegmented(
        items: const [('system', '跟随系统'), ('light', '浅色'), ('dark', '深色')],
        value: brightness,
        onChanged: (v) => set('brightness', v),
        expanded: false,
      )),
      const SizedBox(height: 14),
      SqSectionTitle('通用', icon: Icons.view_week_outlined),
      SqCard(child: _switchTile(
        c,
        title: '周从周一开始',
        desc: '关闭时日历以周日为一周起点',
        value: (settings['week_start'] ?? '1') != '0',
        onChanged: (v) => set('week_start', v ? '1' : '0'),
      )),
    ]);
  }

  Widget _swatch(Color color, String label, {bool small = false}) {
    return Column(children: [
      Container(width: small ? 22 : 40, height: small ? 22 : 40,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.black.withValues(alpha: 0.08)))),
      if (!small) ...[
        const SizedBox(height: 4),
        Text(label, style: TextStyle(fontSize: 9.5)),
      ],
    ]);
  }

  // ---------- 分组：通知 ----------
  Widget _notifyGroup(ScheduleColors c, Map<String, String> settings,
      Future<void> Function(String, String) set) {
    final enabled = (settings['notifications_enabled'] ?? '1') != '0';
    final lead = int.tryParse(settings['notification_lead_minutes'] ?? '15') ?? 15;
    return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
      SqSectionTitle('提醒', icon: Icons.alarm_rounded),
      SqCard(child: Column(children: [
        _switchTile(c,
            title: '日程提醒通知',
            desc: '按提前量在开始前发出系统通知',
            value: enabled,
            onChanged: (v) async {
              await set('notifications_enabled', v ? '1' : '0');
              if (v) await NotificationService.instance.scheduleUpcomingAlarms();
            }),
        Divider(color: c.divider, height: 1),
        ListTile(
          dense: true,
          title: Text('默认提前提醒', style: TextStyle(fontSize: 13.5, color: c.text)),
          subtitle: Text('开始前 $lead 分钟', style: TextStyle(fontSize: 12, color: c.textFaint)),
          trailing: SizedBox(
            width: 130,
            child: DropdownButtonFormField<String>(
              initialValue: '$lead',
              isDense: true,
              decoration: const InputDecoration(border: InputBorder.none, isDense: true),
              items: const [
                ('0', '开始时'), ('5', '5 分钟'), ('15', '15 分钟'), ('30', '30 分钟'), ('60', '1 小时'),
              ].map((e) => DropdownMenuItem(value: e.$1, child: Text(e.$2, style: const TextStyle(fontSize: 13)))).toList(),
              onChanged: (v) { if (v != null) set('notification_lead_minutes', v); },
            ),
          ),
        ),
      ])),
    ]);
  }

  // ---------- 分组：字段映射 ----------
  Widget _fieldsGroup(ScheduleColors c) {
    final mappings = ref.watch(contactTypeMappingsProvider).value ?? ContactTypeMappings.defaults;
    return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
      SqSectionTitle('通讯录字段类型映射', icon: Icons.rule_rounded),
      SqCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('统一系统通讯录、vCard 与远程服务的字段类型显示（如 cell → 手机、home → 住宅）。',
              style: TextStyle(fontSize: 12, color: c.textSub)),
          const SizedBox(height: 10),
          Text('当前 ${mappings.items.length} 条映射',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.text)),
          const SizedBox(height: 12),
          SqSoftButton(
            key: const Key('open-contact-type-mapping'),
            label: '编辑字段类型映射',
            icon: Icons.edit_note_rounded,
            onPressed: () async {
              final result = await showContactTypeMappingDialog(context, initial: mappings);
              if (result != null) {
                await AppDatabase.instance.setSetting('contact_type_mappings', result.encode());
                ref.invalidate(contactTypeMappingsProvider);
              }
            },
          ),
        ]),
      ),
    ]);
  }

  // ---------- 分组：桌面 ----------
  Widget _desktopGroup(ScheduleColors c, Map<String, String> settings,
      Future<void> Function(String, String) set) {
    final tray = (settings['tray_enabled'] ?? '1') != '0';
    final autostart = (settings['autostart'] ?? '0') == '1';
    return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
      SqSectionTitle('桌面集成', icon: Icons.desktop_windows_outlined),
      SqCard(child: Column(children: [
        _switchTile(c,
            title: '系统托盘',
            desc: '最小化到托盘常驻，右键菜单可打开 / 立即同步 / 退出',
            value: tray,
            onChanged: (v) => set('tray_enabled', v ? '1' : '0')),
        Divider(color: c.divider, height: 1),
        _switchTile(c,
            title: '开机自启动',
            desc: '系统登录后自动在后台启动并最小化',
            value: autostart,
            onChanged: (v) async {
              await set('autostart', v ? '1' : '0');
              final res = await DesktopIntegration.instance.setAutoStart(v);
              if (mounted) {
                final ok = res.ok;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(ok ? (v ? '已开启开机自启动' : '已关闭开机自启动') : '设置失败，请在系统设置中手动配置')));
              }
            }),
      ])),
    ]);
  }

  // ---------- 分组：关于与更新 ----------
  Widget _aboutGroup(ScheduleColors c, String versionLabel, String seed,
      Future<void> Function(String, String) set) {
    final update = ref.watch(updateControllerProvider);
    final autoCheck = (ref.watch(settingsProvider).value ?? const {})['auto_update_check'] ?? '1';
    final hasUpdate = update.phase == UpdatePhase.available ||
        update.phase == UpdatePhase.readyToInstall;
    return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
      SqSectionTitle('版本', icon: Icons.system_update_rounded),
      SqCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const MountainMark(size: 40),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('神奇日程', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
              Text('当前版本 $versionLabel', style: TextStyle(fontSize: 12, color: c.textFaint)),
            ])),
            if (hasUpdate) SqTag('发现新版本 ${update.release?.version}', color: c.gold),
          ]),
          const SizedBox(height: 12),
          SqSoftButton(
            label: update.busy ? '检查中…' : '检查更新',
            icon: Icons.refresh_rounded,
            onPressed: update.busy
                ? null
                : () async {
                    if (hasUpdate) {
                      await showUpdateDialog(context);
                    } else {
                      await ref.read(updateControllerProvider.notifier).checkForUpdate();
                      if (!mounted) return;
                      if (ref.read(updateControllerProvider).phase == UpdatePhase.available) {
                        await showUpdateDialog(context);
                      } else if (ref.read(updateControllerProvider).phase == UpdatePhase.upToDate) {
                        ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('当前已是最新版本 $versionLabel')));
                      }
                    }
                  },
          ),
          const SizedBox(height: 4),
          UpdateSection(),
        ]),
      ),
      const SizedBox(height: 14),
      SqCard(child: _switchTile(
        c,
        title: '自动检查更新',
        desc: '启动后 1.5 秒静默检查 GitHub Releases，有更新时页头显示更新入口',
        value: autoCheck != '0',
        onChanged: (v) => set('auto_update_check', v ? '1' : '0'),
      )),
      const SizedBox(height: 14),
      SqSectionTitle('关于', icon: Icons.info_outline_rounded),
      SqCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('系统通讯录 / 日程 与远程 CalDAV / CardDAV 的中介同步工具。',
              style: TextStyle(fontSize: 12.5, color: c.text, height: 1.6)),
          const SizedBox(height: 6),
          Text('本地数据库仅作缓存与对账，不独立维护数据；冲突逐条裁决，绝不静默覆盖。',
              style: TextStyle(fontSize: 11.5, color: c.textFaint, height: 1.6)),
          const SizedBox(height: 6),
          Text('当前主题种子色：$seed', style: TextStyle(fontSize: 11.5, color: c.textFaint)),
        ]),
      ),
    ]);
  }

  Widget _switchTile(ScheduleColors c,
      {required String title, required String desc, required bool value, required ValueChanged<bool> onChanged}) {
    return SwitchListTile(
      dense: true,
      value: value,
      onChanged: onChanged,
      title: Text(title, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.text)),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(desc, style: TextStyle(fontSize: 11.5, color: c.textFaint, height: 1.4)),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
    );
  }
}
