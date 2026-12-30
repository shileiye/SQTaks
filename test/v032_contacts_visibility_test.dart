import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/address_book.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/sync/sync_targets.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';
import 'package:magic_schedule/core/sync/system_contact_cache.dart';

/// v0.3.2：假系统账号桥——可模拟「分账号显示」设置缺失与其他账号联系人。
class _VisibilityBridge implements SystemAccountBridge {
  @override
  Future<Set<String>> pullDeletedEventUids() async => const <String>{};

  Set<String> deletedSourceIds = <String>{};
  bool accountExists = true;
  bool contactsAccountExists = true;
  bool contactsPermission = true;
  bool contactsSettingsVisible = true;
  int ensureCalls = 0;
  List<SystemContactRow> systemContacts = [];
  List<SystemContactRow> otherContacts = [];
  final Map<String, String> contactIds = {};
  List<Map<String, Object?>> pushedContacts = [];
  int _nextPid = 8000;

  @override
  bool get isSupported => true;

  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}

  @override
  Future<SystemAccountStatus> status() async => SystemAccountStatus(
        supported: true,
        accountExists: accountExists,
        accountName: kSystemAccountName,
        contactsAccountExists: contactsAccountExists,
        contactsPermission: contactsPermission,
        contactsSettingsVisible: contactsSettingsVisible,
        contactsCount: systemContacts.length,
        contactsSyncable: contactsAccountExists,
        calendarSyncable: accountExists,
        autoSync: accountExists,
      );

  @override
  Future<SystemAccountStatus> ensureAccount({
    String accountName = kSystemAccountName,
    int periodSeconds = 0,
  }) async {
    ensureCalls++;
    accountExists = true;
    contactsAccountExists = true;
    contactsSettingsVisible = true;
    return status();
  }

  @override
  Future<void> updatePeriodicSync(int minutes) async {}
  @override
  Future<void> scheduleBackgroundSync({required int minutes, required bool enabled}) async {}
  @override
  Future<void> removeAccount() async {}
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
        phones: values(c['phones']),
        emails: values(c['emails']),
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
    tempDir = Directory.systemTemp.createTempSync('magic_v032_visibility_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await db.database;
  });

  setUp(() async {
    await db.clearAllContacts();
    await db.setSetting(SyncTargets.defaultContactBookSettingKey, '');
    final raw = await db.database;
    // deleteAddressBook 仅删除本地通讯录；测试用的 CardDAV 通讯录直接清理
    await raw.delete('contact_books', where: "book_id IN ('bookA', 'bookB')");
    await raw.delete('address_books', where: "id IN ('bookA', 'bookB')");
    await db.setSetting(SystemContactCacheBooks.accountsSettingKey, '{}');
    final cacheBooks = (await db.getAddressBooks())
        .where((b) => SystemContactCacheBooks.isCacheBookId(b['id'] as String))
        .map((b) => b['id'] as String)
        .toList();
    for (final id in cacheBooks) {
      await raw.delete('contact_books', where: 'book_id = ?', whereArgs: [id]);
      await raw.delete('address_books', where: 'id = ?', whereArgs: [id]);
    }
  });

  Future<void> seedBooks() async {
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
  }

  test('状态解析：contactsSettingsVisible 缺省为 true，显式 false 时识别为未写入', () {
    final missing = SystemAccountStatus.fromMap(const {
      'supported': true,
      'accountExists': true,
      'contactsAccountExists': true,
    });
    expect(missing.contactsSettingsVisible, isTrue);
    final hidden = SystemAccountStatus.fromMap(const {
      'supported': true,
      'accountExists': true,
      'contactsAccountExists': true,
      'contactsSettingsVisible': false,
    });
    expect(hidden.contactsSettingsVisible, isFalse);
  });

  test('v0.3.5：显示设置诊断值缺失时同步不再调用 ensureAccount（恢复 v0.3.1 行为，避免同步循环）', () async {
    final fake = _VisibilityBridge()..contactsSettingsVisible = false;
    final service = SystemAccountSyncService(bridge: fake);
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.ok, isTrue);
    expect(fake.ensureCalls, 0);
  });

  test('显示设置正常且账号存在时不重复调用 ensureAccount', () async {
    final fake = _VisibilityBridge();
    final service = SystemAccountSyncService(bridge: fake);
    await service.sync(contacts: true, calendar: false, importOther: false);
    expect(fake.ensureCalls, 0);
  });

  test('导入其他账号联系人：按系统分账号建缓存通讯录，不推远程、不镜像神奇通讯录', () async {
    await seedBooks();
    await db.setSetting(SyncTargets.defaultContactBookSettingKey, 'bookB');
    final fake = _VisibilityBridge()
      ..otherContacts = [
        const SystemContactRow(
          sourceId: '',
          providerId: '6101',
          displayName: '小米账号联系人',
          phones: [ContactValue('13700000001')],
          rawContactId: '101',
          accountName: '小米账号',
          accountType: 'com.xiaomi.account',
        ),
        const SystemContactRow(
          sourceId: '',
          providerId: '6102',
          displayName: '本机联系人',
          phones: [ContactValue('13700000002')],
          emails: [ContactValue('local@example.com', type: 'home')],
          rawContactId: '102',
        ),
      ];
    final service = SystemAccountSyncService(bridge: fake);
    final n = await service.importOtherAccountContacts();
    expect(n, 2);
    final contacts = await db.getContacts();
    expect(contacts.length, 2);
    final mi = contacts.firstWhere((c) => c.displayName == '小米账号联系人');
    expect(mi.isSystemCached, isTrue);
    expect(mi.nativeRawId, '101');
    expect(mi.nativeAccountName, '小米账号');
    expect(mi.syncBirthday, isFalse);
    expect(mi.syncEvents, isFalse);
    expect(mi.bookIds.contains(SystemContactCacheBooks.bookIdFor('com.xiaomi.account', '小米账号')), isTrue);
    expect(mi.bookIds.contains('bookB'), isFalse);
    expect(mi.bookIds.contains(AddressBook.systemDefaultId), isFalse);
    // 不镜像到「神奇通讯录」
    expect(fake.systemContacts.isEmpty, isTrue);
    expect(fake.pushedContacts.isEmpty, isTrue);
    // 再次导入不会重复
    final again = await service.importOtherAccountContacts();
    expect(again, 0);
    expect((await db.getContacts()).length, 2);
  });

  test('分账号缓存通讯录按系统账号名称分别建立', () async {
    final fake = _VisibilityBridge()
      ..otherContacts = [
        const SystemContactRow(
          sourceId: '', providerId: '6201', displayName: '本机联系人',
          phones: [ContactValue('13600000001')], rawContactId: '201',
        ),
        const SystemContactRow(
          sourceId: '', providerId: '6202', displayName: 'Google 联系人',
          phones: [ContactValue('13600000002')], rawContactId: '202',
          accountName: 'me@gmail.com', accountType: 'com.google',
        ),
      ];
    final service = SystemAccountSyncService(bridge: fake);
    expect(await service.importOtherAccountContacts(), 2);
    final books = await db.getAddressBooks();
    final cacheBooks = books
        .where((b) => SystemContactCacheBooks.isCacheBookId(b['id'] as String))
        .toList();
    expect(cacheBooks.length, 2);
    expect(cacheBooks.map((b) => b['name']).contains('系统通讯录 · 本机'), isTrue);
    expect(cacheBooks.map((b) => b['name']).contains('系统通讯录 · me@gmail.com'), isTrue);
    expect(cacheBooks.every((b) => b['kind'] == 'system'), isTrue);
  });
}
