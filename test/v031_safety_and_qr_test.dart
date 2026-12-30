import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/address_book.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/sync/sync_source_share.dart';
import 'package:magic_schedule/core/sync/sync_targets.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';
import 'package:magic_schedule/core/utils/qr_utils.dart';

/// v0.3.1：可注入故障的假系统账号桥——模拟原生通道失败、权限缺失、账号重建等异常。
class _FaultyBridge implements SystemAccountBridge {
  @override
  Future<Set<String>> pullDeletedEventUids() async => const <String>{};

  Set<String> deletedSourceIds = <String>{};
  bool supported = true;
  bool accountExists = true;
  bool contactsAccountExists = true;
  bool contactsPermission = true;
  bool pullFails = false;
  String accountName = kSystemAccountName;
  List<SystemContactRow> systemContacts = [];
  final Map<String, String> contactIds = {};
  List<Map<String, Object?>> pushedContacts = [];
  int _nextPid = 9000;

  @override
  bool get isSupported => true;

  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}

  @override
  Future<SystemAccountStatus> status() async => SystemAccountStatus(
        supported: supported,
        accountExists: accountExists,
        accountName: accountName,
        contactsAccountExists: contactsAccountExists,
        contactsPermission: contactsPermission,
        contactsCount: systemContacts.length,
        eventsCount: 0,
        contactsSyncable: contactsAccountExists,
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
    contactsAccountExists = true;
    return status();
  }

  @override
  Future<void> updatePeriodicSync(int minutes) async {}
  @override
  Future<void> scheduleBackgroundSync({required int minutes, required bool enabled}) async {}
  @override
  Future<void> removeAccount() async {
    accountExists = false;
    contactsAccountExists = false;
    systemContacts = [];
    pushedContacts = [];
  }

  @override
  Future<Map<String, String>> pushContacts(List<Map<String, Object?>> contacts) async {
    pushedContacts = contacts;
    final rows = <SystemContactRow>[];
    for (final c in contacts) {
      final uid = c['uid'] as String;
      final pid = contactIds.putIfAbsent(uid, () => '${_nextPid++}');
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
  Future<List<SystemContactRow>?> pullContacts() async {
    if (pullFails) return null;
    return systemContacts;
  }

  @override
  Future<List<SystemContactRow>> pullOtherContacts() async => const [];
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
  Future<void> ackContacts() async {}
  @override
  Future<void> pushEvents(List<Map<String, Object?>> events) async {}
  @override
  Future<List<SystemEventRow>> pullEvents() async => const [];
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  final db = AppDatabase.instance;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v031_safety_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await db.database;
  });

  setUp(() async {
    await db.clearAllContacts();
    await db.setSetting(SyncTargets.defaultContactBookSettingKey, '');
  });

  Future<Contact> seedMirrored(_FaultyBridge fake, SystemAccountSyncService service, String name) async {
    final c = Contact.create(displayName: name, phones: const [ContactValue('13800000001')]);
    await db.saveContact(c);
    await service.sync(contacts: true, calendar: false, importOther: false);
    return c;
  }

  test('通道不可用（supported=false）时跳过联系人同步，不删除本地联系人', () async {
    final fake = _FaultyBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final c = await seedMirrored(fake, service, '本地甲');
    expect((await db.getContactByUid(c.uid))!.nativeSyncHash, isNotNull);

    fake.supported = false;
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.ok, isFalse);
    expect(r.error, contains('通道不可用'));
    expect(r.contactsDeleted, 0);
    final after = await db.getContactByUid(c.uid);
    expect(after, isNotNull);
    expect(after!.deleted, isFalse);
  });

  test('缺少通讯录权限时跳过联系人同步，不删除本地联系人', () async {
    final fake = _FaultyBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final c = await seedMirrored(fake, service, '本地乙');

    fake.contactsPermission = false;
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.ok, isFalse);
    expect(r.error, contains('通讯录权限'));
    expect(r.contactsDeleted, 0);
    expect((await db.getContactByUid(c.uid))!.deleted, isFalse);
  });

  test('读取系统通讯录失败（pullContacts 返回 null）时不传播删除', () async {
    final fake = _FaultyBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final c = await seedMirrored(fake, service, '本地丙');

    fake.pullFails = true;
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.ok, isFalse);
    expect(r.error, contains('读取系统通讯录失败'));
    expect(r.contactsDeleted, 0);
    expect((await db.getContactByUid(c.uid))!.deleted, isFalse);
  });

  test('联系人账号本次重建（空镜像）不传播删除，并把本地联系人重新推回系统', () async {
    final fake = _FaultyBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final c = await seedMirrored(fake, service, '本地丁');

    // 模拟「神奇通讯录」账号被 ROM 清理后重建：账号不存在、系统侧无任何联系人
    fake.contactsAccountExists = false;
    fake.systemContacts = [];
    fake.pushedContacts = [];
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.contactsDeleted, 0);
    expect((await db.getContactByUid(c.uid))!.deleted, isFalse);
    expect(fake.pushedContacts.any((x) => x['uid'] == c.uid), isTrue);
  });

  test('系统侧拉取为空时触发熔断：不删除本地，改为重新镜像回系统', () async {
    final fake = _FaultyBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final c = await seedMirrored(fake, service, '本地戊');

    fake.systemContacts = [];
    fake.pushedContacts = [];
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.contactsDeleted, 0);
    expect((await db.getContactByUid(c.uid))!.deleted, isFalse);
    expect(fake.pushedContacts.any((x) => x['uid'] == c.uid), isTrue);
    expect(fake.systemContacts.any((x) => x.sourceId == c.uid), isTrue);
  });

  test('系统侧单条删除仍正常传播到本地', () async {
    final fake = _FaultyBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final a = await seedMirrored(fake, service, '甲');
    final b = Contact.create(displayName: '乙', phones: const [ContactValue('13800000002')]);
    final d = Contact.create(displayName: '丙', phones: const [ContactValue('13800000003')]);
    await db.saveContact(b);
    await db.saveContact(d);
    await service.sync(contacts: true, calendar: false, importOther: false);

    fake.systemContacts.removeWhere((x) => x.sourceId == a.uid);
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.contactsDeleted, 1);
    expect((await db.getContactByUid(a.uid))!.deleted, isTrue);
    expect((await db.getContactByUid(b.uid))!.deleted, isFalse);
    expect((await db.getContactByUid(d.uid))!.deleted, isFalse);
  });

  test('系统侧一次性缺失超过一半（批量异常）触发熔断，不传播删除', () async {
    final fake = _FaultyBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final seeded = <Contact>[];
    for (final n in ['A', 'B', 'C', 'D']) {
      seeded.add(Contact.create(displayName: '批量$n', phones: [ContactValue('1380000$n')]));
      await db.saveContact(seeded.last);
    }
    await service.sync(contacts: true, calendar: false, importOther: false);
    expect(fake.systemContacts.length, 4);

    // 4 条里突然消失 3 条（超过一半）→ 熔断
    final keep = fake.systemContacts.first;
    fake.systemContacts = [keep];
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.contactsDeleted, 0);
    final alive = await db.getContacts();
    expect(alive.length, 4);
    expect(fake.systemContacts.length, 4);
  });

  test('默认写入通讯录规则：设置项优先、失效回退首个可写、无可用返回 null', () {
    const books = <Map<String, Object?>>[
      {'id': 'b1', 'kind': 'carddav', 'enabled': 1, 'read_only': 0},
      {'id': 'b2', 'kind': 'carddav', 'enabled': 1, 'read_only': 0},
      {'id': 'b3', 'kind': 'carddav', 'enabled': 1, 'read_only': 1},
      {'id': 'b4', 'kind': 'carddav', 'enabled': 0, 'read_only': 0},
      {'id': 'local_x', 'kind': 'local', 'enabled': 1, 'read_only': 0},
    ];
    expect(
        SyncTargets.defaultRemoteBook(
            {SyncTargets.defaultContactBookSettingKey: 'b2'}, books),
        'b2');
    // 设置为只读/停用/不存在 → 回退到第一个启用且可写
    expect(
        SyncTargets.defaultRemoteBook(
            {SyncTargets.defaultContactBookSettingKey: 'b3'}, books),
        'b1');
    expect(
        SyncTargets.defaultRemoteBook(
            {SyncTargets.defaultContactBookSettingKey: 'b4'}, books),
        'b1');
    expect(
        SyncTargets.defaultRemoteBook(
            {SyncTargets.defaultContactBookSettingKey: 'ghost'}, books),
        'b1');
    expect(SyncTargets.defaultRemoteBook(const {}, books), 'b1');
    expect(
        SyncTargets.defaultRemoteBook(const {}, const [
          {'id': 'b3', 'kind': 'carddav', 'enabled': 1, 'read_only': 1},
        ]),
        isNull);
  });

  test('系统通讯录新建联系人写入默认远程通讯录', () async {
    final fake = _FaultyBridge();
    final service = SystemAccountSyncService(bridge: fake);
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final id in ['bookA', 'bookB']) {
      await db.upsertAddressBook({
        'id': id,
        'name': id,
        'color_hex': '#2563EB',
        'kind': 'carddav',
        'account_id': 'acc1',
        'url': 'https://nas.example.com/carddav/u/$id/',
        'read_only': 0,
        'enabled': 1,
        'created_at': now,
        'sort_order': id == 'bookA' ? 10 : 20,
      });
    }
    await db.setSetting(SyncTargets.defaultContactBookSettingKey, 'bookB');

    fake.systemContacts.add(SystemContactRow(
      sourceId: '',
      providerId: '7001',
      displayName: '系统新建联系人',
      phones: const [ContactValue('13900000009')],
      updatedAt: now,
    ));
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.contactsPulled, 1);
    final created = (await db.getContacts()).firstWhere((c) => c.displayName == '系统新建联系人');
    expect(created.bookIds.contains(AddressBook.systemDefaultId), isFalse); // v0.3.4：移除占位通讯录
    expect(created.bookIds.contains('bookB'), isTrue);
    expect(created.bookIds.contains('bookA'), isFalse);

    // 清理测试通讯录
    await db.deleteAddressBook('bookA');
    await db.deleteAddressBook('bookB');
  });

  test('远程服务器二维码：加密字符串编解码往返与二维码矩阵生成', () async {
    const share = SyncSourceShare(
      protocol: 'caldav',
      provider: 'synology',
      displayName: '群晖日历',
      baseUrl: 'https://nas.example.com:5001/caldav/user/',
      username: 'user',
      password: 'app-pass-123',
      allowSelfSigned: true,
    );
    final token = await SyncSourceShareCodec.encode(share);
    expect(token.startsWith(SyncSourceShareCodec.prefix), isTrue);
    final decoded = await SyncSourceShareCodec.decode(token);
    expect(decoded.protocol, 'caldav');
    expect(decoded.provider, 'synology');
    expect(decoded.displayName, '群晖日历');
    expect(decoded.baseUrl, share.baseUrl);
    expect(decoded.username, 'user');
    expect(decoded.password, 'app-pass-123');
    expect(decoded.allowSelfSigned, isTrue);

    final modules = buildQrModules(token);
    expect(modules.length, greaterThan(20));
    expect(modules.first.where((m) => m).isNotEmpty, isTrue);

    await expectLater(
      SyncSourceShareCodec.decode('SQTaksSync1.invalid'),
      throwsA(isA<FormatException>()),
    );
  });
}
