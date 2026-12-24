import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';

class _FakeClient extends http.BaseClient {
  final List<http.BaseRequest> requests = [];
  final http.Response Function(http.BaseRequest) responder;
  _FakeClient(this.responder);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final r = responder(request);
    final headers = Map<String, String>.from(r.headers);
    headers.putIfAbsent('content-type', () => 'application/xml; charset=utf-8');
    return http.StreamedResponse(
        Stream.value(utf8.encode(r.body)), r.statusCode, headers: headers);
  }
}

void main() {
  late Directory tempDir;
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempDir = Directory.systemTemp.createTempSync('magic_sync_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
  });

  test('Synology CalDAV 地址推断使用 5001 端口', () {
    expect(SyncEngine.guessSynologyCalDav('nas.example.com', 'sl'),
        'https://nas.example.com:5001/caldav/sl/');
    expect(SyncEngine.guessSynologyCalDav('https://10.0.0.8:5001/', 'alice'),
        'https://10.0.0.8:5001/caldav/alice/');
  });

  test('WebDAV PROPFIND 发送 ETag 查询并上报状态', () async {
    final client = _FakeClient((req) {
      if (req.method == 'PROPFIND') {
        return http.Response(
          '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:"><D:response>'
          '<D:href>/cal/calendar.ics</D:href><D:propstat><D:prop>'
          '<D:getetag>"etag-1"</D:getetag></D:prop></D:propstat></D:response></D:multistatus>',
          207,
        );
      }
      return http.Response('BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n', 200);
    });
    final engine = SyncEngine(client: client);
    final result = await engine.syncAccount({
      'id': 'acc_test',
      'protocol': 'webdav',
      'display_name': '测试 WebDAV',
      'base_url': 'https://nas.example.com/cal/calendar.ics',
      'username': 'user',
      'enabled': 1,
    });
    expect(result.ok, isTrue);
    expect(client.requests.first.method, 'PROPFIND');
    expect(client.requests.first.headers['Depth'], '0');
  });

  test('启用状态为 0 的账户返回禁用错误', () async {
    final client = _FakeClient((_) => http.Response('', 200));
    final result = await SyncEngine(client: client).syncAccount({
      'id': 'disabled',
      'protocol': 'caldav',
      'display_name': '禁用账户',
      'enabled': 0,
    });
    expect(result.ok, isFalse);
    expect(result.error, contains('禁用'));
    expect(client.requests, isEmpty);
  });

  test('CardDAV 拉取、vCard 3.0 推送、远端删除与最近成功同步时间', () async {
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllContacts();
    const accountId = 'carddav_test';
    await AppDatabase.instance.upsertSyncAccount({
      'id': accountId,
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': '群晖通讯录',
      'base_url': 'https://nas.example.com:50443/carddav/u/addr/',
      'username': 'u',
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
      'last_sync_at': null,
      'last_error': null,
    });
    var reportEmpty = false;
    String? uploaded;
    const remoteVcf = 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:contact-1\r\n'
        'FN:张三\r\nN:张;三;;;\r\nBDAY:19900415\r\n'
        'TEL;TYPE=cell:13800000001\r\nEMAIL;TYPE=home:a@example.com\r\n'
        'item1.X-ABDATE:20180601\r\nitem1.X-ABLabel:纪念日\r\nEND:VCARD\r\n';
    String reportBody() {
      if (reportEmpty) {
        return '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" '
            'xmlns:C="urn:ietf:params:xml:ns:carddav"></D:multistatus>';
      }
      return '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" '
          'xmlns:C="urn:ietf:params:xml:ns:carddav"><D:response>'
          '<D:href>/carddav/u/addr/contact-1.vcf</D:href><D:propstat><D:prop>'
          '<D:getetag>"etag-1"</D:getetag>'
          '<C:address-data><![CDATA[$remoteVcf]]></C:address-data>'
          '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>';
    }

    final client = _FakeClient((req) {
      if (req.method == 'REPORT') {
        return http.Response.bytes(utf8.encode(reportBody()), 207,
            headers: {'content-type': 'application/xml; charset=utf-8'});
      }
      if (req.method == 'PUT') {
        uploaded = (req as http.Request).body;
        return http.Response('', 201, headers: {'etag': '"etag-2"'});
      }
      if (req.method == 'DELETE') return http.Response('', 200);
      return http.Response('', 404);
    });
    final engine = SyncEngine(client: client, secretReader: (_) async => 'pw');

    // 1) 首次拉取
    final first = await engine.syncAccount((await AppDatabase.instance.getSyncAccounts()).first);
    expect(first.ok, isTrue, reason: first.error);
    expect(first.pulled, 1);
    expect(first.pushed, 0);
    var contacts = await AppDatabase.instance.getContacts();
    expect(contacts.length, 1);
    expect(contacts.single.uid, 'contact-1');
    expect(contacts.single.displayName, '张三');
    expect(contacts.single.birthday!.year, 1990);
    expect(contacts.single.events.single.label, '纪念日');
    final acc = (await AppDatabase.instance.getSyncAccounts()).first;
    expect(acc['last_sync_at'], isNotNull, reason: '成功同步后应写入最近成功时间');
    expect(acc['last_error'], isNull);

    // 2) 本地修改后再次同步：PUT 推送 vCard 3.0
    await AppDatabase.instance.saveContact(contacts.single.copyWith(displayName: '张三改'));
    final second = await engine.syncAccount(acc);
    expect(second.ok, isTrue, reason: second.error);
    expect(second.pushed, 1);
    expect(uploaded, isNotNull);
    expect(uploaded, contains('VERSION:3.0'));
    expect(uploaded, contains('FN:张三改'));
    expect(uploaded, contains('BDAY:19900415'));
    expect(
        client.requests.any((r) =>
            r.method == 'PUT' && r.url.toString().endsWith('/carddav/u/addr/contact-1.vcf')),
        isTrue);

    // 3) 远端删除：本地软删除并移除同步状态
    reportEmpty = true;
    final third = await engine.syncAccount(acc);
    expect(third.ok, isTrue, reason: third.error);
    contacts = await AppDatabase.instance.getContacts();
    expect(contacts, isEmpty);
    final tomb = await AppDatabase.instance.getContactByUid('contact-1');
    expect(tomb?.deleted, isTrue);
  });

  test('CalDAV 日历清单远程 CRUD：MKCALENDAR / PROPPATCH / DELETE', () async {
    await AppDatabase.instance.database;
    final methods = <String>[];
    final bodies = <String, String>{};
    final client = _FakeClient((req) {
      methods.add(req.method);
      if (req is http.Request) bodies[req.method] = req.body;
      if (req.method == 'PROPFIND') {
        return http.Response(
          '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" '
          'xmlns:C="urn:ietf:params:xml:ns:caldav"><D:response>'
          '<D:href>/caldav/u/</D:href><D:propstat><D:prop>'
          '<C:calendar-home-set><D:href>/caldav/u/</D:href></C:calendar-home-set>'
          '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>',
          207,
        );
      }
      if (req.method == 'MKCALENDAR') return http.Response('', 201);
      if (req.method == 'PROPPATCH') return http.Response('<D:multistatus/>', 207);
      if (req.method == 'DELETE') return http.Response('', 200);
      return http.Response('', 404);
    });
    final engine = SyncEngine(client: client, secretReader: (_) async => 'pw');
    final account = {
      'id': 'cal_test',
      'base_url': 'https://nas.example.com:50443/caldav/',
      'username': 'u',
    };

    final url = await engine.createRemoteCalendar(account, 'cid1', '测试清单', '#B45309');
    expect(url, startsWith('https://nas.example.com:50443/caldav/u/ms-cid1-'));
    expect(methods, containsAllInOrder(['PROPFIND', 'MKCALENDAR', 'PROPPATCH']));
    expect(bodies['MKCALENDAR'], contains('测试清单'));
    expect(bodies['PROPPATCH'], contains('#B45309'));

    await engine.updateRemoteCalendar(account, url!, name: '改名清单', colorHex: '#16806A');
    expect(bodies['PROPPATCH'], contains('改名清单'));
    expect(bodies['PROPPATCH'], contains('#16806A'));

    final deleted = await engine.deleteRemoteCalendar(account, url);
    expect(deleted, isTrue);
    expect(methods.last, 'DELETE');
  });

  test('CalDAV 首次同步去重：本地更新时覆盖远端，不产生重复', () async {
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllItems();
    const accountId = 'cal_dedupe_local';
    final putBodies = <String>[];
    const ics = 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n'
        'UID:remote-uid-local\r\nDTSTAMP:20261220T000000Z\r\nLAST-MODIFIED:20261220T000000Z\r\n'
        'SUMMARY:去重会议\r\nDTSTART:20261225T020000Z\r\nDTEND:20261225T030000Z\r\n'
        'END:VEVENT\r\nEND:VCALENDAR\r\n';
    final client = _FakeClient((req) {
      if (req.method == 'PROPFIND') {
        final depth = req.headers['Depth'] ?? req.headers['depth'] ?? '';
        final body = depth == '1'
            ? '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
                '<D:response><D:href>/caldav/u/home/</D:href><D:propstat><D:prop>'
                '<D:resourcetype><D:collection/><C:calendar/></D:resourcetype>'
                '<D:displayname>Home</D:displayname>'
                '<C:supported-calendar-component-set><C:comp name="VEVENT"/></C:supported-calendar-component-set>'
                '</D:prop></D:propstat></D:response></D:multistatus>'
            : '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
                '<D:response><D:href>/caldav/u/</D:href><D:propstat><D:prop>'
                '<C:calendar-home-set><D:href>/caldav/u/</D:href></C:calendar-home-set>'
                '</D:prop></D:propstat></D:response></D:multistatus>';
        return http.Response.bytes(utf8.encode(body), 207,
            headers: {'content-type': 'application/xml; charset=utf-8'});
      }
      if (req.method == 'REPORT') {
        return http.Response.bytes(
            utf8.encode(
              '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
              '<D:response><D:href>/caldav/u/home/remote-uid-local.ics</D:href>'
              '<D:propstat><D:prop><D:getetag>"e1"</D:getetag>'
              '<C:calendar-data><![CDATA[$ics]]></C:calendar-data></D:prop></D:propstat></D:response>'
              '</D:multistatus>',
            ),
            207,
            headers: {'content-type': 'application/xml; charset=utf-8'});
      }
      if (req.method == 'PUT') {
        putBodies.add((req as http.Request).body);
        return http.Response('', 201, headers: {'etag': '"e2"'});
      }
      return http.Response('', 404);
    });
    final local = ScheduleItem(
      uid: 'local-uid-local',
      kind: ItemKind.event,
      title: '去重会议',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 25, 2),
      endAt: DateTime.utc(2026, 12, 25, 3),
      alarmMinutes: const [],
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 25, 10),
    );
    await AppDatabase.instance.saveItem(local, bumpVersion: false);
    final engine = SyncEngine(
      client: client,
      secretReader: (_) async => 'pw',
    );
    final result = await engine.syncAccount({
      'id': accountId,
      'protocol': 'caldav',
      'provider': 'synology',
      'display_name': '去重 CalDAV',
      'base_url': 'https://nas.example.com/caldav/',
      'username': 'u',
      'enabled': 1,
      'allow_self_signed': 1,
    });
    expect(result.ok, isTrue, reason: result.error);
    expect(result.merged, 1);
    expect(result.pushed, 1);
    expect(result.pulled, 0);
    expect(putBodies.single, contains('UID:remote-uid-local'));
    final items = await AppDatabase.instance.getItems(kind: ItemKind.event);
    expect(items.length, 1);
    expect(items.single.uid, 'remote-uid-local');
    expect(items.single.description, '');
    expect(items.single.calendarId, startsWith('caldav_'));
  });

  test('CalDAV 首次同步去重：远端更新时替换本地并采用远端 UID', () async {
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllItems();
    const ics = 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n'
        'UID:remote-uid-new\r\nDTSTAMP:20261222T000000Z\r\nLAST-MODIFIED:20261222T000000Z\r\n'
        'SUMMARY:去重会议2\r\nDTSTART:20261225T040000Z\r\nDTEND:20261225T050000Z\r\n'
        'END:VEVENT\r\nEND:VCALENDAR\r\n';
    final client = _FakeClient((req) {
      if (req.method == 'PROPFIND') {
        final depth = req.headers['Depth'] ?? req.headers['depth'] ?? '';
        final body = depth == '1'
            ? '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
                '<D:response><D:href>/caldav/u/home/</D:href><D:propstat><D:prop>'
                '<D:resourcetype><D:collection/><C:calendar/></D:resourcetype>'
                '<D:displayname>Home</D:displayname>'
                '<C:supported-calendar-component-set><C:comp name="VEVENT"/></C:supported-calendar-component-set>'
                '</D:prop></D:propstat></D:response></D:multistatus>'
            : '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
                '<D:response><D:href>/caldav/u/</D:href><D:propstat><D:prop>'
                '<C:calendar-home-set><D:href>/caldav/u/</D:href></C:calendar-home-set>'
                '</D:prop></D:propstat></D:response></D:multistatus>';
        return http.Response.bytes(utf8.encode(body), 207,
            headers: {'content-type': 'application/xml; charset=utf-8'});
      }
      if (req.method == 'REPORT') {
        return http.Response.bytes(
            utf8.encode(
              '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
              '<D:response><D:href>/caldav/u/home/remote-uid-new.ics</D:href>'
              '<D:propstat><D:prop><D:getetag>"e1"</D:getetag>'
              '<C:calendar-data><![CDATA[$ics]]></C:calendar-data></D:prop></D:propstat></D:response>'
              '</D:multistatus>',
            ),
            207,
            headers: {'content-type': 'application/xml; charset=utf-8'});
      }
      return http.Response('', 404);
    });
    final local = ScheduleItem(
      uid: 'local-uid-new',
      kind: ItemKind.event,
      title: '去重会议2',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 25, 4),
      endAt: DateTime.utc(2026, 12, 25, 5),
      alarmMinutes: const [],
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 10),
    );
    await AppDatabase.instance.saveItem(local, bumpVersion: false);
    final engine = SyncEngine(client: client, secretReader: (_) async => 'pw');
    final result = await engine.syncAccount({
      'id': 'cal_dedupe_remote',
      'protocol': 'caldav',
      'provider': 'synology',
      'display_name': '去重 CalDAV 2',
      'base_url': 'https://nas.example.com/caldav/',
      'username': 'u',
      'enabled': 1,
      'allow_self_signed': 1,
    });
    expect(result.ok, isTrue, reason: result.error);
    expect(result.merged, 1);
    expect(result.pulled, 1);
    final items = await AppDatabase.instance.getItems(kind: ItemKind.event);
    expect(items.length, 1);
    expect(items.single.uid, 'remote-uid-new');
  });

  test('CardDAV 首次同步去重：同电话同人只保留更新时间最新者', () async {
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllContacts();
    const remoteVcf = 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:remote-contact-new\r\n'
        'FN:林蔚\r\nTEL;TYPE=cell:13800138000\r\nREV:20261222T000000Z\r\nEND:VCARD\r\n';
    String? uploaded;
    final client = _FakeClient((req) {
      if (req.method == 'REPORT') {
        return http.Response.bytes(
            utf8.encode(
              '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:carddav">'
              '<D:response><D:href>/carddav/u/addr/remote-contact-new.vcf</D:href>'
              '<D:propstat><D:prop><D:getetag>"c1"</D:getetag>'
              '<C:address-data><![CDATA[$remoteVcf]]></C:address-data>'
              '</D:prop></D:propstat></D:response></D:multistatus>',
            ),
            207,
            headers: {'content-type': 'application/xml; charset=utf-8'});
      }
      if (req.method == 'PUT') {
        uploaded = (req as http.Request).body;
        return http.Response('', 201, headers: {'etag': '"c2"'});
      }
      return http.Response('', 404);
    });
    // 远端更新（2026-12-22）> 本地（2026-12-10），应替换本地并保留同步开关
    final local = Contact(
      uid: 'local-contact-old',
      displayName: '林 蔚',
      phones: const [ContactValue('+86 138-0013-8000', type: 'cell')],
      syncBirthday: false,
      syncEvents: true,
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 10),
    );
    await AppDatabase.instance.saveContact(local, bumpVersion: false);
    final engine = SyncEngine(client: client, secretReader: (_) async => 'pw');
    final result = await engine.syncAccount({
      'id': 'card_dedupe_test',
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': '去重 CardDAV',
      'base_url': 'https://nas.example.com/carddav/u/addr/',
      'username': 'u',
      'enabled': 1,
      'allow_self_signed': 1,
    });
    expect(result.ok, isTrue, reason: result.error);
    expect(result.merged, 1);
    expect(result.pulled, 1);
    expect(uploaded, isNull, reason: '远端更新时不应再把旧本地写回远端');
    final contacts = await AppDatabase.instance.getContacts();
    expect(contacts.length, 1);
    expect(contacts.single.uid, 'remote-contact-new');
    expect(contacts.single.displayName, '林蔚');
    expect(contacts.single.syncBirthday, isFalse);
  });

  test('CardDAV 首次同步去重：本地更新时覆盖远端且不新增本地联系人', () async {
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllContacts();
    const remoteVcf = 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:remote-contact-old\r\n'
        'FN:张三\r\nEMAIL;TYPE=home:dup@example.com\r\nREV:20261201T000000Z\r\nEND:VCARD\r\n';
    String? uploaded;
    final client = _FakeClient((req) {
      if (req.method == 'REPORT') {
        return http.Response.bytes(
            utf8.encode(
              '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:carddav">'
              '<D:response><D:href>/carddav/u/addr/remote-contact-old.vcf</D:href>'
              '<D:propstat><D:prop><D:getetag>"c1"</D:getetag>'
              '<C:address-data><![CDATA[$remoteVcf]]></C:address-data>'
              '</D:prop></D:propstat></D:response></D:multistatus>',
            ),
            207,
            headers: {'content-type': 'application/xml; charset=utf-8'});
      }
      if (req.method == 'PUT') {
        uploaded = (req as http.Request).body;
        return http.Response('', 201, headers: {'etag': '"c3"'});
      }
      return http.Response('', 404);
    });
    final local = Contact(
      uid: 'local-contact-newer',
      displayName: '张三',
      emails: const [ContactValue('DUP@example.com', type: 'home')],
      note: '本地更新内容',
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 25),
    );
    await AppDatabase.instance.saveContact(local, bumpVersion: false);
    final engine = SyncEngine(client: client, secretReader: (_) async => 'pw');
    final result = await engine.syncAccount({
      'id': 'card_dedupe_test2',
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': '去重 CardDAV 2',
      'base_url': 'https://nas.example.com/carddav/u/addr/',
      'username': 'u',
      'enabled': 1,
      'allow_self_signed': 1,
    });
    expect(result.ok, isTrue, reason: result.error);
    expect(result.merged, 1);
    expect(result.pushed, 1);
    expect(uploaded, contains('UID:remote-contact-old'));
    expect(uploaded, contains('NOTE:本地更新内容'));
    final contacts = await AppDatabase.instance.getContacts();
    expect(contacts.length, 1);
    expect(contacts.single.uid, 'remote-contact-old');
    expect(contacts.single.note, '本地更新内容');
  });
}
