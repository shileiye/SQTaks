import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/providers/sync_controller.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';

class _FakeEngine extends SyncEngine {
  int calls = 0;
  @override
  Future<SyncResult> syncAccount(Map<String, Object?> account) async {
    calls++;
    return SyncResult(account['display_name'] as String? ?? 'fake', pulled: 0, pushed: 1);
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = Directory.systemTemp.createTempSync('sqtasks_realtime_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllItems();
    await AppDatabase.instance.clearAllContacts();
    for (final a in await AppDatabase.instance.getSyncAccounts()) {
      await AppDatabase.instance.deleteSyncAccount(a['id'] as String);
    }
    await AppDatabase.instance.upsertSyncAccount({
      'id': 'rt_caldav',
      'protocol': 'caldav',
      'display_name': '实时同步测试',
      'base_url': 'https://nas.example.com:5001/caldav/u/',
      'username': 'u',
      'secret_ref': 'sync_secret_rt_caldav',
      'enabled': 1,
      'allow_self_signed': 1,
    });
  });

  test('实时模式：缓存写入触发防抖后同步到远端账户', () async {
    final fake = _FakeEngine();
    final container = ProviderContainer(overrides: [syncEngineProvider.overrideWithValue(fake)]);
    addTearDown(container.dispose);
    await AppDatabase.instance.setSetting('sync_mode', 'realtime');
    final item = ScheduleItem.create(
      kind: ItemKind.event,
      title: '实时同步验证',
      calendarId: 'caldav_demo',
      startAt: DateTime.utc(2026, 12, 25, 2),
      endAt: DateTime.utc(2026, 12, 25, 3),
      alarmMinutes: const [],
    );
    await AppDatabase.instance.saveItem(item);
    container.read(syncControllerProvider.notifier).triggerRealtime();
    await Future<void>.delayed(const Duration(milliseconds: 650));
    expect(fake.calls, 1);
    await container.read(syncControllerProvider.notifier).flushRealtime();
  });

  test('定时模式：触发实时同步被忽略，仅手动同步推送', () async {
    await AppDatabase.instance.setSetting('sync_mode', 'scheduled');
    addTearDown(() => AppDatabase.instance.setSetting('sync_mode', 'realtime'));
    final fake = _FakeEngine();
    final container = ProviderContainer(overrides: [syncEngineProvider.overrideWithValue(fake)]);
    addTearDown(container.dispose);
    final item = ScheduleItem.create(
      kind: ItemKind.task,
      title: '定时同步验证',
      calendarId: 'caldav_demo',
      dueAt: DateTime.utc(2026, 12, 26, 10),
      alarmMinutes: const [],
    );
    await AppDatabase.instance.saveItem(item);
    container.read(syncControllerProvider.notifier).triggerRealtime();
    await Future<void>.delayed(const Duration(milliseconds: 650));
    expect(fake.calls, 0);
    await container.read(syncControllerProvider.notifier).syncAll();
    expect(fake.calls, greaterThanOrEqualTo(1));
  });
}
