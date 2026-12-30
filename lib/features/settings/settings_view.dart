import 'dart:async';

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
import '../contacts/contact_type_mapping_dialog.dart';
import 'update_section.dart';

class SettingsView extends ConsumerWidget {
  const SettingsView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    final themeId = settings['theme_id'] ?? 'clear_sky';
    final brightness = settings['brightness'] ?? 'system';
    final w = MediaQuery.sizeOf(context).width;
    final previewColor = ScheduleColors.forTheme(themeId, brightness == 'dark');
    final info = ref.watch(appInfoProvider).value;
    final versionLabel = info?.versionLabel ?? 'v$kAppFallbackVersion';
    final bgOn = (settings['background_service_enabled'] ?? '1') != '0';
    final typeMappings =
        ref.watch(contactTypeMappingsProvider).value ?? ContactTypeMappings.defaults;

    Future<void> setSetting(String key, String value) async {
      await AppDatabase.instance.setSetting(key, value);
      ref.invalidate(settingsProvider);
    }

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('后台与设置', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: c.text)),
        const SizedBox(height: 16),
        _Section(title: '后台常驻同步', c: c, children: [
          _SwitchRow(
            title: '免打开应用后台自动同步',
            subtitle: 'Android 常驻通知服务监听本地通讯录/日历变动 + 周期轮询远端；Windows 每 15 分钟无界面计划任务',
            value: bgOn,
            c: c,
            onChanged: (v) => unawaited(ref.read(syncControllerProvider.notifier).setBackgroundServiceEnabled(v)),
          ),
          _SwitchRow(
            title: '自动同步调度',
            subtitle: '应用打开时按配置周期检查远端变更',
            value: settings['auto_sync_enabled'] != '0',
            c: c,
            onChanged: (v) => unawaited(setSetting('auto_sync_enabled', v ? '1' : '0')),
          ),
          Row(children: [
            Expanded(child: Text('同步间隔（分钟，15–1440）',
                style: TextStyle(fontSize: 12, color: c.textSub))),
            DropdownButton<String>(
              value: ['15', '30', '60', '120', '360'].contains(settings['sync_interval_minutes'])
                  ? settings['sync_interval_minutes']
                  : '15',
              items: const [
                DropdownMenuItem(value: '15', child: Text('15')),
                DropdownMenuItem(value: '30', child: Text('30')),
                DropdownMenuItem(value: '60', child: Text('60')),
                DropdownMenuItem(value: '120', child: Text('120')),
                DropdownMenuItem(value: '360', child: Text('360')),
              ],
              onChanged: (v) async {
                if (v == null) return;
                await setSetting('sync_interval_minutes', v);
                unawaited(ref.read(syncControllerProvider.notifier).setBackgroundServiceEnabled(bgOn));
              },
            ),
          ]),
        ]),
        if (DesktopIntegration.isDesktop)
          _Section(title: '桌面托盘与启动', c: c, children: [
            _SwitchRow(
              title: '关闭窗口时最小化到托盘',
              subtitle: '后台继续同步，左键托盘恢复原页面',
              value: settings['close_to_tray'] != '0',
              c: c,
              onChanged: (v) => unawaited(setSetting('close_to_tray', v ? '1' : '0')),
            ),
            _SwitchRow(
              title: '开机启动',
              subtitle: '登录后以 --autostart 启动到托盘',
              value: settings['autostart'] == '1',
              c: c,
              onChanged: (v) => unawaited(_toggleDesktop(context, ref, 'autostart', v)),
            ),
          ]),
        _Section(title: '差异提醒', c: c, children: [
          _SwitchRow(
            title: '出现待裁决差异时通知',
            subtitle: '系统与远端同时修改时提醒进入差异审阅',
            value: settings['notifications_enabled'] != '0',
            c: c,
            onChanged: (v) => unawaited(setSetting('notifications_enabled', v ? '1' : '0')),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              final err = await NotificationService.instance.showTestNotification();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text(err == null ? '测试通知已发送' : '通知失败：$err'),
                ));
              }
            },
            icon: const Icon(Icons.notifications_active_outlined, size: 18),
            label: const Text('发送测试通知'),
          ),
        ]),
        _Section(title: '联系人', c: c, children: [
          Row(children: [
            Expanded(
              child: Text(
                '字段类型映射管理（如 home → 住宅、blog → 博客、qq → QQ）；'
                '下拉选项与联系人详情统一使用显示文字，未配置或自定义类型按原文显示。',
                style: TextStyle(fontSize: 12, color: c.textSub, height: 1.45),
              ),
            ),
            const SizedBox(width: 12),
            OutlinedButton(
              key: const Key('open-contact-type-mapping'),
              onPressed: () async {
                final result =
                    await showContactTypeMappingDialog(context, initial: typeMappings);
                if (result == null) return;
                await ref
                    .read(itemActionsProvider)
                    .updateSetting('contact_type_mappings', result.encode());
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已保存联系人字段类型映射')));
                }
              },
              child: const Text('管理映射'),
            ),
          ]),
        ]),
        _Section(title: '外观主题', c: c, children: [
          Wrap(
            spacing: 12, runSpacing: 12,
            children: [
              for (final t in AppTheme.themes)
                SizedBox(
                  width: w < 600 ? (w - 64) / 2 : 180,
                  child: _ThemeCard(
                    id: t.$1, name: t.$2, subtitle: t.$3,
                    selected: themeId == t.$1,
                    c: c,
                    onTap: () => unawaited(setSetting('theme_id', t.$1)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'system', label: Text('跟随系统')),
              ButtonSegment(value: 'light', label: Text('日间')),
              ButtonSegment(value: 'dark', label: Text('夜间')),
            ],
            selected: {brightness},
            onSelectionChanged: (s) => unawaited(setSetting('brightness', s.first)),
          ),
          const SizedBox(height: 10),
          Container(
            height: 46,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(color: previewColor.bg, borderRadius: BorderRadius.circular(8),
                border: Border.all(color: previewColor.divider)),
            child: Row(children: [
              Container(width: 12, height: 12, decoration: BoxDecoration(
                  color: previewColor.primary, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Text('主题预览 · 当前配色', style: TextStyle(fontSize: 12, color: previewColor.text)),
            ]),
          ),
        ]),
        const UpdateSection(),
        const SizedBox(height: 20),
        Text('SQTaks $versionLabel · 系统与远程同步中介 · 本地仅作缓存',
            textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: c.textSub)),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  final String title;
  final ScheduleColors c;
  final List<Widget> children;
  const _Section({required this.title, required this.c, required this.children});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.divider)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
            const SizedBox(height: 12),
            ...children,
          ]),
        ),
      );
}

class _ThemeCard extends StatelessWidget {
  final String id, name, subtitle;
  final bool selected;
  final ScheduleColors c;
  final VoidCallback onTap;
  const _ThemeCard({required this.id, required this.name, required this.subtitle,
    required this.selected, required this.c, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final preview = ScheduleColors.forTheme(id, false);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: preview.bg, borderRadius: BorderRadius.circular(10),
            border: Border.all(color: selected ? c.primary : c.divider, width: selected ? 2 : 1)),
        child: Row(children: [
          Container(width: 26, height: 26, decoration: BoxDecoration(
              color: preview.primary, borderRadius: BorderRadius.circular(8))),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: preview.text)),
            Text(subtitle, style: TextStyle(fontSize: 10, color: preview.textSub)),
          ]),
        ]),
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  final String title, subtitle;
  final bool value;
  final ScheduleColors c;
  final ValueChanged<bool> onChanged;
  const _SwitchRow({required this.title, required this.subtitle, required this.value,
    required this.c, required this.onChanged});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
            Text(subtitle, style: TextStyle(fontSize: 11, color: c.textSub)),
          ])),
          Switch(value: value, onChanged: onChanged),
        ]),
      );
}

Future<void> _toggleDesktop(BuildContext context, WidgetRef ref, String key, bool value) async {
  final res = await DesktopIntegration.instance.setAutoStart(value);
  if (!res.ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('开机启动设置失败：${res.message ?? '未知错误'}')));
    return;
  }
  await AppDatabase.instance.setSetting(key, value ? '1' : '0');
  ref.invalidate(settingsProvider);
}
