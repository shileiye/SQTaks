import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/widgets/adaptive_scaffold.dart';

/// 当前一级页面（5 项主导航）：首页 / 日程 / 任务 / 联系人 / 更多。
/// 由托盘菜单、桌面通知等外部入口与壳层共享。
final appViewProvider = StateProvider<AppView>((ref) => AppView.home);

/// 「更多」下的二级页面路由（null = 显示更多主页）。
/// sources / review / cache / calendars / addressbooks / settings
final moreRouteProvider = StateProvider<String?>((ref) => null);

/// 设置页当前分组（sync/appearance/notify/fields/desktop/about）。
final settingsGroupProvider = StateProvider<String>((ref) => 'sync');
