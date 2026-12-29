import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/sync/conflict_resolver.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';
import 'v008_system_account_test.dart' as helpers;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = Directory.systemTemp.createTempSync('sqtasks_v020_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    await AppDatabase.instance.database;
  });

  setUp(() async {
    await AppDatabase.instance.clearAllItems();
    await AppDatabase.instance.clearAllContacts();
    for (final a in await AppDatabase.instance.getSyncAccounts()) {
      await AppDatabase.instance.deleteSyncAccount(a['id'] as String);
    }
    final db = await AppDatabase.instance.database;
    await db.delete('conflict_reviews');
    await AppDatabase.instance.upsertSyncAccount({
      'id': 'acc1',
      'protocol': 'caldav',
      'display_name': '测试账户',
      'base_url': 'https://nas.example.com/caldav/u/',
      'username': 'u',
      'secret_ref': 'sync_secret_acc1',
      'enabled': 1,
      'allow_self_signed': 1,
    });
  });

  test('冲突审阅队列：同一 uid+etag 不重复入队，逐条裁决与批量裁决', () async {
    final db = AppDatabase.instance;
    final local = ScheduleItem.create(
      kind: ItemKind.event,
      title: '系统内容',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 30, 2),
    );
    final remote = local.copyWith(title: '远端内容', updatedAt: DateTime.now().toUtc());
    final first = await db.enqueueConflict(
      uid: local.uid,
      entity: 'item',
      accountId: 'acc1',
      remoteHref: 'https://nas.example.com/1.ics',
      remoteEtag: '"etag-1"',
      local: local.toMap(),
      remote: remote.toMap(),
    );
    final second = await db.enqueueConflict(
      uid: local.uid,
      entity: 'item',
      accountId: 'acc1',
      remoteHref: 'https://nas.example.com/1.ics',
      remoteEtag: '"etag-1"',
      local: local.toMap(),
      remote: remote.toMap(),
    );
    expect(first, isTrue);
    expect(second, isFalse);
    expect(await db.getPendingConflicts(), hasLength(1));

    final resolver = ConflictResolver(db: db, engine: SyncEngine(secretReader: (_) async => 'pw'));
    await resolver.applyAll(ConflictChoice.keepRemote);
    expect(await db.getPendingConflicts(), isEmpty);
    expect((await db.getItemByUid(local.uid))?.title, '远端内容');

    // 联系人冲突：保留两份生成 [冲突副本]，不覆盖原联系人
    final cLocal = Contact.create(displayName: '张三', phones: const []);
    final cRemote = cLocal.copyWith(displayName: '张三（远端）');
    await db.saveContact(cLocal);
    await db.enqueueConflict(
      uid: cLocal.uid,
      entity: 'contact',
      accountId: 'acc1',
      remoteHref: 'https://nas.example.com/1.vcf',
      remoteEtag: '"etag-2"',
      local: cLocal.toMap(),
      remote: cRemote.toMap(),
    );
    await resolver.applyAll(ConflictChoice.keepBoth);
    expect(await db.getPendingConflicts(), isEmpty);
    final contacts = await db.getContacts();
    expect(contacts.any((c) => c.displayName.startsWith('[冲突副本] 张三')), isTrue);
    expect(contacts.any((c) => c.displayName == '张三'), isTrue);
  });

  test('VTODO 任务映射为系统日历事件：确定性前缀 UID、标题标记与元数据', () async {
    final fake = helpers.FakeSystemAccountBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final task = ScheduleItem.create(
      kind: ItemKind.task,
      title: '季度复盘',
      calendarId: 'tasks_work',
      dueAt: DateTime.utc(2026, 12, 30, 10),
      alarmMinutes: const [],
    );
    await AppDatabase.instance.saveItem(task);

    final r = await service.enable(contacts: false, importOther: false);
    expect(r.ok, isTrue);
    final projected = fake.pushedEvents.where(
        (e) => e['uid'] == '${SystemAccountSyncService.kTaskProjectionUidPrefix}${task.uid}');
    expect(projected, hasLength(1));
    expect(projected.single['title'], '【任务】季度复盘');
    expect(projected.single['description'], contains('[SQTaks任务]'));
    expect(projected.single['description'], contains('uid=${task.uid}'));

    // 缓存中任务保持 task 类型，不产生额外日程副本
    final items = await AppDatabase.instance.getItems();
    expect(items.where((i) => i.kind == ItemKind.task).length, 1);
    expect(items.where((i) => i.kind == ItemKind.event), isEmpty);
  });

  test('系统侧修改任务投影事件 → 回写为缓存任务（不产生新日程）', () async {
    final fake = helpers.FakeSystemAccountBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final task = ScheduleItem.create(
      kind: ItemKind.task,
      title: '待办事项',
      calendarId: 'tasks_work',
      dueAt: DateTime.utc(2026, 12, 30, 10),
      alarmMinutes: const [],
    );
    await AppDatabase.instance.saveItem(task);
    await service.enable(contacts: false, importOther: false);
    final idx = fake.systemEvents.indexWhere(
        (e) => e.uid == '${SystemAccountSyncService.kTaskProjectionUidPrefix}${task.uid}');
    expect(idx, greaterThanOrEqualTo(0));
    final prev = fake.systemEvents[idx];
    fake.systemEvents[idx] = SystemEventRow(
      uid: prev.uid,
      providerId: prev.providerId,
      title: '【任务】待办事项（系统改）',
      description: prev.description,
      location: '会议室',
      rrule: prev.rrule,
      startMs: prev.startMs,
      endMs: prev.endMs,
      allDay: prev.allDay,
      dirty: true,
    );
    final r = await service.sync(contacts: false, importOther: false);
    expect(r.eventsUpdated, 1);
    final updated = await AppDatabase.instance.getItemByUid(task.uid);
    expect(updated?.kind, ItemKind.task);
    expect(updated?.title, '待办事项（系统改）');
    expect(updated?.location, '会议室');
  });
}
