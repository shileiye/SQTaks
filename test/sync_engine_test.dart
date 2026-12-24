import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:magic_schedule/core/sync/sync_engine.dart';

class _FakeClient extends http.BaseClient {
  final List<http.BaseRequest> requests = [];
  final http.Response Function(http.BaseRequest) responder;
  _FakeClient(this.responder);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final r = responder(request);
    return http.StreamedResponse(
      Stream.value(utf8.encode(r.body)), r.statusCode, headers: r.headers);
  }
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = Directory.systemTemp.path;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir,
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
}
