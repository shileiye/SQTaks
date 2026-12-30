import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';

/// 内存版系统账号桥：模拟 Android 侧 ContactsProvider / CalendarProvider 行为。
class FakeSystemAccountBridge implements SystemAccountBridge {
  Set<String> deletedEventUids = const <String>{};
  @override
  Future<Set<String>> pullDeletedEventUids() async => deletedEventUids;

  Set<String> deletedSourceIds = <String>{};
  @override
  bool get isSupported => true;
  bool accountExists = false;
  String accountName = kSystemAccountName;
  int _nextId = 900;
  final Map<String, String> contactIds = {};
  List<Map<String, Object?>> pushedContacts = [];
  List<SystemContactRow> systemContacts = [];
  List<Map<String, Object?>> pushedEvents = [];
  List<SystemEventRow> systemEvents = [];
  List<SystemEventRow> otherEvents = [];
  List<SystemContactRow> otherContacts = [];
  int ackContactsCalls = 0;
  int ackEventsCalls = 0;

  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}

  @override
  Future<SystemAccountStatus> status() async => SystemAccountStatus(
        supported: true,
        accountExists: accountExists,
        accountName: accountName,
        contactsCount: systemContacts.length,
        eventsCount: systemEvents.length,
        contactsSyncable: accountExists,
        calendarSyncable: accountExists,
        autoSync: accountExists,
      );

  @override
  Future<SystemAccountStatus> ensureAccount({
    String accountName = kSystemAccountName,
    int periodSeconds = 0,
  }) async {
    this.accountName = accountName;
    accountExists = true;
    return status();
  }

  @override
  Future<void> updatePeriodicSync(int minutes) async {}
  @override
  Future<void> scheduleBackgroundSync({required int minutes, required bool enabled}) async {}

  @override
  Future<void> removeAccount() async {
    accountExists = false;
    contactIds.clear();
    pushedContacts = [];
    systemContacts = [];
    pushedEvents = [];
    systemEvents = [];
  }

  @override
  Future<Map<String, String>> pushContacts(List<Map<String, Object?>> contacts) async {
    pushedContacts = contacts;
    final rows = <SystemContactRow>[];
    for (final c in contacts) {
      final uid = c['uid'] as String;
      final pid = contactIds.putIfAbsent(uid, () => '${_nextId++}');
      List<ContactValue> values(Object? v) => [
            if (v is List)
              for (final e in v.whereType<Map>())
                ContactValue(e['value'].toString(), type: e['type'].toString()),
          ];
      rows.add(SystemContactRow(
        sourceId: uid,
        providerId: pid,
        displayName: c['displayName'] as String? ?? '',
        givenName: c['givenName'] as String? ?? '',
        familyName: c['familyName'] as String? ?? '',
        phones: values(c['phones']),
        emails: values(c['emails']),
        company: c['company'] as String? ?? '',
        title: c['title'] as String? ?? '',
        note: c['note'] as String? ?? '',
        birthday: ContactDate.parseVCard(c['birthday'] as String?),
      ));
    }
    systemContacts = rows;
    return {for (final e in contactIds.entries) e.key: e.value};
  }

  @override
  Future<List<SystemContactRow>?> pullContacts() async => systemContacts;

  @override
  Future<List<SystemContactRow>> pullOtherContacts() async => otherContacts;
  @override
  Future<Map<String, String>?> createSystemContact(
    Map<String, Object?> contact, {String? accountName, String? accountType}) async => null;
  @override
  Future<bool> updateSystemContact(String rawContactId, Map<String, Object?> contact) async => false;
  @override
  Future<bool> deleteSystemContact(String rawContactId) async => false;

  @override
  Future<Set<String>> pullDeletedContactSourceIds() async => deletedSourceIds;

  @override
  Future<void> ackContacts() async => ackContactsCalls++;

  @override
  Future<void> pushEvents(List<Map<String, Object?>> events) async {
    pushedEvents = events;
    final rows = <SystemEventRow>[];
    for (final e in events) {
      rows.add(SystemEventRow(
        uid: e['uid'] as String,
        providerId: '${_nextId++}',
        title: e['title'] as String? ?? '',
        description: e['description'] as String? ?? '',
        location: e['location'] as String? ?? '',
        rrule: e['rrule'] as String? ?? '',
        startMs: (e['startMs'] as num?)?.toInt(),
        endMs: (e['endMs'] as num?)?.toInt(),
        allDay: e['allDay'] == true,
      ));
    }
    systemEvents = rows;
  }

  @override
  Future<List<SystemEventRow>> pullEvents() async => systemEvents;

  @override
  Future<List<SystemEventRow>> pullOtherEvents({required int fromMs, required int toMs}) async =>
      otherEvents;

  @override
  Future<void> ackEvents() async => ackEventsCalls++;

  @override
  Future<bool> consumePending() async => false;

  @override
  Future<void> requestSync() async {}

  @override
  Future<void> openAppSettings() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v008_sysacc_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await AppDatabase.instance.database;
  });

  setUp(() async {
    await AppDatabase.instance.clearAllContacts();
    await AppDatabase.instance.clearAllItems();
    final states = await AppDatabase.instance.getSyncStates(
        SystemAccountSyncService.calendarStateAccountId);
    for (final s in states) {
      await AppDatabase.instance.deleteSyncState(
          SystemAccountSyncService.calendarStateAccountId, s['item_uid'] as String);
    }
    final cal = await AppDatabase.instance.getCalendar(kNativeImportCalendarId);
    if (cal != null) await AppDatabase.instance.deleteCalendar(kNativeImportCalendarId, deleteItems: false);
  });

  test('系统账号：联系人双向同步（新增/修改/删除传播）', () async {
    final fake = FakeSystemAccountBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final db = AppDatabase.instance;

    final local = Contact.create(
      displayName: '本地甲',
      phones: const [ContactValue('13800000001', type: 'cell')],
    );
    await db.saveContact(local);

    final r1 = await service.enable(calendar: false, importOther: false);
    expect(r1.ok, isTrue);
    expect(fake.accountExists, isTrue);
    expect(fake.accountName, kSystemAccountName);
    expect(fake.pushedContacts.any((c) => c['uid'] == local.uid), isTrue);
    var contacts = await db.getContacts();
    expect(contacts.single.nativeSyncHash, isNotNull);
    expect(contacts.single.bookIds, isEmpty); // v0.3.4：不再归属「系统通讯录」占位通讯录

    // 系统侧新增联系人（在神奇日程账号下直接新建，SOURCE_ID 为空）
    fake.systemContacts.add(SystemContactRow(
      sourceId: '',
      providerId: '8001',
      displayName: '系统乙',
      phones: const [ContactValue('13900000002')],
      updatedAt: DateTime.now().add(const Duration(minutes: 1)).millisecondsSinceEpoch,
    ));
    // 防止 pushContacts 覆盖掉系统新增：先手动跑一次仅拉取阶段的同步（push 会按全量重建）
    // 这里直接修改 systemContacts 后在 push 前拉取，由 _syncContacts 先 pull 再 push
    final r2 = await service.sync(calendar: false, importOther: false);
    expect(r2.contactsPulled, 1);
    contacts = await db.getContacts();
    expect(contacts.length, 2);
    expect(contacts.any((c) => c.displayName == '系统乙'), isTrue);
    expect(fake.pushedContacts.length, 2);

    // 系统侧修改「本地甲」
    final idx = fake.systemContacts.indexWhere((c) => c.sourceId == local.uid);
    final before = fake.systemContacts[idx];
    fake.systemContacts[idx] = SystemContactRow(
      sourceId: before.sourceId,
      providerId: before.providerId,
      displayName: '本地甲改',
      phones: before.phones,
      updatedAt: DateTime.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch,
    );
    final r3 = await service.sync(calendar: false, importOther: false);
    expect(r3.contactsUpdated, 1);
    final after = (await db.getContacts()).firstWhere((c) => c.uid == local.uid);
    expect(after.displayName, '本地甲改');

    // 系统侧删除「系统乙」
    final sysYi = (await db.getContacts()).firstWhere((c) => c.displayName == '系统乙');
    fake.systemContacts.removeWhere((c) => c.sourceId == sysYi.uid);
    final r4 = await service.sync(calendar: false, importOther: false);
    expect(r4.contactsDeleted, 1);
    final remaining = await db.getContacts();
    expect(remaining.length, 1);
    expect(remaining.single.uid, local.uid);
    expect(await db.getContactByUid(sysYi.uid), isNotNull); // 软删除保留记录
    final deletedRow = await db.getContactByUid(sysYi.uid);
    expect(deletedRow!.deleted, isTrue);
    expect(fake.ackContactsCalls, greaterThan(0));
  });

  test('系统账号：日程双向同步（推送/系统新建/系统修改/系统删除）', () async {
    final fake = FakeSystemAccountBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final db = AppDatabase.instance;

    final localEvent = ScheduleItem.create(
      kind: ItemKind.event,
      title: '本地会议',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 26, 2),
      endAt: DateTime.utc(2026, 12, 26, 3),
    );
    await db.saveItem(localEvent);
    final task = ScheduleItem.create(
      kind: ItemKind.task,
      title: '本地任务',
      calendarId: 'tasks_work',
      dueAt: DateTime.utc(2026, 12, 26, 10),
    );
    await db.saveItem(task);

    final r0 = await service.enable(contacts: false, importOther: false);
    expect(r0.ok, isTrue);
    expect(fake.pushedEvents.any((e) => e['uid'] == localEvent.uid), isTrue);
    expect(fake.pushedEvents.any((e) => e['uid'] == task.uid), isFalse);

    // 系统侧新建日程
    fake.systemEvents.add(SystemEventRow(
      uid: '',
      providerId: '7001',
      title: '系统新建日程',
      startMs: DateTime.utc(2026, 12, 27, 1).millisecondsSinceEpoch,
      endMs: DateTime.utc(2026, 12, 27, 2).millisecondsSinceEpoch,
      dirty: true,
    ));
    final r1 = await service.sync(contacts: false, importOther: false);
    expect(r1.eventsPulled, 1);
    var items = await db.getItems();
    final pulled = items.firstWhere((i) => i.title == '系统新建日程');
    expect(pulled.calendarId, 'local_work');
    expect(pulled.uid, 'sysacc_event_7001');

    // 系统侧修改「本地会议」
    final idx = fake.systemEvents.indexWhere((e) => e.uid == localEvent.uid);
    final prev = fake.systemEvents[idx];
    fake.systemEvents[idx] = SystemEventRow(
      uid: prev.uid,
      providerId: prev.providerId,
      title: '本地会议（系统改）',
      description: prev.description,
      location: prev.location,
      rrule: prev.rrule,
      startMs: prev.startMs,
      endMs: prev.endMs,
      allDay: prev.allDay,
      dirty: true,
    );
    final r2 = await service.sync(contacts: false, importOther: false);
    expect(r2.eventsUpdated, 1);
    expect((await db.getItemByUid(localEvent.uid))!.title, '本地会议（系统改）');

    // 系统侧删除事件
    fake.systemEvents.removeWhere((e) => e.uid == localEvent.uid);
    final r3 = await service.sync(contacts: false, importOther: false);
    expect(r3.eventsDeleted, 1);
    expect((await db.getItemByUid(localEvent.uid))!.deleted, isTrue);
    expect(fake.ackEventsCalls, greaterThan(0));
  });

  test('系统账号：导入系统其他日历（只读、按指纹跳过重复、消失后清理）', () async {
    final fake = FakeSystemAccountBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final db = AppDatabase.instance;

    final dup = ScheduleItem.create(
      kind: ItemKind.event,
      title: '重复日程',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 28, 1),
      endAt: DateTime.utc(2026, 12, 28, 2),
    );
    await db.saveItem(dup);

    fake.otherEvents = [
      SystemEventRow(
        uid: '',
        providerId: '7101',
        title: '重复日程',
        startMs: dup.startAt!.millisecondsSinceEpoch,
        endMs: dup.endAt!.millisecondsSinceEpoch,
        calendarName: '小米日历',
        accountName: 'xiaomi',
      ),
      SystemEventRow(
        uid: '',
        providerId: '7102',
        title: '小米日历日程',
        startMs: DateTime.utc(2026, 12, 29, 3).millisecondsSinceEpoch,
        endMs: DateTime.utc(2026, 12, 29, 4).millisecondsSinceEpoch,
        calendarName: '小米日历',
        accountName: 'xiaomi',
      ),
    ];

    final r = await service.sync(contacts: false, calendar: true, importOther: true);
    expect(r.ok, isTrue);
    expect(r.imported, greaterThan(0));
    expect(await db.getCalendar(kNativeImportCalendarId), isNotNull);
    final importedItems = await db.getItems(calendarIds: [kNativeImportCalendarId]);
    expect(importedItems.length, 1);
    expect(importedItems.single.title, '小米日历日程');
    expect(importedItems.single.uid, 'android_cal_7102');

    // 其他日历里的该事件被删除 → 导入条目随之清理
    fake.otherEvents.removeWhere((e) => e.providerId == '7102');
    final r2 = await service.sync(contacts: false, calendar: true, importOther: true);
    expect(r2.ok, isTrue);
    expect(await db.getItems(calendarIds: [kNativeImportCalendarId]), isEmpty);
  });

  test('系统账号：移除账号清理同步状态与系统账号', () async {
    final fake = FakeSystemAccountBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final db = AppDatabase.instance;
    await db.saveItem(ScheduleItem.create(
      kind: ItemKind.event,
      title: '移除测试',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 30, 1),
      endAt: DateTime.utc(2026, 12, 30, 2),
    ));
    await service.enable(contacts: false, importOther: false);
    expect(
        (await db.getSyncStates(SystemAccountSyncService.calendarStateAccountId)), isNotEmpty);
    await service.remove();
    expect(fake.accountExists, isFalse);
    expect(
        (await db.getSyncStates(SystemAccountSyncService.calendarStateAccountId)), isEmpty);
    // 本地数据保留
    expect((await db.getItems()).any((i) => i.title == '移除测试'), isTrue);
  });
}
