import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/notifications/notification_service.dart';
import '../../core/platform/desktop_integration.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/update/app_version.dart';
import '../../core/update/update_controller.dart';
import '../calendars/calendar_lists_dialog.dart';
import '../contacts/contact_type_mapping_dialog.dart';
import 'update_section.dart';

class SettingsView extends ConsumerWidget {
  const SettingsView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    final actions = ref.read(itemActionsProvider);
    final themeId = settings['theme_id'] ?? 'clear_sky';
    final brightness = settings['brightness'] ?? 'system';
    final w = MediaQuery.sizeOf(context).width;
    final previewColor = ScheduleColors.forTheme(themeId, brightness == 'dark');
    final info = ref.watch(appInfoProvider).value;
    final versionLabel = info?.versionLabel ?? 'v$kAppFallbackVersion';

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('设置', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: c.text)),
        const SizedBox(height: 18),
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
                    onTap: () => actions.updateSetting('theme_id', t.$1),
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
            onSelectionChanged: (s) => actions.updateSetting('brightness', s.first),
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
              const Spacer(),
              Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: previewColor.primary, borderRadius: BorderRadius.circular(6)),
                  child: Text('按钮', style: TextStyle(fontSize: 11, color: previewColor.onPrimary))),
            ]),
          ),
        ]),
        _Section(title: '日历与视图', c: c, children: [
          _SwitchRow(title: '周起始日：周一', subtitle: '关闭则改为周日',
              value: settings['week_start'] != '7', c: c,
              onChanged: (v) => actions.updateSetting('week_start', v ? '1' : '7')),
          _SwitchRow(title: '后台运行与定时同步', subtitle: 'Android WorkManager / iOS BGTaskScheduler / 桌面常驻',
              value: settings['background_enabled'] != '0', c: c,
              onChanged: (v) => actions.updateSetting('background_enabled', v ? '1' : '0')),
        ]),
        if (DesktopIntegration.isDesktop)
          _Section(title: '启动与后台', c: c, children: [
            _SwitchRow(
                title: '关闭窗口时最小化到托盘',
                subtitle: '开启后点击关闭仅隐藏到托盘，后台继续同步与提醒；左键托盘恢复原页面，右键可设置或退出',
                value: settings['close_to_tray'] != '0',
                c: c,
                onChanged: (v) => actions.updateSetting('close_to_tray', v ? '1' : '0')),
            _SwitchRow(
                title: '开机启动',
                subtitle: '登录系统后自动以 --autostart 启动到托盘，不弹出主窗口',
                value: settings['autostart'] == '1',
                c: c,
                onChanged: (v) => _toggleDesktop(context, ref, 'autostart', v)),
            if (DesktopIntegration.isWindows)
              _SwitchRow(
                  title: '后台同步服务（无需打开主界面）',
                  subtitle: '注册 Windows 计划任务，登录后在后台常驻并按同步策略定时同步；与「开机启动」互斥',
                  value: settings['background_service'] == '1',
                  c: c,
                  onChanged: (v) => _toggleDesktop(context, ref, 'background_service', v)),
          ]),
        _Section(title: '联系人', c: c, children: [
          Row(children: [
            Expanded(
                child: Text('字段类型映射管理（如 home → 住宅、blog → 博客）；下拉选项与详情统一使用显示文字',
                    style: TextStyle(fontSize: 12, color: c.textSub))),
            OutlinedButton(
              key: const Key('open-contact-type-mapping'),
              onPressed: () async {
                final result = await showContactTypeMappingDialog(context);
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
        _Section(title: '通知与锁屏', c: c, children: [
          _SwitchRow(title: '启用定时通知', subtitle: '按条目提醒时间在后台准点触发',
              value: settings['notifications_enabled'] != '0', c: c,
              onChanged: (v) => actions.updateSetting('notifications_enabled', v ? '1' : '0')),
          _SwitchRow(title: '锁屏显示详情', subtitle: '关闭后锁屏通知仅显示「您有一条新的日程提醒」',
              value: settings['lockscreen_detail'] != 'private', c: c,
              onChanged: (v) => actions.updateSetting('lockscreen_detail', v ? 'full' : 'private')),
          OutlinedButton.icon(
              onPressed: () async {
                final err = await NotificationService.instance.showTestNotification();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(err == null ? '测试通知已发送，请查看通知中心或锁屏' : '通知失败：$err'),
                  ));
                }
              },
              icon: const Icon(Icons.notifications_active_outlined, size: 18),
              label: const Text('发送测试通知')),
        ]),
        _Section(title: '数据管理', c: c, children: [
          Row(children: [
            Expanded(child: Text('管理日历清单（新建、重命名、改色、删除，支持 CalDAV 实时同步）',
                style: TextStyle(fontSize: 12, color: c.textSub))),
            OutlinedButton(
                onPressed: () => showCalendarListsDialog(context, ref),
                child: const Text('管理清单')),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: Text('清空本地日程与任务（用于重新体验空数据状态）',
                style: TextStyle(fontSize: 12, color: c.textSub))),
            OutlinedButton(
                onPressed: () async {
                  await AppDatabase.instance.clearAllItems();
                  ref.invalidate(itemsProvider);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已清空本地数据')));
                  }
                },
                child: const Text('清空数据')),
          ]),
        ]),
        const UpdateSection(),
        const SizedBox(height: 20),
        Text('神奇日程管理 $versionLabel · 本地优先 · SQLite 统一存储',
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
  final actions = ref.read(itemActionsProvider);
  final current = ref.read(settingsProvider).value ?? const <String, String>{};
  try {
    if (key == 'autostart') {
      if (value && current['background_service'] == '1') {
        final off = await DesktopIntegration.instance.setBackgroundService(false);
        if (off.ok) await actions.updateSetting('background_service', '0');
      }
      final res = await DesktopIntegration.instance.setAutoStart(value);
      if (res.ok) {
        await actions.updateSetting('autostart', value ? '1' : '0');
        return;
      }
      if (context.mounted) _showSettingError(context, '开机启动设置失败：${res.message ?? '未知错误'}');
    } else if (key == 'background_service') {
      if (value && current['autostart'] == '1') {
        final off = await DesktopIntegration.instance.setAutoStart(false);
        if (off.ok) await actions.updateSetting('autostart', '0');
      }
      final res = await DesktopIntegration.instance.setBackgroundService(value);
      if (res.ok) {
        await actions.updateSetting('background_service', value ? '1' : '0');
        return;
      }
      if (context.mounted) _showSettingError(context, '后台同步服务设置失败：${res.message ?? '未知错误'}');
    }
  } catch (e) {
    if (context.mounted) _showSettingError(context, '设置失败：$e');
  }
}

void _showSettingError(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
