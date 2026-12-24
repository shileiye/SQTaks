import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/widgets/adaptive_scaffold.dart';

/// 当前主页面。由托盘菜单、桌面通知等外部入口与壳层共享，
/// 恢复窗口时直接读取该状态，保证停留在关闭前的页面。
final appViewProvider = StateProvider<AppView>((ref) => AppView.calendar);
