import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';

/// 真实 Synology Calendar 联调测试（默认跳过）。
/// 运行方式：
/// SYNOLOGY_URL='https://.../caldav/' SYNOLOGY_USER='t1' SYNOLOGY_PASS='...' \
///   flutter test test/synology_integration_test.dart
void main() {
  final url = Platform.environment['SYNOLOGY_URL'];
  final user = Platform.environment['SYNOLOGY_USER'];
  final pass = Platform.environment['SYNOLOGY_PASS'];

  test('Synology CalDAV 发现、日程/任务拉取与双向推送', () async {
    if (url == null || user == null || pass == null) {
      // ignore: avoid_print
      print('SKIP: 未设置 SYNOLOGY_URL / SYNOLOGY_USER / SYNOLOGY_PASS');
      return;
    }
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.createTempSync('magic_schedule_synology_').path,
    );
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllItems();
    const accountId = 'synology_integration';
    final account = {
      'id': accountId,
      'protocol': 'caldav',
      'provider': 'synology',
      'display_name': '群晖测试服务器',
      'base_url': url,
      'username': user,
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    };
    await AppDatabase.instance.upsertSyncAccount(account);
    final probeClient = IOClient(HttpClient()..badCertificateCallback = (_, __, ___) => true);
    final probeResp = await probeClient.get(Uri.parse(url), headers: {
      'Authorization': 'Basic ${base64Encode(utf8.encode('$user:$pass'))}',
    });
    // ignore: avoid_print
    print('DIRECT PROBE STATUS=${probeResp.statusCode}');
    probeClient.close();
    final engine = SyncEngine(allowSelfSigned: true, secretReader: (_) async => pass);

    final first = await engine.syncAccount(account);
    // ignore: avoid_print
    print('FIRST SYNC: $first');
    expect(first.ok, isTrue, reason: first.error);
    expect(first.pulled, greaterThan(0));

    final items = await AppDatabase.instance.getItems();
    final events = items.where((i) => i.kind == ItemKind.event).toList();
    final tasks = items.where((i) => i.kind == ItemKind.task).toList();
    // ignore: avoid_print
    print('LOCAL EVENTS=${events.length} TASKS=${tasks.length}');
    expect(events.any((e) => e.title.contains('测试事件') || e.title.contains('无标题')), isTrue);
    expect(tasks.any((t) => t.title.contains('测试任务') || t.title.contains('的')), isTrue);

    final probe = ScheduleItem.create(
      kind: ItemKind.event,
      title: 'MagicSchedule 联调探针',
      calendarId: events.first.calendarId,
      startAt: DateTime.now().toUtc().add(const Duration(days: 3)),
      endAt: DateTime.now().toUtc().add(const Duration(days: 3, hours: 1)),
      alarmMinutes: const [],
    );
    await AppDatabase.instance.saveItem(probe, bumpVersion: false);
    final second = await engine.syncAccount(account);
    // ignore: avoid_print
    print('SECOND SYNC: $second');
    expect(second.ok, isTrue, reason: second.error);
    expect(second.pushed, greaterThan(0));

    final cal = await AppDatabase.instance.getCalendars(kind: 'event');
    final calRow = cal.firstWhere((c) => c['id'] == events.first.calendarId);
    final probeHref = Uri.parse(calRow['external_url'] as String)
        .resolve('${probe.uid.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_')}.ics');
    final client = IOClient(HttpClient()
      ..badCertificateCallback = (_, __, ___) => true);
    final auth = 'Basic ${base64Encode(utf8.encode('$user:$pass'))}';
    final get = await client.get(probeHref, headers: {'Authorization': auth});
    // ignore: avoid_print
    print('PROBE GET=${get.statusCode} HAS_UID=${get.body.contains(probe.uid)}');
    expect(get.statusCode, 200);
    expect(get.body, contains(probe.uid));
    await client.delete(probeHref, headers: {'Authorization': auth});
    client.close();
    await AppDatabase.instance.deleteItem(probe.uid, hard: true);
  });
}
