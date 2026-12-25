import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:workmanager/workmanager.dart';

import '../database/app_database.dart';
import '../models/schedule_item.dart';
import '../sync/sync_engine.dart';
import '../utils/date_utils.dart';
import '../utils/rrule.dart';

const String backgroundSyncTask = 'magic_schedule_periodic_sync';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task == backgroundSyncTask) {
      try {
        // 后台任务独立进程初始化数据库，先拉取远端变更再调度提醒
        await AppDatabase.instance.database;
        final autoEnabled = await AppDatabase.instance.getSetting('auto_sync_enabled', '1');
        if (autoEnabled == '1') {
          try {
            await SyncEngine().syncAll();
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
    if (Platform.isAndroid || Platform.isIOS) {
      int minutes = 15;
      try {
        final raw = await AppDatabase.instance.getSetting('sync_interval_minutes', '15');
        minutes = (int.tryParse(raw) ?? 15).clamp(15, 1440);
      } catch (_) {}
      await Workmanager().initialize(callbackDispatcher);
      await Workmanager().registerPeriodicTask(
        backgroundSyncTask,
        backgroundSyncTask,
        frequency: Duration(minutes: minutes),
        constraints: Constraints(networkType: NetworkType.connected),
      );
    }
  }

  Future<void> scheduleUpcomingAlarms() async {
    // 任意调用路径（含后台 isolate）都先确保时区与插件已就绪
    await initForBackground();
    final enabled = await AppDatabase.instance.getSetting('notifications_enabled', '1');
    if (enabled != '1') return;
    try {
      await _plugin.cancelAll();
    } catch (e) {
      debugPrint('Notification plugin unavailable: $e');
      return;
    }
    final now = DateTime.now();
    final items = await AppDatabase.instance.getItems(from: now, to: now.add(const Duration(days: 14)));
    final privacy = await AppDatabase.instance.getSetting('lockscreen_detail', 'full');
    var scheduled = 0;
    for (final item in items) {
      final base = item.kind == ItemKind.event ? item.startAt : (item.startAt ?? item.dueAt);
      if (base == null) continue;
      final baseLocal = base.toLocal();
      final occurrences = item.rrule != null && item.rrule!.isNotEmpty
          ? RRule.parse(item.rrule!)
              .occurrences(DateTime(baseLocal.year, baseLocal.month, baseLocal.day), now,
                  now.add(const Duration(days: 14)), max: 40)
              .map((d) => item.allDay
                  ? d
                  : DateTime(d.year, d.month, d.day, baseLocal.hour, baseLocal.minute,
                      baseLocal.second))
              .toList()
          : [baseLocal];
      for (final m in item.alarmMinutes) {
        for (final occ in occurrences) {
          final fireAt = occ.subtract(Duration(minutes: m));
          if (!fireAt.isAfter(now) || scheduled >= 180) continue;
          final body = privacy == 'private'
              ? '您有一条新的日程提醒'
              : '${DateUtilsX.hm(occ)} · ${item.location.isEmpty ? item.title : '${item.title} · ${item.location}'}';
          try {
            await _showAt(
              id: _stableId(item.uid, m, occ),
              title: m == 0 ? item.title : '${item.title} · 提前 $m 分钟',
              body: body,
              payload: item.uid,
              at: tz.TZDateTime.from(fireAt, tz.local),
              highPriority: true,
            );
            scheduled++;
          } catch (e) {
            debugPrint('Schedule notification skipped: $e');
            continue;
          }
        }
      }
    }
  }

  /// 发送立即通知用于验证系统权限与锁屏展示；返回错误信息（成功返回 null）。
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

  Future<void> _showAt({
    required int id,
    required String title,
    required String body,
    required String payload,
    required tz.TZDateTime at,
    bool highPriority = false,
  }) async {
    await _plugin.zonedSchedule(
      id,
      title,
      body,
      at,
      _notificationDetails(highPriority: highPriority),
      payload: payload,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      matchDateTimeComponents: null,
    );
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

  int _stableId(String uid, int minute, DateTime occ) {
    var h = 0;
    final s = '$uid-$minute-${DateUtilsX.ymd(occ)}-${occ.hour}';
    for (final c in s.codeUnits) {
      h = ((h << 5) - h + c) & 0x3fffffff;
    }
    return h == 0 ? 1 : h;
  }
}
