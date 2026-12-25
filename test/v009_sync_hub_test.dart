import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/sync/contact_schedule_sync.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';
import 'package:magic_schedule/core/sync/sync_hub.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';

/// v0.0.9：记录调用顺序的系统账号桥（内存模拟 ContactsProvider / CalendarProvider）。
class _LoggingSystemBridge implements SystemAccountBridge {
  final List<String> log;
  _LoggingSystemBridge(this.log);

  @override
  bool get isSupported => true;
  bool accountExists = true;
  String accountName = kSystemAccountName;
  int _nextId = 700;
  final Map<String, String> contactIds = {};
  List<Map<String, Object?>> pushedContacts = [];
  List<SystemContactRow> systemContacts = [];
  List<Map<String, Object?>> pushedEvents = [];
  List<SystemEventRow> systemEvents = [];

  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}

  @override
  Future<SystemAccountStatus> status() async => SystemAccountStatus(
        supported: true,
        accountExists: accountExists,
        accountName: accountName,
        calendarId: 1,
        calendarDisplayName: '神奇日程',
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
  Future<void> removeAccount() async => accountExists = false;

  @override
  Future<Map<String, String>> pushContacts(List<Map<String, Object?>> contacts) async {
    log.add('system.pushContacts');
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
        phones: values(c['phones']),
        emails: values(c['emails']),
        birthday: ContactDate.parseVCard(c['birthday'] as String?),
      ));
    }
    systemContacts = rows;
    return {for (final e in contactIds.entries) e.key: e.value};
  }

  @override
  Future<List<SystemContactRow>> pullContacts() async {
    log.add('system.pullContacts');
    return systemContacts;
  }

  @override
  Future<List<SystemContactRow>> pullOtherContacts() async => const [];
  @override
  Future<void> ackContacts() async {}

  @override
  Future<void> pushEvents(List<Map<String, Object?>> events) async {
    log.add('system.pushEvents');
    pushedEvents = events;
    systemEvents = [
      for (final e in events)
        SystemEventRow(
          uid: e['uid'] as String,
          providerId: '${_nextId++}',
          title: e['title'] as String? ?? '',
          description: e['description'] as String? ?? '',
          location: e['location'] as String? ?? '',
          rrule: e['rrule'] as String? ?? '',
          startMs: (e['startMs'] as num?)?.toInt(),
          endMs: (e['endMs'] as num?)?.toInt(),
          allDay: e['allDay'] == true,
        ),
    ];
  }

  @override
  Future<List<SystemEventRow>> pullEvents() async {
    log.add('system.pullEvents');
    return systemEvents;
  }

  @override
  Future<List<SystemEventRow>> pullOtherEvents({required int fromMs, required int toMs}) async =>
      const [];
  @override
  Future<void> ackEvents() async {}
  @override
  Future<bool> consumePending() async => false;
  @override
  Future<void> requestSync() async {}
  @override
  Future<void> openAppSettings() async {}
}

/// 记录调用顺序的远端引擎：可注入一次「本地变化」（模拟远端拉取写入本地）。
class _RecordingEngine extends SyncEngine {
  final List<String> log;
  _RecordingEngine(this.log);
  int calls = 0;
  int localWritesOnCall = 0;
  List<ScheduleItem> seenItems = [];
  Future<void> Function(int call)? onCall;
  int pulledPerCall = 0;

  @override
  Future<SyncResult> syncAccount(Map<String, Object?> account) async {
    calls++;
    final id = account['id'] as String? ?? 'remote';
    log.add('remote:$id');
    seenItems = await AppDatabase.instance.getItems();
    await onCall?.call(calls);
    return SyncResult('远端$id', pulled: pulledPerCall, pushed: 1);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v009_hub_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await AppDatabase.instance.database;
  });

  setUp(() async {
    await AppDatabase.instance.clearAllItems();
    await AppDatabase.instance.clearAllContacts();
    for (final a in await AppDatabase.instance.getSyncAccounts()) {
      await AppDatabase.instance.deleteSyncAccount(a['id'] as String);
    }
    final states = await AppDatabase.instance
        .getSyncStates(SystemAccountSyncService.calendarStateAccountId);
    for (final s in states) {
      await AppDatabase.instance.deleteSyncState(
          SystemAccountSyncService.calendarStateAccountId, s['item_uid'] as String);
    }
    final cal = await AppDatabase.instance.getCalendar(kNativeImportCalendarId);
    if (cal != null) {
      await AppDatabase.instance.deleteCalendar(kNativeImportCalendarId, deleteItems: false);
    }
    await AppDatabase.instance.upsertSyncAccount({
      'id': 'native_sys',
      'protocol': 'native',
      'provider': 'native',
      'display_name': '系统账号 · 神奇日程',
      'base_url': '',
      'username': '',
      'secret_ref': 'sync_secret_native_sys',
      'enabled': 1,
      'allow_self_signed': 1,
    });
    await AppDatabase.instance.upsertSyncAccount({
      'id': 'remote_cal',
      'protocol': 'caldav',
      'provider': 'generic',
      'display_name': '远端日历',
      'base_url': 'https://nas.example.com/caldav/u/',
      'username': 'u',
      'secret_ref': 'sync_secret_remote_cal',
      'enabled': 1,
      'allow_self_signed': 1,
    });
  });

  SyncHub buildHub(List<String> log, _LoggingSystemBridge bridge, _RecordingEngine engine) =>
      SyncHub(
        engine: engine,
        bridge: bridge,
        systemService: SystemAccountSyncService(bridge: bridge),
      );

  test('三方总线阶段顺序：系统 → 远端 → 远端导致本地变化时再次回写系统', () async {
    final log = <String>[];
    final bridge = _LoggingSystemBridge(log);
    final engine = _RecordingEngine(log)..pulledPerCall = 1;
    final hub = buildHub(log, bridge, engine);

    final report = await hub.run(importOther: false);
    expect(report.ok, isTrue, reason: report.errors.join(';'));
    expect(report.systemRuns, 2, reason: '远端拉取到本地变化后必须再回写系统账号');
    final pushIndexes = [
      for (var i = 0; i < log.length; i++)
        if (log[i] == 'system.pushEvents') i
    ];
    final remoteIndex = log.indexOf('remote:remote_cal');
    expect(pushIndexes.length, 2);
    expect(remoteIndex, greaterThan(pushIndexes.first));
    expect(remoteIndex, lessThan(pushIndexes.last));
  });

  test('远端无本地变化时只执行一次系统对账（不重复回写）', () async {
    final log = <String>[];
    final bridge = _LoggingSystemBridge(log);
    final engine = _RecordingEngine(log)..pulledPerCall = 0;
    final hub = buildHub(log, bridge, engine);

    final report = await hub.run(importOther: false);
    expect(report.ok, isTrue);
    expect(report.systemRuns, 1);
    expect(log.where((e) => e == 'system.pushEvents').length, 1);
  });

  test('系统侧新增事件 → 本地 → 推送到远端同步源', () async {
    final log = <String>[];
    final bridge = _LoggingSystemBridge(log);
    bridge.systemEvents = [
      SystemEventRow(
        uid: 'sys_new_event',
        providerId: '501',
        title: '系统新建会议',
        startMs: DateTime.utc(2026, 12, 26, 2).millisecondsSinceEpoch,
        endMs: DateTime.utc(2026, 12, 26, 3).millisecondsSinceEpoch,
      ),
    ];
    final engine = _RecordingEngine(log);
    final hub = buildHub(log, bridge, engine);

    final report = await hub.run(importOther: false);
    expect(report.ok, isTrue);
    expect(engine.calls, 1);
    expect(
      engine.seenItems.any((i) => i.uid == 'sys_new_event' && i.title == '系统新建会议'),
      isTrue,
      reason: '系统侧事件应先合并到本地，再被远端同步看到',
    );
    expect(
      (await AppDatabase.instance.getItemByUid('sys_new_event'))?.title,
      '系统新建会议',
    );
  });

  test('远端拉取的新事件 → 本地 → 回写到系统账号', () async {
    final log = <String>[];
    final bridge = _LoggingSystemBridge(log);
    final engine = _RecordingEngine(log)..pulledPerCall = 1;
    engine.onCall = (call) async {
      if (call == 1) {
        final item = ScheduleItem.create(
          kind: ItemKind.event,
          title: '远端同步来的日程',
          calendarId: 'caldav_remote',
          startAt: DateTime.utc(2026, 12, 27, 6),
          endAt: DateTime.utc(2026, 12, 27, 7),
          alarmMinutes: const [],
        );
        await AppDatabase.instance.saveItem(item, bumpVersion: false);
      }
    };
    final hub = buildHub(log, bridge, engine);

    final report = await hub.run(importOther: false);
    expect(report.ok, isTrue);
    expect(report.systemRuns, 2);
    expect(
      bridge.pushedEvents.any((e) => (e['title'] as String?) == '远端同步来的日程'),
      isTrue,
      reason: '远端变更落到本地后必须回写到系统日历',
    );
    expect(report.localChanged, isTrue);
  });

  test('联系人「生日同步到日程」生成的事件镜像到系统日历', () async {
    final log = <String>[];
    final bridge = _LoggingSystemBridge(log);
    final engine = _RecordingEngine(log);
    final contact = Contact.create(
      displayName: '生日镜像测试',
      birthday: const ContactDate(year: 1990, month: 5, day: 20),
    );
    await AppDatabase.instance.saveContact(contact);
    await ContactScheduleSync.reconcile();

    final hub = buildHub(log, bridge, engine);
    await hub.run(includeRemote: false, importOther: false);
    expect(
      bridge.pushedEvents.any((e) => (e['title'] as String?) == '生日镜像测试的生日'),
      isTrue,
      reason: '联系人生成的生日事件应出现在系统日历镜像中',
    );
  });

  test('跨 isolate 并发：文件锁串行化三方同步，不交叉执行', () async {
    final events = <String>[];
    final log = <String>[];
    final bridge1 = _LoggingSystemBridge(log);
    final bridge2 = _LoggingSystemBridge(log);
    final e1 = _RecordingEngine(log)
      ..onCall = (call) async {
        events.add('enter:1');
        await Future<void>.delayed(const Duration(milliseconds: 80));
        events.add('exit:1');
      };
    final e2 = _RecordingEngine(log)
      ..onCall = (call) async {
        events.add('enter:2');
        await Future<void>.delayed(const Duration(milliseconds: 80));
        events.add('exit:2');
      };
    final h1 = buildHub(log, bridge1, e1);
    final h2 = buildHub(log, bridge2, e2);

    final results = await Future.wait([
      h1.run(includeSystem: false, importOther: false),
      h2.run(includeSystem: false, importOther: false),
    ]);
    expect(results.every((r) => r.ok), isTrue);
    expect(events.length, 4);
    // 不能出现 enter:1, enter:2 交叠
    final first = events[0].split(':')[1];
    expect(events[1], 'exit:$first', reason: '第一个同步完成并释放锁后才允许第二个进入');
    expect(events[2], 'enter:${first == '1' ? '2' : '1'}');
  });
}
