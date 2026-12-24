import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/sync/contact_schedule_sync.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';

/// 真实 Synology Contacts（CardDAV）联调测试（默认跳过）。
/// 运行方式：
/// SYNOLOGY_CARDDAV_URL='https://.../carddav/t1/<地址簿ID>/' SYNOLOGY_USER='t1' SYNOLOGY_PASS='...' \
///   flutter test test/carddav_integration_test.dart
void main() {
  final url = Platform.environment['SYNOLOGY_CARDDAV_URL'];
  final user = Platform.environment['SYNOLOGY_USER'];
  final pass = Platform.environment['SYNOLOGY_PASS'];

  test('群晖 CardDAV 拉取、vCard 3.0 推送、生日/事件生成日程与清理', () async {
    if (url == null || user == null || pass == null) {
      // ignore: avoid_print
      print('SKIP: 未设置 SYNOLOGY_CARDDAV_URL / SYNOLOGY_USER / SYNOLOGY_PASS');
      return;
    }
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.createTempSync('magic_carddav_').path,
    );
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllItems();
    await AppDatabase.instance.clearAllContacts();
    const accountId = 'synology_carddav_integration';
    final account = <String, Object?>{
      'id': accountId,
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': '群晖 Contacts 测试',
      'base_url': url,
      'username': user,
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    };
    await AppDatabase.instance.upsertSyncAccount(account);
    final engine = SyncEngine(allowSelfSigned: true, secretReader: (_) async => pass);

    // 1) 首次拉取现有联系人
    final first = await engine.syncAccount(account);
    // ignore: avoid_print
    print('CARDDAV FIRST: $first');
    expect(first.ok, isTrue, reason: first.error);
    expect(first.pulled, greaterThan(0));
    final remoteContacts = await AppDatabase.instance.getContacts();
    // ignore: avoid_print
    print('CARDDAV CONTACTS=${remoteContacts.map((c) => c.displayName).toList()}');
    expect(remoteContacts.any((c) => c.displayName.contains('张') || c.phoneOrEmail().isNotEmpty), isTrue);

    // 联系人同步后自动对账出生日/事件日程
    final generatedAfterPull = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((i) => ContactScheduleSync.isGeneratedUid(i.uid))
        .toList();
    // ignore: avoid_print
    print('CARDDAV GENERATED AFTER PULL=${generatedAfterPull.length}');
    expect(generatedAfterPull, isNotEmpty);

    // 2) 新建联系人并推送
    final probe = Contact.create(
      displayName: '同步探针',
      phones: const [ContactValue('13800001234', type: 'cell')],
      emails: const [ContactValue('probe@example.com', type: 'home')],
      note: 'CardDAV 联调探针，可删除',
      birthday: const ContactDate(year: 1995, month: 4, day: 15),
      events: const [ContactEvent(label: '探针纪念日', date: ContactDate(year: 2020, month: 6, day: 1))],
    );
    await AppDatabase.instance.saveContact(probe);
    // v0.0.5：联系人需归属到指定通讯录后才会推送到该远程地址簿
    final books = await AppDatabase.instance.getAddressBooks();
    final targetBook = books.firstWhere(
        (b) => b['kind'] == 'carddav' && (b['url'] as String).startsWith(url));
    await AppDatabase.instance.addContactToBook(probe.uid, targetBook['id'] as String);
    final second = await engine.syncAccount(account);
    // ignore: avoid_print
    print('CARDDAV SECOND: $second');
    expect(second.ok, isTrue, reason: second.error);
    expect(second.pushed, greaterThan(0));

    final client = IOClient(HttpClient()..badCertificateCallback = (_, __, ___) => true);
    final auth = 'Basic ${base64Encode(utf8.encode('$user:$pass'))}';
    final probeUrl = Uri.parse(url.endsWith('/') ? url : '$url/')
        .resolve('${probe.uid}.vcf');
    final get = await client.get(probeUrl, headers: {'Authorization': auth});
    // ignore: avoid_print
    print('CARDDAV PROBE GET=${get.statusCode} hasBday=${get.body.contains('BDAY:19950415')} hasEvent=${get.body.contains('X-ABDATE:20200601')}');
    expect(get.statusCode, 200);
    expect(get.body, contains('VERSION:3.0'));
    expect(get.body, contains('FN:同步探针'));
    expect(get.body, contains('BDAY:19950415'));
    expect(get.body, contains('X-ABDATE:20200601'));

    // 生日/事件开关生效：生成两条每年全天事件
    final probeEvents = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((i) => i.uid.contains(probe.uid))
        .toList();
    // ignore: avoid_print
    print('CARDDAV PROBE SCHEDULE=${probeEvents.map((e) => '${e.title}|${e.rrule}|allDay=${e.allDay}').toList()}');
    expect(probeEvents.length, 2);
    expect(probeEvents.every((e) => e.allDay && e.rrule == 'FREQ=YEARLY'), isTrue);

    // 关闭生日同步开关 → 立即移除生日事件并同步联系人
    final savedProbe = (await AppDatabase.instance.getContactByUid(probe.uid))!;
    await AppDatabase.instance.saveContact(savedProbe.copyWith(syncBirthday: false));
    await ContactScheduleSync.reconcile();
    final afterToggle = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((i) => i.uid.contains(probe.uid))
        .toList();
    expect(afterToggle.length, 1);
    expect(afterToggle.single.uid, startsWith(ContactScheduleSync.eventPrefix));

    // 3) 删除探针联系人 → 远端删除 + 生成事件清理
    await AppDatabase.instance.deleteContact(probe.uid);
    final third = await engine.syncAccount(account);
    // ignore: avoid_print
    print('CARDDAV THIRD: $third');
    expect(third.ok, isTrue, reason: third.error);
    expect(third.pushed, greaterThan(0));
    final gone = await client.get(probeUrl, headers: {'Authorization': auth});
    // ignore: avoid_print
    print('CARDDAV PROBE AFTER DELETE=${gone.statusCode}');
    expect(gone.statusCode, 404);
    final remainingProbeEvents = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((i) => i.uid.contains(probe.uid))
        .toList();
    expect(remainingProbeEvents, isEmpty);
    client.close();
  });
}

extension on Contact {
  String phoneOrEmail() =>
      phones.isNotEmpty || emails.isNotEmpty ? 'x' : '';
}
