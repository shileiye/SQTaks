import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:workmanager/workmanager.dart';

import '../database/app_database.dart';
import '../platform/system_account.dart';
import '../sync/sync_hub.dart';

const String backgroundSyncTask = 'magic_schedule_periodic_sync';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task == backgroundSyncTask) {
      try {
        // v0.0.9：后台任务执行统一的三方同步总线（系统 ↔ 本地 ↔ 远端），再调度提醒
        await AppDatabase.instance.database;
        final autoEnabled = await AppDatabase.instance.getSetting('auto_sync_enabled', '1');
        // Android 的完整三方同步由原生 SyncPeriodicWorker / SyncAdapter 启动无界面引擎执行
        // （该引擎注册了系统账号通道）；此处仅负责非 Android 平台的远端同步与提醒重排。
        if (autoEnabled == '1' && !Platform.isAndroid) {
          try {
            try {
              await SystemAccountBridge.instance.consumePending();
            } catch (_) {}
            await SyncHub().run(includeSystem: true, includeRemote: true, importOther: true);
          } catch (e) {
            debugPrint('Background sync skipped: $e');
          }
        }
        await NotificationService.instance.scheduleUpcomingAlarms();
      } catch (e) {
        debugPrint('Background task error: $e');
      }
    }
    return Future.value(true);
  });
}

/// 定时通知、锁屏通知与后台周期同步统一服务。
class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  bool _timeZoneReady = false;
  bool _pluginReady = false;

  static const _channelId = 'magic_schedule_alarms';
  static const _channelIdHigh = 'magic_schedule_lockscreen';

  Future<void> init() async {
    if (_initialized) return;
    await _ensureTimeZone();
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const darwin = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    const windows = WindowsInitializationSettings(
      appName: '神奇日程管理',
      appUserModelId: 'MagicSchedule.Desktop.App',
      guid: 'd7c4b2a1-6f3e-4a8b-9c2d-1e5f7a9b3c4d',
    );
    const settings = InitializationSettings(
      android: android,
      iOS: darwin,
      macOS: darwin,
      windows: windows,
    );
    if (!kIsWeb && Platform.isWindows) {
      await _registerWindowsNotificationApp();
    }
    final ok = await _plugin.initialize(settings, onDidReceiveNotificationResponse: (resp) {
      final payload = resp.payload;
      if (payload != null && payload.isNotEmpty) {
        debugPrint('Notification tapped: $payload');
      }
    });
    if (ok != true) debugPrint('Notification initialization reported false');
    _pluginReady = true;
    if (!kIsWeb && Platform.isAndroid) {
      await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestExactAlarmsPermission();
    }
    _initialized = true;
  }

  /// 时区数据库与本地时区是 isolate 局部状态。Workmanager 的 callbackDispatcher 运行在另一个
  /// isolate，若未初始化就调用 zonedSchedule 会抛 `LateInitializationError: _local`，导致真机上
  /// 后台提醒全部被跳过。这里提供幂等的轻量初始化（不弹权限框），供后台 isolate 与调度入口复用。
  Future<void> initForBackground() async {
    await _ensureTimeZone();
    await _ensurePluginForBackground();
  }

  Future<void> _ensureTimeZone() async {
    if (_timeZoneReady) return;
    tzdata.initializeTimeZones();
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
    } catch (_) {
      try {
        tz.setLocalLocation(tz.UTC);
      } catch (_) {}
    }
    _timeZoneReady = true;
  }

  Future<void> _ensurePluginForBackground() async {
    if (_pluginReady) return;
    // 后台 isolate 不请求权限、不注册 Windows AUMID，避免隐式弹窗与无界面操作
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
      macOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    try {
      await _plugin.initialize(settings);
      _pluginReady = true;
    } catch (e) {
      debugPrint('Background notification plugin init skipped: $e');
    }
  }

  /// Windows 未打包桌面应用必须注册带 AUMID 的开始菜单快捷方式，
  /// 否则 Toast / 锁屏 / 定时通知会被系统静默丢弃。
  Future<void> _registerWindowsNotificationApp() async {
    try {
      final ok = await const MethodChannel('com.magicschedule/native_calendar')
          .invokeMethod<bool>('registerNotificationApp');
      debugPrint('Windows notification shortcut registered: $ok');
    } catch (e) {
      debugPrint('Windows notification shortcut registration failed: $e');
    }
  }

  Future<void> initBackground() async {
    if (kIsWeb) return;
    if (!Platform.isAndroid && !Platform.isIOS) return;
    int minutes = 15;
    var enabled = true;
    try {
      final raw = await AppDatabase.instance.getSetting('sync_interval_minutes', '15');
      minutes = (int.tryParse(raw) ?? 15).clamp(15, 1440);
      enabled = (await AppDatabase.instance.getSetting('auto_sync_enabled', '1')) != '0';
    } catch (_) {}
    await updateBackgroundSync(minutes: minutes, enabled: enabled);
  }

  /// v0.0.9：按设置注册/重排/取消后台周期同步任务（间隔变化、自动同步开关变化时调用）。
  /// Android WorkManager 周期任务最小间隔为 15 分钟；小于 15 分钟的设置仅在前台生效。
  Future<void> updateBackgroundSync({required int minutes, required bool enabled}) async {
    if (kIsWeb) return;
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      await Workmanager().initialize(callbackDispatcher);
      await Workmanager().cancelByUniqueName(backgroundSyncTask);
      if (!enabled) {
        debugPrint('Background sync disabled');
        return;
      }
      await Workmanager().registerPeriodicTask(
        backgroundSyncTask,
        backgroundSyncTask,
        frequency: Duration(minutes: minutes.clamp(15, 1440)),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      );
    } catch (e) {
      debugPrint('Background sync schedule failed: $e');
    }
    // Android：原生 WorkManager Worker 执行完整三方同步（启动无界面引擎，注册了系统账号通道）
    if (Platform.isAndroid) {
      try {
        await SystemAccountBridge.instance
            .scheduleBackgroundSync(minutes: minutes, enabled: enabled);
      } catch (e) {
        debugPrint('Native background sync schedule failed: $e');
      }
    }
  }

  /// v0.2.0：中介模式下不再维护独立闹钟；仅在出现待裁决差异时提示用户进入审阅。
  Future<void> scheduleUpcomingAlarms() async {
    try {
      final enabled = await AppDatabase.instance.getSetting('notifications_enabled', '1');
      if (enabled != '1') return;
      final conflicts = await AppDatabase.instance.getPendingConflicts();
      if (conflicts.isEmpty) return;
      await initForBackground();
      await _plugin.show(
        20202,
        'SQTaks · 待裁决差异',
        '有 ${conflicts.length} 条系统与远端同时修改的内容，请在差异审阅中确认保留来源',
        _notificationDetails(highPriority: false),
        payload: 'conflicts',
      );
    } catch (e) {
      debugPrint('conflict notification skipped: $e');
    }
  }

  Future<String?> showTestNotification() async {
    try {
      await init();
      final details = _notificationDetails(highPriority: true);
      if (!kIsWeb && Platform.isWindows) {
        await _plugin.show(
          999999,
          '神奇日程 · 通知测试',
          '锁屏通知与定时提醒已就绪',
          details,
          payload: 'test',
        );
      } else {
        await _plugin.zonedSchedule(
          999999,
          '神奇日程 · 通知测试',
          '锁屏通知与定时提醒已就绪',
          tz.TZDateTime.now(tz.local).add(const Duration(seconds: 2)),
          details,
          payload: 'test',
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        );
      }
      return null;
    } catch (e) {
      return '$e';
    }
  }

  NotificationDetails _notificationDetails({required bool highPriority}) {
    const darwin = DarwinNotificationDetails(
      presentAlert: true, presentBadge: true, presentSound: true,
      interruptionLevel: InterruptionLevel.timeSensitive,
    );
    const windows = WindowsNotificationDetails(
      duration: WindowsNotificationDuration.long,
      scenario: WindowsNotificationScenario.urgent,
    );
    return NotificationDetails(
      android: AndroidNotificationDetails(
        highPriority ? _channelIdHigh : _channelId,
        highPriority ? '锁屏重要提醒' : '日程与任务提醒',
        channelDescription: '定时日程与任务提醒',
        importance: highPriority ? Importance.high : Importance.defaultImportance,
        priority: highPriority ? Priority.high : Priority.defaultPriority,
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.event,
        icon: '@mipmap/ic_launcher',
      ),
      iOS: darwin,
      macOS: darwin,
      windows: windows,
    );
  }

}
