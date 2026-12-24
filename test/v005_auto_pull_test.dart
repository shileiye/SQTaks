import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';

class _FakeClient extends http.BaseClient {
  final http.Response Function(http.BaseRequest) responder;
  _FakeClient(this.responder);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = responder(request);
    final headers = Map<String, String>.from(r.headers);
    headers.putIfAbsent('content-type', () => 'application/xml; charset=utf-8');
    return http.StreamedResponse(
        Stream.value(r.bodyBytes), r.statusCode, headers: headers);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v005_autopull_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await AppDatabase.instance.database;
  });

  test('远端 CalDAV 内容变更（ETag 变化）后，自动同步可将最新内容拉取到本地', () async {
    await AppDatabase.instance.clearAllItems();
    for (final a in await AppDatabase.instance.getSyncAccounts()) {
      await AppDatabase.instance.deleteSyncAccount(a['id'] as String);
    }
    const accountId = 'autopull_caldav';
    final account = <String, Object?>{
      'id': accountId,
      'protocol': 'caldav',
      'provider': 'synology',
      'display_name': '自动拉取测试',
      'base_url': 'https://nas.example.com/caldav/',
      'username': 'u',
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    };
    await AppDatabase.instance.upsertSyncAccount(account);

    var etag = '"e1"';
    var title = '远端旧标题';
    var modified = '20261224T000000Z';
    String ics() => 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n'
        'UID:remote-change-event\r\nDTSTAMP:$modified\r\nLAST-MODIFIED:$modified\r\n'
        'SUMMARY:$title\r\nDTSTART:20261226T020000Z\r\nDTEND:20261226T030000Z\r\n'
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
        return http.Response.bytes(utf8.encode(body), 207);
      }
      if (req.method == 'REPORT') {
        final body = '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
            '<D:response><D:href>/caldav/u/home/remote-change-event.ics</D:href>'
            '<D:propstat><D:prop><D:getetag>$etag</D:getetag>'
            '<C:calendar-data><![CDATA[${ics()}]]></C:calendar-data>'
            '</D:prop></D:propstat></D:response></D:multistatus>';
        return http.Response.bytes(utf8.encode(body), 207);
      }
      if (req.method == 'PUT') return http.Response('', 201, headers: {'etag': '"p1"'});
      return http.Response('', 404);
    });
    final engine = SyncEngine(client: client, secretReader: (_) async => 'pw');

    // 首次同步：拉取旧内容
    final first = await engine.syncAccount(account);
    expect(first.ok, isTrue, reason: first.error);
    var events = await AppDatabase.instance.getItems(kind: ItemKind.event);
    expect(events.any((e) => e.uid == 'remote-change-event' && e.title == '远端旧标题'), isTrue);

    // 远端在其它设备被修改：ETag 与内容同时变化，本地未改动
    etag = '"e2"';
    title = '远端新标题';
    modified = '20261225T010000Z';

    // 自动同步定时器到点后调用 syncAll（这里直接触发同一条链路）
    final auto = await engine.syncAll();
    expect(auto.ok, isTrue, reason: auto.error);
    events = await AppDatabase.instance.getItems(kind: ItemKind.event);
    final updated = events.firstWhere((e) => e.uid == 'remote-change-event');
    expect(updated.title, '远端新标题', reason: '远端内容变更应自动同步到本地');
    expect(updated.endAt, DateTime.utc(2026, 12, 26, 3));
  });
}
