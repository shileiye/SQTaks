import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:workmanager/workmanager.dart';

import '../database/app_database.dart';
import '../models/schedule_item.dart';
import '../utils/date_utils.dart';
import '../utils/rrule.dart';

const String backgroundSyncTask = 'magic_schedule_periodic_sync';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task == backgroundSyncTask) {
      try {
        // 后台任务独立进程初始化数据库并调度提醒
        await AppDatabase.instance.database;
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

  static const _channelId = 'magic_schedule_alarms';
  static const _channelIdHigh = 'magic_schedule_lockscreen';

  Future<void> init() async {
    if (_initialized) return;
    tzdata.initializeTimeZones();
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
    } catch (_) {
      tz.setLocalLocation(tz.UTC);
    }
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
    await _plugin.initialize(settings, onDidReceiveNotificationResponse: (resp) {
      final payload = resp.payload;
      if (payload != null && payload.isNotEmpty) {
        debugPrint('Notification tapped: $payload');
      }
    });
    if (!kIsWeb && Platform.isAndroid) {
      await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestExactAlarmsPermission();
    }
    _initialized = true;
  }

  Future<void> initBackground() async {
    if (kIsWeb) return;
    if (Platform.isAndroid || Platform.isIOS) {
      await Workmanager().initialize(callbackDispatcher);
      await Workmanager().registerPeriodicTask(
        backgroundSyncTask,
        backgroundSyncTask,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
      );
    }
  }

  Future<void> scheduleUpcomingAlarms() async {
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
      final occurrences = item.rrule != null && item.rrule!.isNotEmpty
          ? RRule.parse(item.rrule!).occurrences(base, now, now.add(const Duration(days: 14)), max: 40)
          : [base];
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
            return;
          }
        }
      }
    }
  }

  Future<void> showTestNotification() async {
    await init();
    await _showAt(
      id: 999999,
      title: '神奇日程 · 通知测试',
      body: '锁屏通知与定时提醒已就绪',
      payload: 'test',
      at: tz.TZDateTime.now(tz.local).add(const Duration(seconds: 2)),
      highPriority: true,
    );
  }

  Future<void> _showAt({
    required int id,
    required String title,
    required String body,
    required String payload,
    required tz.TZDateTime at,
    bool highPriority = false,
  }) async {
    final android = AndroidNotificationDetails(
      highPriority ? _channelIdHigh : _channelId,
      highPriority ? '锁屏重要提醒' : '日程与任务提醒',
      channelDescription: '定时日程与任务提醒',
      importance: highPriority ? Importance.high : Importance.defaultImportance,
      priority: highPriority ? Priority.high : Priority.defaultPriority,
      visibility: NotificationVisibility.public,
      category: AndroidNotificationCategory.event,
      icon: '@mipmap/ic_launcher',
    );
    const darwin = DarwinNotificationDetails(
      presentAlert: true, presentBadge: true, presentSound: true,
      interruptionLevel: InterruptionLevel.timeSensitive,
    );
    await _plugin.zonedSchedule(
      id,
      title,
      body,
      at,
      NotificationDetails(android: android, iOS: darwin, macOS: darwin),
      payload: payload,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      matchDateTimeComponents: null,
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
