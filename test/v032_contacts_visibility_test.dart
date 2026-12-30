import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/address_book.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/sync/sync_targets.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';

/// v0.3.2：假系统账号桥——可模拟「分账号显示」设置缺失与其他账号联系人。
class _VisibilityBridge implements SystemAccountBridge {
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

  test('分账号显示设置缺失时同步会自动自愈（调用 ensureAccount 写回显示设置）', () async {
    final fake = _VisibilityBridge()..contactsSettingsVisible = false;
    final service = SystemAccountSyncService(bridge: fake);
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.ok, isTrue);
    expect(fake.ensureCalls, 1);
    expect(fake.contactsSettingsVisible, isTrue);
  });

  test('显示设置正常且账号存在时不重复调用 ensureAccount', () async {
    final fake = _VisibilityBridge();
    final service = SystemAccountSyncService(bridge: fake);
    await service.sync(contacts: true, calendar: false, importOther: false);
    expect(fake.ensureCalls, 0);
  });

  test('导入其他账号联系人：写入缓存、系统镜像与默认远程通讯录，且不重复导入', () async {
    await seedBooks();
    await db.setSetting(SyncTargets.defaultContactBookSettingKey, 'bookB');
    final fake = _VisibilityBridge()
      ..otherContacts = [
        const SystemContactRow(
          sourceId: '',
          providerId: '6101',
          displayName: '小米账号联系人',
          phones: [ContactValue('13700000001')],
        ),
        const SystemContactRow(
          sourceId: '',
          providerId: '6102',
          displayName: '本地联系人',
          phones: [ContactValue('13700000002')],
          emails: [ContactValue('local@example.com', type: 'home')],
        ),
      ];
    final service = SystemAccountSyncService(bridge: fake);
    final n = await service.importOtherAccountContacts();
    expect(n, 2);
    final contacts = await db.getContacts();
    expect(contacts.length, 2);
    final imported = contacts.firstWhere((c) => c.displayName == '小米账号联系人');
    expect(imported.bookIds.contains(AddressBook.systemDefaultId), isTrue);
    expect(imported.bookIds.contains('bookB'), isTrue);
    expect(imported.bookIds.contains('bookA'), isFalse);
    // 已镜像到「神奇通讯录」系统账号
    expect(fake.systemContacts.any((r) => r.sourceId == imported.uid), isTrue);
    // 再次导入不会重复
    final again = await service.importOtherAccountContacts();
    expect(again, 0);
    expect((await db.getContacts()).length, 2);
  });

  test('导入其他账号联系人：无可用远程通讯录时仅保留系统与缓存', () async {
    final fake = _VisibilityBridge()
      ..otherContacts = [
        const SystemContactRow(
          sourceId: '',
          providerId: '6201',
          displayName: '无远程落点联系人',
          phones: [ContactValue('13600000001')],
        ),
      ];
    final service = SystemAccountSyncService(bridge: fake);
    final n = await service.importOtherAccountContacts();
    expect(n, 1);
    final imported = (await db.getContacts()).first;
    expect(imported.bookIds.contains(AddressBook.systemDefaultId), isTrue);
    expect(imported.bookIds.where((b) => b.startsWith('book')).isEmpty, isTrue);
    expect(fake.systemContacts.any((r) => r.sourceId == imported.uid), isTrue);
  });
}
