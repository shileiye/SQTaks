import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'core/database/app_database.dart';
import 'core/notifications/notification_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('[MagicSchedule] ${details.exceptionAsString()}');
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('[MagicSchedule] Platform error: $error\n$stack');
    return true;
  };

  // 统一 SQLite 初始化（含 WAL、外键与默认数据）；失败不阻塞界面启动，由界面展示错误态
  try {
    await AppDatabase.instance.database;
  } catch (e, st) {
    debugPrint('Database init failed: $e\n$st');
  }

  // 通知与后台任务
  try {
    await NotificationService.instance.init();
    await NotificationService.instance.initBackground();
  } catch (e) {
    debugPrint('Notification init skipped: $e');
  }

  // 桌面窗口初始化（Windows / macOS）
  try {
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      await windowManager.ensureInitialized();
      const options = WindowOptions(
        size: Size(1280, 800),
        minimumSize: Size(900, 600),
        center: true,
        title: '神奇日程管理',
      );
      await windowManager.waitUntilReadyToShow(options, () async {
        await windowManager.show();
        await windowManager.focus();
      });
    }
  } catch (e) {
    debugPrint('Window init skipped: $e');
  }

  runApp(const ProviderScope(child: MagicScheduleApp()));
}
