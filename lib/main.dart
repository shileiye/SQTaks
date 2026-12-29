import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'core/database/app_database.dart';
import 'core/notifications/notification_service.dart';
import 'core/sync/background_sync.dart';
import 'core/platform/desktop_shell_service.dart';

Future<bool> _detectStartHidden(List<String> args) async {
  if (args.any((a) => a == '--autostart' || a == '--hidden')) return true;
  if (args.contains('--background-sync')) return true;
  if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) return false;
  // 兜底：部分平台未向 Dart main 注入参数时，通过原生桥接读取启动命令行
  try {
    final raw = await const MethodChannel('com.magicschedule/native_calendar')
        .invokeMethod<String>('launchArgs');
    if (raw != null && raw.isNotEmpty) {
      final lower = raw.toLowerCase();
      if (lower.contains('--autostart') || lower.contains('--hidden')) return true;
    }
  } catch (_) {}
  return false;
}

/// v0.0.9：Android 无界面同步入口（供 SyncAdapter / 原生 WorkManager Worker 启动的
/// FlutterEngine 按名称解析）。AOT 引擎按名称从根库（main.dart）解析入口函数，
/// 因此入口必须定义在根库并标注 vm:entry-point；具体同步逻辑在 background_sync.dart。
@pragma('vm:entry-point')
Future<void> backgroundSyncMain() => runBackgroundSyncMain();

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('[MagicSchedule] ${details.exceptionAsString()}');
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('[MagicSchedule] Platform error: $error\n$stack');
    return true;
  };

  // v0.2.0：Windows 计划任务 / 命令行 --background-sync 无界面入口，执行三方同步后退出
  if (args.contains('--background-sync')) {
    try {
      await AppDatabase.instance.database;
      await runBackgroundSyncMain();
    } catch (e, st) {
      debugPrint('[MagicSchedule] background sync failed: $e\n$st');
    }
    exit(0);
  }

  final startHidden = await _detectStartHidden(args);
  DesktopShellService.instance.startHiddenRequested = startHidden;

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

  // 桌面窗口初始化（Windows / macOS / Linux）
  try {
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      await windowManager.ensureInitialized();
      // 尽早拦截关闭事件：关闭到托盘由 DesktopShellService 接管，避免初始化完成前关闭直接退出
      try {
        await windowManager.setPreventClose(true);
      } catch (e) {
        debugPrint('preventClose init failed: $e');
      }
      const options = WindowOptions(
        size: Size(1280, 800),
        minimumSize: Size(900, 600),
        center: true,
        title: '神奇日程管理',
        skipTaskbar: false,
      );
      await windowManager.waitUntilReadyToShow(options, () async {
        if (startHidden) {
          // --autostart / --hidden：后台启动到托盘，不弹出主窗口
          await windowManager.setSkipTaskbar(true);
          await windowManager.hide();
        } else {
          await windowManager.show();
          await windowManager.focus();
        }
      });
    }
  } catch (e) {
    debugPrint('Window init skipped: $e');
  }

  runApp(const ProviderScope(child: MagicScheduleApp()));
}
