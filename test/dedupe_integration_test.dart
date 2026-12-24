import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';

/// 真实群晖服务器去重联调（默认跳过）：
/// SYNOLOGY_URL / SYNOLOGY_CARDDAV_URL / SYNOLOGY_USER / SYNOLOGY_PASS
void main() {
  final calUrl = Platform.environment['SYNOLOGY_URL'];
  final cardUrl = Platform.environment['SYNOLOGY_CARDDAV_URL'];
  final user = Platform.environment['SYNOLOGY_USER'];
  final pass = Platform.environment['SYNOLOGY_PASS'];

  IOClient rawClient() {
    final hc = HttpClient();
    hc.badCertificateCallback = (_, __, ___) => true;
    final proxy = Platform.environment['HTTP_PROXY'] ?? Platform.environment['http_proxy'];
    if (proxy != null && proxy.isNotEmpty) {
      final ep = proxy.replaceFirst(RegExp(r'^https?://'), '').replaceAll(RegExp(r'/+$'), '');
      hc.findProxy = (uri) => 'PROXY $ep';
    }
    return IOClient(hc);
  }

  test('CalDAV 真实服务器：本地较新的相同标题/时间/提醒条目覆盖远端且不重复', () async {
    if (calUrl == null || user == null || pass == null) {
      // ignore: avoid_print
      print('SKIP: 未设置 SYNOLOGY_URL / SYNOLOGY_USER / SYNOLOGY_PASS');
      return;
    }
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.createTempSync('magic_dedupe_cal_').path,
    );
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllItems();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final title = '去重联调-$stamp';
    final start = DateTime.utc(2031, 6, 15, 3, 17);
    final end = start.add(const Duration(hours: 1));
    final remoteUid = 'dedupe-remote-$stamp';
    final remoteFile = 'dedupe-remote-$stamp.ics';
    final remoteHref = Uri.parse('https://n.iyun.org:50443/caldav.php/t1/home/$remoteFile');
    final auth = 'Basic ${base64Encode(utf8.encode('$user:$pass'))}';
    final client = rawClient();
    String stampUtc(DateTime d) {
      final u = d.toUtc();
      return '${u.year}${u.month.toString().padLeft(2, '0')}${u.day.toString().padLeft(2, '0')}T'
          '${u.hour.toString().padLeft(2, '0')}${u.minute.toString().padLeft(2, '0')}00Z';
    }

    final ics = 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Test//Dedupe//ZH\r\n'
        'BEGIN:VEVENT\r\nUID:$remoteUid\r\nDTSTAMP:20261220T000000Z\r\n'
        'LAST-MODIFIED:20261220T000000Z\r\nSUMMARY:$title\r\n'
        'DTSTART:${stampUtc(start)}\r\nDTEND:${stampUtc(end)}\r\n'
        'END:VEVENT\r\nEND:VCALENDAR\r\n';
    final put = await client.put(remoteHref,
        headers: {'Authorization': auth, 'Content-Type': 'text/calendar; charset=utf-8'},
        body: ics);
    expect(put.statusCode, anyOf([200, 201, 204]), reason: put.body);

    // 本地同标题、同时间、同提醒（无提醒），更新时间晚于远端 LAST-MODIFIED
    final local = ScheduleItem(
      uid: 'dedupe-local-$stamp',
      kind: ItemKind.event,
      title: title,
      description: '本地较新内容',
      calendarId: 'local_work',
      startAt: start,
      endAt: end,
      alarmMinutes: const [],
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 23),
    );
    await AppDatabase.instance.saveItem(local, bumpVersion: false);
    const accountId = 'dedupe_cal_integration';
    final account = <String, Object?>{
      'id': accountId,
      'protocol': 'caldav',
      'provider': 'synology',
      'display_name': '去重联调 CalDAV',
      'base_url': calUrl,
      'username': user,
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    };
    await AppDatabase.instance.upsertSyncAccount(account);
    final engine = SyncEngine(allowSelfSigned: true, secretReader: (_) async => pass);
    final result = await engine.syncAccount(account);
    // ignore: avoid_print
    print('CAL DEDUPE SYNC: $result');
    expect(result.ok, isTrue, reason: result.error);
    expect(result.merged, greaterThanOrEqualTo(1));

    final items = await AppDatabase.instance.getItems(kind: ItemKind.event);
    final sameTitle = items.where((i) => i.title == title).toList();
    // ignore: avoid_print
    print('CAL DEDUPE SAME TITLE COUNT=${sameTitle.length} UID=${sameTitle.map((e) => e.uid).toList()}');
    expect(sameTitle.length, 1);
    expect(sameTitle.single.uid, remoteUid);
    expect(sameTitle.single.description, '本地较新内容');

    final remoteGet = await client.get(remoteHref, headers: {'Authorization': auth});
    expect(remoteGet.statusCode, 200);
    expect(remoteGet.body, contains('UID:$remoteUid'));
    await client.delete(remoteHref, headers: {'Authorization': auth});
    await AppDatabase.instance.clearAllItems();
    client.close();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('CardDAV 真实服务器：同电话联系人本地较新时覆盖远端且不重复', () async {
    if (cardUrl == null || user == null || pass == null) {
      // ignore: avoid_print
      print('SKIP: 未设置 SYNOLOGY_CARDDAV_URL / SYNOLOGY_USER / SYNOLOGY_PASS');
      return;
    }
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.createTempSync('magic_dedupe_card_').path,
    );
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllContacts();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final digits = (stamp % 100000000).toString().padLeft(8, '0');
    final phoneDigits = '199$digits'; // 11 位唯一测试号码
    final remoteUid = 'dedupe-card-remote-$stamp';
    final remoteHref = Uri.parse(cardUrl.endsWith('/') ? cardUrl : '$cardUrl/')
        .resolve('dedupe-card-remote-$stamp.vcf');
    final auth = 'Basic ${base64Encode(utf8.encode('$user:$pass'))}';
    final client = rawClient();
    final vcf = 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:$remoteUid\r\n'
        'FN:去重联系人$stamp\r\nTEL;TYPE=cell:$phoneDigits\r\n'
        'NOTE:远端旧备注\r\nREV:20261201T000000Z\r\nEND:VCARD\r\n';
    final put = await client.put(remoteHref,
        headers: {'Authorization': auth, 'Content-Type': 'text/vcard; charset=utf-8'},
        body: vcf);
    expect(put.statusCode, anyOf([200, 201, 204]), reason: put.body);

    final local = Contact(
      uid: 'dedupe-card-local-$stamp',
      displayName: '去重联系人$stamp',
      phones: [ContactValue('+86 $phoneDigits', type: 'cell')],
      note: '本地新备注',
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.now().toUtc(),
    );
    await AppDatabase.instance.saveContact(local, bumpVersion: false);
    const accountId = 'dedupe_card_integration';
    final account = <String, Object?>{
      'id': accountId,
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': '去重联调 CardDAV',
      'base_url': cardUrl,
      'username': user,
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    };
    await AppDatabase.instance.upsertSyncAccount(account);
    final engine = SyncEngine(allowSelfSigned: true, secretReader: (_) async => pass);
    final result = await engine.syncAccount(account);
    // ignore: avoid_print
    print('CARD DEDUPE SYNC: $result');
    expect(result.ok, isTrue, reason: result.error);
    expect(result.merged, greaterThanOrEqualTo(1));

    final contacts = await AppDatabase.instance.getContacts();
    final matches = contacts.where((c) => c.phones.any((p) => p.value.contains(phoneDigits))).toList();
    // ignore: avoid_print
    print('CARD DEDUPE MATCHES=${matches.map((c) => '${c.uid}|${c.note}').toList()}');
    expect(matches.length, 1);
    expect(matches.single.uid, remoteUid);
    expect(matches.single.note, '本地新备注');

    final remoteGet = await client.get(remoteHref, headers: {'Authorization': auth});
    expect(remoteGet.statusCode, 200);
    expect(remoteGet.body, contains('UID:$remoteUid'));
    await client.delete(remoteHref, headers: {'Authorization': auth});
    await AppDatabase.instance.clearAllContacts();
    client.close();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
