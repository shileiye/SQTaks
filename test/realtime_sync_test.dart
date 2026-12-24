import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/sync/contact_schedule_sync.dart';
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
    final dir = Directory.systemTemp.createTempSync('magic_realtime_test_');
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

  test('日程本地修改立即生效，防抖后实时同步到 CalDAV 账户', () async {
    final fake = _FakeEngine();
    final container = ProviderContainer(
      overrides: [syncEngineProvider.overrideWithValue(fake)],
    );
    addTearDown(container.dispose);
    final item = ScheduleItem.create(
      kind: ItemKind.event,
      title: '实时同步验证',
      calendarId: 'caldav_demo',
      startAt: DateTime.utc(2026, 12, 25, 2),
      endAt: DateTime.utc(2026, 12, 25, 3),
      alarmMinutes: const [],
    );
    await container.read(itemActionsProvider).save(item);
    // 本地立即生效
    expect((await AppDatabase.instance.getItemByUid(item.uid))?.title, '实时同步验证');
    // 等待防抖后实时同步
    await Future<void>.delayed(const Duration(milliseconds: 650));
    expect(fake.calls, 1);
    final state = container.read(syncControllerProvider);
    expect(state.message, contains('实时同步测试'));
    await container.read(syncControllerProvider.notifier).flushRealtime();
  });

  test('联系人保存立即生成生日日程，并触发 CardDAV 实时同步', () async {
    final fake = _FakeEngine();
    final container = ProviderContainer(
      overrides: [syncEngineProvider.overrideWithValue(fake)],
    );
    addTearDown(container.dispose);
    final contact = Contact.create(
      displayName: '实时联系人',
      birthday: const ContactDate(year: 1990, month: 8, day: 8),
    );
    await container.read(contactActionsProvider).save(contact);
    final saved = await AppDatabase.instance.getContactByUid(contact.uid);
    expect(saved, isNotNull);
    final generated = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((i) => ContactScheduleSync.isGeneratedUid(i.uid))
        .toList();
    expect(generated.any((e) => e.title == '实时联系人的生日' && e.allDay && e.rrule == 'FREQ=YEARLY'), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 650));
    expect(fake.calls, greaterThanOrEqualTo(1));
    await container.read(syncControllerProvider.notifier).flushRealtime();
  });

  test('定时同步模式：本地修改立即落库但不立即推送，手动/定时同步才推送', () async {
    await AppDatabase.instance.setSetting('sync_mode', 'scheduled');
    addTearDown(() => AppDatabase.instance.setSetting('sync_mode', 'realtime'));
    final fake = _FakeEngine();
    final container = ProviderContainer(
      overrides: [syncEngineProvider.overrideWithValue(fake)],
    );
    addTearDown(container.dispose);
    final item = ScheduleItem.create(
      kind: ItemKind.task,
      title: '定时同步验证',
      calendarId: 'caldav_demo',
      dueAt: DateTime.utc(2026, 12, 26, 10),
      alarmMinutes: const [],
    );
    await container.read(itemActionsProvider).save(item);
    expect((await AppDatabase.instance.getItemByUid(item.uid))?.title, '定时同步验证');
    await Future<void>.delayed(const Duration(milliseconds: 650));
    expect(fake.calls, 0, reason: '定时模式下修改不应立即推送');
    await container.read(syncControllerProvider.notifier).syncAll();
    expect(fake.calls, greaterThanOrEqualTo(1), reason: '手动/定时同步应推送累积变更');
  });
}
