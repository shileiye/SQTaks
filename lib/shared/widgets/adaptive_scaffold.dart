import 'package:material_ui/material_ui.dart';

/// v0.4.0 五项主导航：首页 / 日程 / 任务 / 联系人 / 更多。
enum AppView { home, schedule, tasks, contacts, more }

extension AppViewX on AppView {
  String get label => switch (this) {
        AppView.home => '首页',
        AppView.schedule => '日程',
        AppView.tasks => '任务',
        AppView.contacts => '联系人',
        AppView.more => '更多',
      };

  IconData get icon => switch (this) {
        AppView.home => Icons.cottage_outlined,
        AppView.schedule => Icons.event_note_outlined,
        AppView.tasks => Icons.checklist_rounded,
        AppView.contacts => Icons.diversity_3_outlined,
        AppView.more => Icons.widgets_outlined,
      };

  IconData get iconActive => switch (this) {
        AppView.home => Icons.cottage_rounded,
        AppView.schedule => Icons.event_note_rounded,
        AppView.tasks => Icons.checklist_rounded,
        AppView.contacts => Icons.diversity_3_rounded,
        AppView.more => Icons.widgets_rounded,
      };
}
