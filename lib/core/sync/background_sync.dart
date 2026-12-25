import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../database/app_database.dart';
import '../notifications/notification_service.dart';
import '../platform/system_account.dart';
import 'sync_hub.dart';
import 'sync_status.dart';
import 'sync_status_store.dart';

/// v0.0.9：Android 系统 SyncAdapter 唤醒的无界面引擎入口。
///
/// 系统侧（通讯录 / 日历）发生变更或到达系统周期时，`SystemSyncServices.onPerformSync`
/// 启动无界面 FlutterEngine 执行本入口，完成「系统 ↔ 本地 ↔ 远端」三方同步后通过
/// MethodChannel `com.magicschedule/background_sync` 通知原生销毁引擎。
Future<void> runBackgroundSyncMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.magicschedule/background_sync');
  try {
    await AppDatabase.instance.database;
    final autoEnabled = await AppDatabase.instance.getSetting('auto_sync_enabled', '1');
    debugPrint('backgroundSyncMain start autoEnabled=$autoEnabled');
    if (autoEnabled == '1') {
      try {
        await SystemAccountBridge.instance.consumePending();
      } catch (_) {}
      // v0.1.0：后台同步实时写入统一状态表，前台 1 秒内即可看到阶段与结果
      final store = SyncStatusStore();
      await store.load();
      store.begin(phase: SyncPhase.system, message: '后台同步中…');
      final report = await SyncHub().run(
        includeSystem: true,
        includeRemote: true,
        importOther: true,
        onPhase: (phase, message) => store.setPhase(phase, message: message),
        onSourceStart: (id, name) => store.sourceRunning(id, name: name),
        onSourceDone: (id, name, error, pulled, pushed) =>
            store.sourceDone(id, name: name, error: error, pulled: pulled, pushed: pushed),
      );
      store.finish(
        message: report.messages.isEmpty ? null : report.messages.join('\n'),
        error: report.errors.isEmpty ? null : report.errors.join('；'),
        errorIsPartial: report.results.isNotEmpty,
      );
      store.dispose();
      debugPrint('backgroundSyncMain sync done: ${report.messages.join(' | ')}');
    }
    await NotificationService.instance.scheduleUpcomingAlarms();
    await channel.invokeMethod('done');
    debugPrint('backgroundSyncMain done');
  } catch (e) {
    debugPrint('backgroundSyncMain failed: $e');
    try {
      await channel.invokeMethod('error', {'message': '$e'});
    } catch (_) {}
  }
}
