import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';

/// v0.3.0 导航视图：同步控制台 / 内容（联系人·日历·日程·任务·时间线）/ 差异审阅 / 缓存检索 / 设置。
enum AppView { console, content, review, cache, settings }

extension AppViewX on AppView {
  String get label => switch (this) {
        AppView.console => '控制台',
        AppView.content => '内容',
        AppView.review => '差异审阅',
        AppView.cache => '缓存',
        AppView.settings => '设置',
      };

  String get desktopLabel => switch (this) {
        AppView.console => '同步控制台',
        AppView.content => '内容管理',
        AppView.review => '差异审阅',
        AppView.cache => '缓存检索',
        AppView.settings => '后台与设置',
      };

  IconData get icon => switch (this) {
        AppView.console => Icons.sync_rounded,
        AppView.content => Icons.dashboard_customize_outlined,
        AppView.review => Icons.compare_arrows_rounded,
        AppView.cache => Icons.search_rounded,
        AppView.settings => Icons.settings_outlined,
      };
}

/// 手机 / 桌面自适应脚手架：
/// - 手机底部胶囊导航（4 项）；
/// - 桌面左侧 220px 导航栏 + 主内容区。
class AdaptiveScaffold extends StatelessWidget {
  const AdaptiveScaffold({
    super.key,
    required this.view,
    required this.onViewChanged,
    required this.child,
    this.title,
    this.conflictCount = 0,
    this.onSyncNow,
  });

  final AppView view;
  final ValueChanged<AppView> onViewChanged;
  final Widget child;
  final String? title;
  final int conflictCount;
  final VoidCallback? onSyncNow;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final navItems = AppView.values;

    if (wide) {
      return Scaffold(
        backgroundColor: c.bg,
        body: Row(children: [
          SizedBox(
            width: 220,
            child: Container(
              color: c.surface,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('SQTaks', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: c.text)),
                const SizedBox(height: 2),
                Text('系统与远程同步中介', style: TextStyle(fontSize: 11, color: c.textSub)),
                const SizedBox(height: 24),
                for (final v in navItems)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _navButton(
                      c: c,
                      label: v.desktopLabel,
                      icon: v.icon,
                      selected: v == view,
                      badge: v == AppView.review ? conflictCount : 0,
                      onTap: () => onViewChanged(v),
                      desktop: true,
                    ),
                  ),
              ]),
            ),
          ),
          Expanded(child: Column(children: [
            Container(
              height: 76,
              padding: const EdgeInsets.symmetric(horizontal: 32),
              color: c.bg,
              child: Row(children: [
                Expanded(
                  child: Text(
                    title ?? view.desktopLabel,
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: c.text),
                  ),
                ),
                if (onSyncNow != null)
                  FilledButton.icon(
                    onPressed: onSyncNow,
                    icon: const Icon(Icons.sync_rounded, size: 18),
                    label: const Text('立即同步'),
                    style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    ),
                  ),
              ]),
            ),
            Expanded(child: child),
          ])),
        ]),
      );
    }

    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        title: Text(title ?? view.label,
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: c.text)),
        backgroundColor: c.bg,
        elevation: 0,
        actions: [
          if (onSyncNow != null)
            IconButton(
              tooltip: '立即同步',
              onPressed: onSyncNow,
              icon: Icon(Icons.sync_rounded, color: c.primary),
            ),
        ],
      ),
      body: child,
      bottomNavigationBar: Container(
        padding: const EdgeInsets.only(left: 20, right: 20, top: 8, bottom: 16),
        color: c.bg,
        child: Container(
          height: 62,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(36),
            border: Border.all(color: c.divider),
          ),
          child: Row(children: [
            for (final v in navItems)
              Expanded(
                child: _navButton(
                  c: c,
                  label: v.label,
                  icon: v.icon,
                  selected: v == view,
                  badge: v == AppView.review ? conflictCount : 0,
                  onTap: () => onViewChanged(v),
                  desktop: false,
                ),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _navButton({
    required ScheduleColors c,
    required String label,
    required IconData icon,
    required bool selected,
    required int badge,
    required VoidCallback onTap,
    required bool desktop,
  }) {
    final fg = selected ? Colors.white : c.textSub;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(desktop ? 10 : 26),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? c.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(desktop ? 10 : 26),
          ),
          child: Row(
            mainAxisAlignment: desktop ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: fg),
              if (desktop) const SizedBox(width: 12),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: desktop ? 13 : 10,
                      fontWeight: FontWeight.w600, color: fg),
                ),
              ),
              if (badge > 0) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: selected ? Colors.white24 : Colors.amber.shade100,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('$badge', style: TextStyle(fontSize: 10, color: fg)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
