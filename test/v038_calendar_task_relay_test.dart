import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/sync/calendar_relay.dart';
import 'package:magic_schedule/core/sync/dedupe.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';
import 'package:magic_schedule/core/sync/sync_hub.dart';
import 'package:magic_schedule/core/sync/sync_targets.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';
import 'package:magic_schedule/core/utils/ical_codec.dart';

/// v0.3.8：可注入系统删除标记（DELETED=1）、记录推送次数以检测循环的日历桥。
class _RelayBridge implements SystemAccountBridge {
  @override
  Future<Set<String>> pullDeletedEventUids() async => deletedEventUids;

  bool accountExists = true;
  int calendarId = 1;
  Set<String> deletedEventUids = <String>{};
  List<SystemEventRow> systemEvents = [];
  List<Map<String, Object?>> pushedEvents = [];
  int pushEventsCalls = 0;
  int ackEventsCalls = 0;

  @override
  bool get isSupported => true;
  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}

  @override
  Future<SystemAccountStatus> status() async => SystemAccountStatus(
        supported: true,
        accountExists: accountExists,
        contactsAccountExists: true,
        contactsPermission: true,
        calendarId: calendarId,
        calendarDisplayName: '神奇日程',
        contactsCount: 0,
        eventsCount: systemEvents.length,
        contactsSyncable: true,
        calendarSyncable: true,
        autoSync: true,
      );

  @override
  Future<SystemAccountStatus> ensureAccount({
    String accountName = kSystemAccountName,
    int periodSeconds = 0,
  }) =>
      status();

  @override
  Future<void> updatePeriodicSync(int minutes) async {}
  @override
  Future<void> scheduleBackgroundSync({required int minutes, required bool enabled}) async {}
  @override
  Future<void> removeAccount() async {}

  @override
  Future<Map<String, String>> pushContacts(List<Map<String, Object?>> contacts) async => {};
  @override
  Future<List<SystemContactRow>?> pullContacts() async => const [];
  @override
  Future<List<SystemContactRow>> pullOtherContacts() async => const [];
  @override
  Future<Set<String>> pullDeletedContactSourceIds() async => const <String>{};
  @override
  Future<void> ackContacts() async {}
  @override
  Future<Map<String, String>?> createSystemContact(
          Map<String, Object?> contact, {String? accountName, String? accountType}) async =>
      null;
  @override
  Future<bool> updateSystemContact(String rawContactId, Map<String, Object?> contact) async =>
      false;
  @override
  Future<bool> deleteSystemContact(String rawContactId) async => false;

  @override
  Future<void> pushEvents(List<Map<String, Object?>> events) async {
    pushEventsCalls++;
    pushedEvents = events;
    final want = <String, SystemEventRow>{};
    var pid = 9000;
    for (final e in events) {
      final uid = e['uid']?.toString() ?? '';
      want[uid] = SystemEventRow(
        uid: uid,
        providerId: '${pid++}',
        title: e['title']?.toString() ?? '',
        description: e['description']?.toString() ?? '',
        location: e['location']?.toString() ?? '',
        rrule: e['rrule']?.toString() ?? '',
        startMs: (e['startMs'] as num?)?.toInt(),
        endMs: (e['endMs'] as num?)?.toInt(),
        allDay: e['allDay'] == true,
      );
    }
    // 模拟系统 Provider：wanted 视为 DELETED=0，其余本地已删事件置 DELETED=1
    deletedEventUids = {
      for (final r in systemEvents)
        if (r.uid.isNotEmpty && !want.containsKey(r.uid)) r.uid,
    };
    systemEvents = want.values.toList();
  }

  @override
  Future<List<SystemEventRow>> pullEvents() async => systemEvents;
  @override
  Future<List<SystemEventRow>> pullOtherEvents({required int fromMs, required int toMs}) async =>
      const [];
  @override
  Future<void> ackEvents() async {
    ackEventsCalls++;
    deletedEventUids = <String>{};
  }
  @override
  Future<bool> consumePending() async => false;
  @override
  Future<void> requestSync() async {}
  @override
  Future<void> openAppSettings() async {}
}

http.Response _xmlResp(String body, int code, {Map<String, String>? headers}) =>
    http.Response.bytes(utf8.encode(body), code, headers: headers ?? const {});

class _FakeClient extends http.BaseClient {
  final http.Response Function(http.BaseRequest) responder;
  final List<http.BaseRequest> requests = [];
  _FakeClient(this.responder);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final r = responder(request);
    final headers = Map<String, String>.from(r.headers);
    headers.putIfAbsent('content-type', () => 'application/xml; charset=utf-8');
    return http.StreamedResponse(Stream.value(r.bodyBytes), r.statusCode, headers: headers);
  }
}

/// 共享单个 .ics 的 WebDAV 服务器。
class _FakeWebDav {
  String? ics;
  int putCount = 0;
  int getCount = 0;

  http.Response handle(http.BaseRequest req) {
    if (req.method == 'PROPFIND') {
      return _xmlResp(
        '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:"><D:response>'
        '<D:href>/cal/calendar.ics</D:href><D:propstat><D:prop>'
        '<D:getetag>"etag-$putCount"</D:getetag></D:prop></D:propstat></D:response></D:multistatus>',
        207,
      );
    }
    if (req.method == 'GET') {
      getCount++;
      return ics == null ? _xmlResp('', 404) : _xmlResp(ics!, 200);
    }
    if (req.method == 'PUT') {
      putCount++;
      ics = (req as http.Request).body;
      return _xmlResp('', 201, headers: {'etag': '"etag-$putCount"'});
    }
    return _xmlResp('', 404);
  }
}

ScheduleItem _namedEvent(String uid, String title, DateTime start, DateTime end) =>
    ScheduleItem.create(
      kind: ItemKind.event,
      title: title,
      calendarId: 'local_work',
      startAt: start,
      endAt: end,
    ).copyWith(uid: uid);

/// 单集合 CalDAV（VEVENT）假服务器，支持 PROPFIND 发现、REPORT、PUT、DELETE。
class _FakeCalDav {
  static const String basePath = '/caldav/u/';
  static const String collectionPath = '/caldav/u/work/';
  static const String displayName = '工作日程';
  String? ics;
  int putCount = 0;

  http.Response handle(http.BaseRequest req) {
    final path = req.url.path;
    if (req.method == 'PROPFIND' && path == basePath) {
      return _xmlResp(
        '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
        '<D:response><D:href>$collectionPath</D:href><D:propstat><D:prop>'
        '<D:resourcetype><C:calendar/><D:collection/></D:resourcetype>'
        '<D:displayname>$displayName</D:displayname>'
        '<C:supported-calendar-component-set><C:comp name="VEVENT"/></C:supported-calendar-component-set>'
        '<D:current-user-privilege-set><D:privilege><D:write/></D:privilege></D:current-user-privilege-set>'
        '</D:prop></D:propstat></D:response></D:multistatus>',
        207,
      );
    }
    if (req.method == 'REPORT') {
      final buf = StringBuffer(
          '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">');
      final uids = (ics ?? '')
          .split('\n')
          .where((l) => l.startsWith('UID:'))
          .map((l) => l.substring(4).trim())
          .where((s) => s.isNotEmpty)
          .toList();
      for (final uid in uids) {
        buf.write('<D:response><D:href>$collectionPath$uid.ics</D:href><D:propstat><D:prop>'
            '<D:getetag>"r1"</D:getetag><C:calendar-data><![CDATA[${ics ?? ''}]]></C:calendar-data>'
            '</D:prop></D:propstat></D:response>');
      }
      buf.write('</D:multistatus>');
      return _xmlResp(buf.toString(), 207);
    }
    if (req.method == 'PUT') {
      putCount++;
      ics = (req as http.Request).body;
      return _xmlResp('', 201, headers: {'etag': '"r$putCount"'});
    }
    if (req.method == 'DELETE') {
      ics = null;
      return _xmlResp('', 204);
    }
    return _xmlResp('', 404);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  final db = AppDatabase.instance;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v038_relay_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await db.database;
  });

  setUp(() async {
    await db.clearAllItems();
    await db.clearAllContacts();
    for (final a in await db.getSyncAccounts()) {
      await db.deleteSyncAccount(a['id'] as String);
    }
    for (final c in await db.getCalendars()) {
      await db.deleteCalendar(c['id'] as String, deleteItems: false);
    }
    final states = await db.getSyncStates(SystemAccountSyncService.calendarStateAccountId);
    for (final s in states) {
      await db.deleteSyncState(
          SystemAccountSyncService.calendarStateAccountId, s['item_uid'] as String);
    }
    await db.setSetting(SyncTargets.defaultEventCalendarSettingKey, '');
    await db.setSetting(SyncTargets.defaultTaskCalendarSettingKey, '');
  });

  test('v0.3.8：CalendarRelayCodec 投影 UID 仅任务加前缀，任务元数据往返与内容哈希一致', () {
    final event = ScheduleItem.create(
      kind: ItemKind.event,
      title: '会议',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 26, 2),
      endAt: DateTime.utc(2026, 12, 26, 3),
    );
    final task = ScheduleItem.create(
      kind: ItemKind.task,
      title: '写报告',
      calendarId: 'tasks_work',
      description: '正文说明',
      dueAt: DateTime.utc(2026, 12, 26, 10),
      priority: 3,
    );
    expect(CalendarRelayCodec.mirroredUid(event), event.uid);
    expect(CalendarRelayCodec.mirroredUid(task), 'sqtaks_task_${task.uid}');
    expect(CalendarRelayCodec.cacheUid('sqtaks_task_${task.uid}'), task.uid);
    expect(CalendarRelayCodec.isTaskProjectionUid('sqtaks_task_${task.uid}'), isTrue);

    final desc = CalendarRelayCodec.taskDescription(task);
    final meta = CalendarRelayCodec.parseTaskMeta(desc);
    expect(meta.status, ItemStatus.todo);
    expect(meta.priority, 3);
    expect(CalendarRelayCodec.stripTaskDescription(desc), '正文说明');
    // 修改系统侧元数据后仍可解析回状态/优先级
    final changed = CalendarRelayCodec.parseTaskMeta(
        '[SQTaks任务] uid=${task.uid};status=done;priority=1\n正文说明');
    expect(changed.status, ItemStatus.done);
    expect(changed.priority, 1);

    // 内容哈希稳定且比较函数一致
    expect(itemContentHash(task), itemContentHash(task.copyWith(title: '写报告')));
    expect(itemContentHash(task), isNot(itemContentHash(event)));
    expect(sameItemContent(event, event.copyWith(updatedAt: DateTime.utc(2030))), isTrue);
    expect(sameItemContent(event, event.copyWith(title: '改名')), isFalse);
    // 桌面原生日历忽略 allDay / RRULE 两项（相同时间点下哈希一致）
    const hashArgs = (
      title: '会议',
      description: '',
      location: '',
      startMs: 1000,
      endMs: 2000,
      allDay: false,
      rrule: '',
    );
    expect(
      CalendarRelayCodec.eventHash(
        title: hashArgs.title,
        description: hashArgs.description,
        location: hashArgs.location,
        startMs: hashArgs.startMs,
        endMs: hashArgs.endMs,
        allDay: hashArgs.allDay,
        rrule: hashArgs.rrule,
        includeAllDay: false,
        includeRRule: false,
      ),
      CalendarRelayCodec.eventHash(
        title: hashArgs.title,
        description: hashArgs.description,
        location: hashArgs.location,
        startMs: hashArgs.startMs,
        endMs: hashArgs.endMs,
        allDay: true,
        rrule: 'FREQ=DAILY',
        includeAllDay: false,
        includeRRule: false,
      ),
    );
    // 系统账号完整哈希区分 RRULE
    expect(
      CalendarRelayCodec.itemHash(event),
      isNot(CalendarRelayCodec.itemHash(event.copyWith(rrule: 'FREQ=DAILY'))),
    );
  });

  test('v0.3.8：应用内修改日程 → 系统 + 远端，且无反向循环（连续同步不再推送）', () async {
    const accountId = 'acc_cal';
    const calId = 'caldav_acc_cal_work_event';
    await db.upsertSyncAccount({
      'id': 'native1',
      'protocol': 'native',
      'display_name': '系统账号',
      'secret_ref': 'sync_secret_native1',
      'enabled': 1,
    });
    await db.upsertSyncAccount({
      'id': accountId,
      'protocol': 'caldav',
      'provider': 'generic',
      'display_name': 'CalDAV',
      'base_url': 'https://nas.example.com/caldav/u/',
      'username': 'u',
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    });
    await db.upsertCalendar({
      'id': calId,
      'name': '工作日程',
      'kind': 'event',
      'source_type': 'caldav',
      'source_account': accountId,
      'external_url': 'https://nas.example.com/caldav/u/work/',
      'color_hex': '#2563EB',
      'sync_enabled': 1,
      'visible': 1,
    });

    final server = _FakeCalDav();
    final client = _FakeClient(server.handle);

    final bridge = _RelayBridge();
    final service = SystemAccountSyncService(bridge: bridge, db: db);
    final engine = SyncEngine(client: client, secretReader: (_) async => 'pw');
    final hub = SyncHub(engine: engine, db: db, bridge: bridge, systemService: service);

    // 应用内新建日程（默认应落在远程 CalDAV 分类）
    final item = ScheduleItem.create(
      kind: ItemKind.event,
      title: '三方日程',
      calendarId: calId,
      startAt: DateTime.utc(2026, 12, 26, 2),
      endAt: DateTime.utc(2026, 12, 26, 3),
    );
    await db.saveItem(item);

    final report = await hub.run(includeSystem: true, includeRemote: true, importOther: false, lock: false);
    expect(bridge.pushedEvents.any((e) => e['uid'] == item.uid), isTrue,
        reason: '应用内新建应镜像到系统日历');
    expect(server.ics, isNotNull, reason: '应用内新建应推送到远端 CalDAV；errors=${report.errors} requests=${client.requests.map((r) => '${r.method} ${r.url.path}').toList()}');
    expect(server.ics!, contains('三方日程'), reason: '应用内新建应推送到远端 CalDAV');
    final pushesAfterFirst = bridge.pushEventsCalls;
    final putsAfterFirst = server.putCount;

    // 再次同步：内容一致，不应重复写系统或远端（防循环）
    await hub.run(includeSystem: true, includeRemote: true, importOther: false, lock: false);
    expect(bridge.pushEventsCalls, pushesAfterFirst,
        reason: '无变化时不重复 pushEvents，避免系统→应用回声循环');
    expect(server.putCount, putsAfterFirst,
        reason: '无变化时不重复 PUT 远端，避免远端→应用回声循环');

    // 应用内修改标题 → 传播到系统与远端，随后稳定收敛
    await db.saveItem((await db.getItemByUid(item.uid))!.copyWith(
          title: '三方日程（改）',
          updatedAt: DateTime.now().toUtc(),
        ));
    await hub.run(includeSystem: true, includeRemote: true, importOther: false, lock: false);
    expect(bridge.pushedEvents.any((e) => e['title'] == '三方日程（改）'), isTrue);
    expect(server.ics!, contains('三方日程（改）'));
    final pushesAfterEdit = bridge.pushEventsCalls;
    final putsAfterEdit = server.putCount;
    await hub.run(includeSystem: true, includeRemote: true, importOther: false, lock: false);
    expect(bridge.pushEventsCalls, pushesAfterEdit, reason: '修改传播后应收敛，不再重复写系统');
    expect(server.putCount, putsAfterEdit, reason: '修改传播后应收敛，不再重复写远端');
  });

  test('v0.3.8：系统侧修改日程与任务 → 缓存 + 远端，任务 status/priority 不丢', () async {
    const accountId = 'acc_cal2';
    await db.upsertSyncAccount({
      'id': 'native1',
      'protocol': 'native',
      'display_name': '系统账号',
      'secret_ref': 'sync_secret_native1',
      'enabled': 1,
    });
    await db.upsertSyncAccount({
      'id': accountId,
      'protocol': 'caldav',
      'provider': 'generic',
      'display_name': 'CalDAV',
      'base_url': 'https://nas.example.com/caldav/u/',
      'username': 'u',
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    });
    final server = _FakeCalDav();
    final client = _FakeClient(server.handle);
    final bridge = _RelayBridge();
    final service = SystemAccountSyncService(bridge: bridge, db: db);
    final engine = SyncEngine(client: client, secretReader: (_) async => 'pw');
    final hub = SyncHub(engine: engine, db: db, bridge: bridge, systemService: service);

    final ev = ScheduleItem.create(
      kind: ItemKind.event,
      title: '原日程',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 26, 2),
      endAt: DateTime.utc(2026, 12, 26, 3),
    );
    final task = ScheduleItem.create(
      kind: ItemKind.task,
      title: '原任务',
      calendarId: 'tasks_work',
      dueAt: DateTime.utc(2026, 12, 26, 10),
      priority: 3,
    );
    await db.saveItem(ev);
    await db.saveItem(task);
    await hub.run(includeSystem: true, includeRemote: false, importOther: false, lock: false);

    // 系统侧修改日程标题（带 DIRTY）
    final evIdx = bridge.systemEvents.indexWhere((e) => e.uid == ev.uid);
    final evRow = bridge.systemEvents[evIdx];
    bridge.systemEvents[evIdx] = SystemEventRow(
      uid: evRow.uid,
      providerId: evRow.providerId,
      title: '系统改日程',
      description: evRow.description,
      startMs: evRow.startMs,
      endMs: evRow.endMs,
      dirty: true,
    );
    // 系统侧修改任务：改标题与元数据 status=done / priority=1
    final taskUid = CalendarRelayCodec.projectedUid(task.uid);
    final taskIdx = bridge.systemEvents.indexWhere((e) => e.uid == taskUid);
    final taskRow = bridge.systemEvents[taskIdx];
    bridge.systemEvents[taskIdx] = SystemEventRow(
      uid: taskRow.uid,
      providerId: taskRow.providerId,
      title: '【任务】系统改任务',
      description: '[SQTaks任务] uid=${task.uid};status=done;priority=1\n系统改备注',
      startMs: taskRow.startMs,
      endMs: taskRow.endMs,
      dirty: true,
    );

    final r = await service.sync(contacts: false, calendar: true, importOther: false);
    expect(r.eventsUpdated, greaterThanOrEqualTo(2));
    final evCached = (await db.getItemByUid(ev.uid))!;
    expect(evCached.title, '系统改日程');
    final taskCached = (await db.getItemByUid(task.uid))!;
    expect(taskCached.title, '系统改任务');
    expect(taskCached.status, ItemStatus.done, reason: '任务投影描述中的 status 应还原');
    expect(taskCached.priority, 1, reason: '任务投影描述中的 priority 应还原');
    expect(taskCached.description, '系统改备注');

    // 首次远端同步把系统改动推到远端
    await hub.run(includeSystem: true, includeRemote: true, importOther: false, lock: false);
    expect(server.ics, isNotNull);
    expect(server.ics!, contains('系统改日程'));
  });

  test('v0.3.8：系统删除带 DELETED=1 标记传播；无标记空结果熔断不误删', () async {
    final bridge = _RelayBridge();
    final service = SystemAccountSyncService(bridge: bridge, db: db);

    final a = ScheduleItem.create(
      kind: ItemKind.event,
      title: '甲日程',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 26, 2),
      endAt: DateTime.utc(2026, 12, 26, 3),
    );
    final b = ScheduleItem.create(
      kind: ItemKind.event,
      title: '乙日程',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 27, 2),
      endAt: DateTime.utc(2026, 12, 27, 3),
    );
    await db.saveItem(a);
    await db.saveItem(b);
    await service.sync(contacts: false, calendar: true, importOther: false);
    expect(bridge.systemEvents.length, 2);

    // 系统侧仅删除「甲日程」并标记 DELETED=1
    bridge.systemEvents.removeWhere((e) => e.uid == a.uid);
    bridge.deletedEventUids = {a.uid};
    final r = await service.sync(contacts: false, calendar: true, importOther: false);
    expect(r.eventsDeleted, 1);
    expect((await db.getItemByUid(a.uid))!.deleted, isTrue);
    expect((await db.getItemByUid(b.uid))!.deleted, isFalse);

    // 系统日历空且无任何 DELETED 标记（典型 Provider 异常/账号重建）→ 熔断，不删「乙日程」
    bridge.systemEvents = [];
    bridge.deletedEventUids = <String>{};
    final r2 = await service.sync(contacts: false, calendar: true, importOther: false);
    expect(r2.eventsDeleted, 0);
    expect((await db.getItemByUid(b.uid))!.deleted, isFalse,
        reason: '空结果无删除标记时必须熔断，避免误删缓存与远端');
    expect(bridge.deletedEventUids, isEmpty);
  });

  test('v0.3.8：默认远程日历落点优先 CalDAV；系统桶条目自动收养', () async {
    const accountId = 'acc_adopt';
    const calId = 'caldav_acc_adopt_event';
    await db.upsertSyncAccount({
      'id': accountId,
      'protocol': 'caldav',
      'provider': 'generic',
      'display_name': 'CalDAV',
      'base_url': 'https://nas.example.com/caldav/u/',
      'username': 'u',
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    });
    await db.upsertCalendar({
      'id': calId,
      'name': '远程日程',
      'kind': 'event',
      'source_type': 'caldav',
      'source_account': accountId,
      'external_url': 'https://nas.example.com/caldav/u/work/',
      'color_hex': '#2563EB',
      'sync_enabled': 1,
      'visible': 1,
    });
    final settings = await db.allSettings();
    final cals = await db.getCalendars();
    final accounts = await db.getSyncAccounts();
    expect(
      SyncTargets.defaultRemoteCalendar(settings, cals, accounts, ItemKind.event)?['id'],
      calId,
    );

    final legacy = ScheduleItem.create(
      kind: ItemKind.event,
      title: '遗留系统桶日程',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 26, 2),
      endAt: DateTime.utc(2026, 12, 26, 3),
    );
    await db.saveItem(legacy);
    final engine = SyncEngine(client: _FakeClient((_) => http.Response('', 404)));
    final moved = await engine.adoptSystemBucketItems();
    expect(moved, greaterThanOrEqualTo(1));
    expect((await db.getItemByUid(legacy.uid))!.calendarId, calId,
        reason: '系统桶条目应被收养进默认远程日历分类，避免成为孤岛');
  });

  test('v0.3.8：WebDAV 单文件整体合并不丢失其它日程，且传播远端删除', () async {
    const accountId = 'acc_webdav';
    await db.upsertSyncAccount({
      'id': accountId,
      'protocol': 'webdav',
      'display_name': 'WebDAV',
      'base_url': 'https://nas.example.com/cal/calendar.ics',
      'username': 'u',
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
    });
    final icsA = ICalCodec.encodeCalendar([
      _namedEvent('remoteA', '远端甲', DateTime.utc(2026, 12, 26, 2), DateTime.utc(2026, 12, 26, 3)),
      _namedEvent('remoteB', '远端乙', DateTime.utc(2026, 12, 27, 2), DateTime.utc(2026, 12, 27, 3)),
    ]);
    final server = _FakeWebDav()..ics = icsA;
    final engine = SyncEngine(client: _FakeClient(server.handle), secretReader: (_) async => 'pw');

    // 本地新增一条日程后同步：合并文件应保留远端甲、远端乙，并加入本地新日程
    final localC = _namedEvent('localC', '本地丙', DateTime.utc(2026, 12, 28, 2), DateTime.utc(2026, 12, 28, 3));
    await db.saveItem(localC);
    final r = await engine.syncAccount({
      'id': accountId,
      'protocol': 'webdav',
      'display_name': 'WebDAV',
      'base_url': 'https://nas.example.com/cal/calendar.ics',
      'username': 'u',
      'enabled': 1,
    });
    expect(r.ok, isTrue, reason: r.error);
    expect(server.ics, contains('UID:remoteA'));
    expect(server.ics, contains('UID:remoteB'));
    expect(server.ics, contains('UID:localC'));
    expect((await db.getItemByUid('remoteA'))?.title, '远端甲');

    // 远端删除「远端乙」后同步：本地「远端乙」应软删除，其它条目保留
    server.ics = ICalCodec.encodeCalendar([
      _namedEvent('remoteA', '远端甲', DateTime.utc(2026, 12, 26, 2), DateTime.utc(2026, 12, 26, 3)),
      _namedEvent('localC', '本地丙', DateTime.utc(2026, 12, 28, 2), DateTime.utc(2026, 12, 28, 3)),
    ]);
    final putsBefore = server.putCount;
    final r2 = await engine.syncAccount({
      'id': accountId,
      'protocol': 'webdav',
      'display_name': 'WebDAV',
      'base_url': 'https://nas.example.com/cal/calendar.ics',
      'username': 'u',
      'enabled': 1,
    });
    expect(r2.ok, isTrue, reason: r2.error);
    expect((await db.getItemByUid('remoteB'))?.deleted, isTrue,
        reason: '远端删除应传播到本地');
    expect((await db.getItemByUid('remoteA'))?.deleted, isFalse);
    expect((await db.getItemByUid('localC'))?.deleted, isFalse);
    expect(server.putCount, putsBefore, reason: '远端与本地已一致，无需再次 PUT（防循环）');
    expect(server.ics, isNot(contains('UID:remoteB')),
        reason: '远端已删除的条目不应被合并回 .ics 写回远端');
  });

  test('v0.3.8：原生源码包含 pullDeletedEventUids 与内容哈希中继 guard', () {
    final dartBridge =
        File('lib/core/platform/system_account.dart').readAsStringSync();
    expect(dartBridge, contains('pullDeletedEventUids'));
    final kotlinBridge = File(
            'android/app/src/main/kotlin/com/magicschedule/magic_schedule/SystemAccountBridge.kt')
        .readAsStringSync();
    expect(kotlinBridge, contains('fun pullDeletedEventUids'));
    expect(kotlinBridge, contains('DELETED} = 1'));
    final kotlinPlugin = File(
            'android/app/src/main/kotlin/com/magicschedule/magic_schedule/SystemAccountPlugin.kt')
        .readAsStringSync();
    expect(kotlinPlugin, contains('"pullDeletedEventUids"'));
    final relay = File('lib/core/sync/calendar_relay.dart').readAsStringSync();
    expect(relay, contains('mirroredUid'));
    expect(relay, contains('parseTaskMeta'));
    expect(relay, contains('desktopItemHash'));
    final dedupe = File('lib/core/sync/dedupe.dart').readAsStringSync();
    expect(dedupe, contains('sameItemContent'));
    expect(dedupe, contains('itemContentHash'));
  });
}
