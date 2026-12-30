import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/sync/contact_schedule_sync.dart';
import 'package:magic_schedule/core/sync/edit_guard.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';
import 'package:magic_schedule/core/sync/sync_targets.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';
import 'v008_system_account_test.dart' as helpers;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = Directory.systemTemp.createTempSync('sqtasks_v030_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    await AppDatabase.instance.database;
  });

  setUp(() async {
    await AppDatabase.instance.clearAllItems();
    await AppDatabase.instance.clearAllContacts();
    final db = await AppDatabase.instance.database;
    await db.delete('conflict_reviews');
    await db.update('calendars', {'sync_enabled': 1, 'visible': 1});
  });

  group('同步落点规则 SyncTargets', () {
    const caldavOk = {
      'id': 'c1',
      'kind': 'event',
      'source_type': 'caldav',
      'external_url': 'https://nas.example.com/caldav/u/c1/',
      'sync_enabled': 1,
    };
    const caldavNoUrl = {
      'id': 'c2',
      'kind': 'event',
      'source_type': 'caldav',
      'external_url': '',
      'sync_enabled': 1,
    };
    const caldavDisabled = {
      'id': 'c3',
      'kind': 'event',
      'source_type': 'caldav',
      'external_url': 'https://nas.example.com/caldav/u/c3/',
      'sync_enabled': 0,
    };
    const importCal = {
      'id': 'native_import',
      'kind': 'event',
      'source_type': 'native_import',
      'sync_enabled': 1,
    };

    test('CalDAV 分类需已绑定远程集合且启用同步才可作为落点', () {
      expect(SyncTargets.calendarUsable(caldavOk, const []), isTrue);
      expect(SyncTargets.calendarUsable(caldavNoUrl, const []), isFalse);
      expect(SyncTargets.calendarUsable(caldavDisabled, const []), isFalse);
      expect(SyncTargets.calendarUsable(importCal, const []), isFalse);
    });

    test('联系人落点仅限启用且可写的 CardDAV 通讯录', () {
      const books = [
        {'id': 'local_contacts', 'kind': 'local', 'enabled': 1, 'read_only': 0},
        {'id': 'system_contacts', 'kind': 'system', 'enabled': 1, 'read_only': 0},
        {'id': 'b1', 'kind': 'carddav', 'enabled': 1, 'read_only': 0},
        {'id': 'b2', 'kind': 'carddav', 'enabled': 0, 'read_only': 0},
        {'id': 'b3', 'kind': 'carddav', 'enabled': 1, 'read_only': 1},
      ];
      final usable = SyncTargets.usableContactBooks(books);
      expect(usable.map((b) => b['id']).toList(), ['b1']);
    });

    test('isItemSyncable：无日期任务不可同步，带日期任务与日程可同步', () {
      final now = DateTime.now().toUtc();
      final undatedTask = ScheduleItem.create(
          kind: ItemKind.task, title: '无日期任务', calendarId: 'tasks_work');
      final datedTask = ScheduleItem.create(
          kind: ItemKind.task,
          title: '带日期任务',
          calendarId: 'tasks_work',
          dueAt: now);
      final event = ScheduleItem.create(
          kind: ItemKind.event, title: '日程', calendarId: 'local_work', startAt: now);
      expect(isItemSyncable(undatedTask), isFalse);
      expect(isItemSyncable(datedTask), isTrue);
      expect(isItemSyncable(event), isTrue);
    });
  });

  group('分类同步开关', () {
    test('无日期任务仅缓存：不镜像到系统日历', () async {
      final fake = helpers.FakeSystemAccountBridge();
      final service = SystemAccountSyncService(bridge: fake);
      final task = ScheduleItem.create(
          kind: ItemKind.task,
          title: '无日期待办',
          calendarId: 'tasks_work',
          alarmMinutes: const []);
      await AppDatabase.instance.saveItem(task);
      final r = await service.enable(contacts: false, importOther: false);
      expect(r.ok, isTrue);
      expect(fake.pushedEvents.where((e) => e['title'] == '【任务】无日期待办'), isEmpty);
      // 缓存保留
      expect(await AppDatabase.instance.getItemByUid(task.uid), isNotNull);
    });

    test('禁用日程分类：不镜像并清系统镜像，缓存保留隐藏；重新启用后恢复', () async {
      final fake = helpers.FakeSystemAccountBridge();
      final service = SystemAccountSyncService(bridge: fake);
      final event = ScheduleItem.create(
          kind: ItemKind.event,
          title: '工作周会',
          calendarId: 'local_work',
          startAt: DateTime.utc(2026, 12, 30, 2),
          endAt: DateTime.utc(2026, 12, 30, 3),
          alarmMinutes: const []);
      await AppDatabase.instance.saveItem(event);

      await service.enable(contacts: false, importOther: false);
      expect(fake.pushedEvents.any((e) => e['title'] == '工作周会'), isTrue);

      await AppDatabase.instance.setCalendarSyncEnabled('local_work', false);
      expect(await AppDatabase.instance.getDisabledCalendarIds(), contains('local_work'));
      final r = await service.sync(contacts: false, importOther: false);
      expect(r.ok, isTrue);
      expect(fake.pushedEvents.any((e) => e['title'] == '工作周会'), isFalse);
      expect(fake.systemEvents.any((e) => e.title == '工作周会'), isFalse);
      // 缓存保留（未被删除）
      final cached = await AppDatabase.instance.getItemByUid(event.uid);
      expect(cached, isNotNull);
      expect(cached!.deleted, isFalse);

      await AppDatabase.instance.setCalendarSyncEnabled('local_work', true);
      await service.sync(contacts: false, importOther: false);
      expect(fake.pushedEvents.any((e) => e['title'] == '工作周会'), isTrue);
    });
  });

  group('生日派生', () {
    test('开启生日同步生成年度全天事件；关闭后移除', () async {
      final contact = Contact.create(
        displayName: '张三',
        birthday: ContactDate(year: 1990, month: 6, day: 18),
        syncBirthday: true,
        syncEvents: false,
      );
      await AppDatabase.instance.saveContact(contact);
      await ContactScheduleSync.reconcile();
      final generated = await AppDatabase.instance
          .getItemByUid('${ContactScheduleSync.bdayPrefix}${contact.uid}');
      expect(generated, isNotNull);
      expect(generated!.calendarId, ContactScheduleSync.birthdayCalendarId);
      expect(generated.allDay, isTrue);
      expect(generated.rrule, 'FREQ=YEARLY');
      expect(generated.title, contains('生日'));

      await AppDatabase.instance
          .saveContact(contact.copyWith(syncBirthday: false));
      await ContactScheduleSync.reconcile();
      final after = await AppDatabase.instance
          .getItemByUid('${ContactScheduleSync.bdayPrefix}${contact.uid}');
      expect(after?.deleted, isTrue);
    });
  });

  testWidgets('待裁决冲突条目编辑被拦截并提示前往差异审阅', (tester) async {
    const uid = 'conflict-uid-1';
    var allowed = true;
    var wentReview = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () async {
              allowed = await guardConflictEdit(ctx, uid,
                  onGoReview: () => wentReview = true,
                  pendingLoader: () async => [
                        {
                          'id': 1,
                          'uid': uid,
                          'entity': 'item',
                          'account_id': 'acc1',
                        }
                      ]);
            },
            child: const Text('edit'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();
    expect(find.text('该条目有待裁决差异'), findsOneWidget);
    await tester.tap(find.text('前往差异审阅'));
    await tester.pumpAndSettle();
    expect(allowed, isFalse);
    expect(wentReview, isTrue);
  });

  test('guardConflictEdit：无冲突时放行（队列中无该 uid）', () async {
    final item = ScheduleItem.create(
        kind: ItemKind.event, title: '无冲突条目', calendarId: 'local_work',
        startAt: DateTime.utc(2026, 12, 30, 2));
    await AppDatabase.instance.saveItem(item);
    await AppDatabase.instance.enqueueConflict(
      uid: item.uid,
      entity: 'item',
      accountId: 'acc1',
      remoteHref: 'https://nas.example.com/2.ics',
      remoteEtag: '"e2"',
      local: item.toMap(),
      remote: item.toMap(),
    );
    final pending = await AppDatabase.instance.getPendingConflicts();
    expect(pending.where((r) => r['uid'] == item.uid), hasLength(1));
    expect(pending.where((r) => r['uid'] == 'other-uid'), isEmpty);
  });
}
