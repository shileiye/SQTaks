import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/notifications/notification_service.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../calendars/calendar_lists_dialog.dart';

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
        const SizedBox(height: 20),
        Text('神奇日程管理 v0.0.3 · 本地优先 · SQLite 统一存储',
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
