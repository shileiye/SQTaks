import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/address_book.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/providers/action_providers.dart';
import 'package:magic_schedule/core/sync/sync_targets.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';
import 'package:magic_schedule/core/sync/system_contact_cache.dart';

class _CacheBridge implements SystemAccountBridge {
  @override
  Future<Set<String>> pullDeletedEventUids() async => const <String>{};

  Set<String> deletedSourceIds = <String>{};
  bool supported = true;
  bool contactsPermission = true;
  List<SystemContactRow> systemContacts = [];
  List<SystemContactRow> otherContacts = [];
  List<Map<String, Object?>> pushedContacts = [];
  Map<String, String>? createResult;
  String? updatedRawId;
  Map<String, Object?>? updatedPayload;
  String? deletedRawId;
  int _nextPid = 9100;

  @override
  bool get isSupported => true;
  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}

  @override
  Future<SystemAccountStatus> status() async => SystemAccountStatus(
        supported: supported,
        accountExists: true,
        contactsAccountExists: true,
        contactsPermission: contactsPermission,
        contactsSyncable: true,
        calendarSyncable: true,
        autoSync: true,
      );

  @override
  Future<SystemAccountStatus> ensureAccount({
    String accountName = kSystemAccountName,
    int periodSeconds = 0,
  }) =>
      status();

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
      final pid = '${_nextPid++}';
      rows.add(SystemContactRow(
        sourceId: c['uid'].toString(),
        providerId: pid,
        displayName: c['displayName'].toString(),
      ));
    }
    systemContacts = rows;
    return {for (final r in rows) r.sourceId: r.providerId};
  }

  @override
  Future<List<SystemContactRow>?> pullContacts() async => systemContacts;
  @override
  Future<List<SystemContactRow>> pullOtherContacts() async => otherContacts;

  @override
  Future<Map<String, String>?> createSystemContact(
    Map<String, Object?> contact, {
    String? accountName,
    String? accountType,
  }) async {
    createResult = {
      'rawContactId': '9001',
      'providerId': '9101',
      'accountName': accountName ?? '',
      'accountType': accountType ?? '',
    };
    return createResult;
  }

  @override
  Future<bool> updateSystemContact(String rawContactId, Map<String, Object?> contact) async {
    updatedRawId = rawContactId;
    updatedPayload = contact;
    return true;
  }

  @override
  Future<bool> deleteSystemContact(String rawContactId) async {
    deletedRawId = rawContactId;
    return true;
  }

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
  late _CacheBridge bridge;
  late ProviderContainer container;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v033_cache_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await db.database;
  });

  setUp(() async {
    await db.clearAllContacts();
    await db.setSetting('sync_mode', 'scheduled');
    await db.setSetting(SyncTargets.defaultContactBookSettingKey, '');
    await db.setSetting(SystemContactCacheBooks.accountsSettingKey, '{}');
    final raw = await db.database;
    await raw.delete('address_books', where: "id IN ('remoteA', 'remoteB')");
    final cacheBooks = (await db.getAddressBooks())
        .where((b) => SystemContactCacheBooks.isCacheBookId(b['id'] as String))
        .map((b) => b['id'] as String)
        .toList();
    for (final id in cacheBooks) {
      await raw.delete('contact_books', where: 'book_id = ?', whereArgs: [id]);
      await raw.delete('address_books', where: 'id = ?', whereArgs: [id]);
    }
    bridge = _CacheBridge();
    SystemAccountBridge.instance = bridge;
    container = ProviderContainer();
  });

  tearDown(() {
    container.dispose();
  });

  Future<void> seedRemoteBook(String id) async {
    await db.upsertAddressBook({
      'id': id,
      'name': id,
      'color_hex': '#2563EB',
      'kind': 'carddav',
      'account_id': 'acc1',
      'url': 'https://nas.example.com/carddav/u/$id/',
      'read_only': 0,
      'enabled': 1,
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'sort_order': 10,
    });
  }

  test('分账号缓存通讯录 ID 与标签稳定，本机账号固定为 sysacc_local', () {
    expect(SystemContactCacheBooks.bookIdFor('', ''), 'sysacc_local');
    expect(SystemContactCacheBooks.labelFor('', ''), '本机');
    expect(SystemContactCacheBooks.labelFor('com.xiaomi.account', '小米账号'), '小米账号');
    final id = SystemContactCacheBooks.bookIdFor('com.xiaomi.account', '小米账号');
    expect(id, startsWith('sysacc_'));
    expect(id, SystemContactCacheBooks.bookIdFor('com.xiaomi.account', '小米账号'));
    expect(SystemContactCacheBooks.bookNameFor('com.xiaomi.account', '小米账号'),
        '系统通讯录 · 小米账号');
    expect(SystemContactCacheBooks.accountsFromSettings(const {}), isEmpty);
  });

  test('系统缓存联系人不镜像到「神奇通讯录」；远程联系人仍正常镜像', () async {
    final service = SystemAccountSyncService(bridge: bridge);
    bridge.otherContacts = [
      const SystemContactRow(
        sourceId: '',
        providerId: '7001',
        displayName: '系统缓存联系人',
        phones: [ContactValue('13800000001')],
        rawContactId: '701',
        accountName: '小米账号',
        accountType: 'com.xiaomi.account',
      ),
    ];
    await service.importOtherAccountContacts();
    expect((await db.getContacts()).length, 1);
    expect(bridge.pushedContacts, isEmpty);

    final remote = Contact.create(displayName: '远程联系人', phones: const [ContactValue('13900000002')]);
    await db.saveContact(remote);
    await db.addContactToBook(remote.uid, 'remoteA');
    await service.sync(contacts: true, calendar: false, importOther: false);
    expect(bridge.pushedContacts.length, 1);
    expect(bridge.pushedContacts.first['uid'], remote.uid);
    expect(bridge.pushedContacts.any((c) => c['displayName'] == '系统缓存联系人'), isFalse);
  });

  test('缓存刷新：系统修改与删除同步到缓存；拉取为空不误清缓存', () async {
    final service = SystemAccountSyncService(bridge: bridge);
    bridge.otherContacts = [
      const SystemContactRow(
        sourceId: '', providerId: '7101', displayName: '张三',
        phones: [ContactValue('13700000001')], rawContactId: '711',
        accountName: '小米账号', accountType: 'com.xiaomi.account',
      ),
    ];
    expect(await service.importOtherAccountContacts(), 1);
    var cached = (await db.getContacts()).first;
    expect(cached.displayName, '张三');

    // 系统侧改名 → 缓存同步更新
    bridge.otherContacts = [
      const SystemContactRow(
        sourceId: '', providerId: '7101', displayName: '张三（改名）',
        phones: [ContactValue('13700000001')], rawContactId: '711',
        accountName: '小米账号', accountType: 'com.xiaomi.account',
      ),
    ];
    expect(await service.importOtherAccountContacts(), 0);
    cached = (await db.getContacts()).first;
    expect(cached.displayName, '张三（改名）');

    // 拉取失败/为空 → 不删缓存
    bridge.otherContacts = [];
    expect(await service.importOtherAccountContacts(), 0);
    expect((await db.getContacts()).length, 1);

    // 系统侧删除该 raw contact → 缓存硬删除
    bridge.otherContacts = [
      const SystemContactRow(
        sourceId: '', providerId: '7102', displayName: '李四',
        phones: [ContactValue('13700000002')], rawContactId: '712',
        accountName: '小米账号', accountType: 'com.xiaomi.account',
      ),
    ];
    await service.importOtherAccountContacts();
    final all = await db.getContacts(includeDeleted: true);
    expect(all.length, 1);
    expect(all.first.displayName, '李四');
  });

  test('应用内新建系统联系人：写系统账号、落分账号缓存通讯录，不推远程', () async {
    final actions = container.read(contactActionsProvider);
    final c = Contact.create(displayName: '新建系统联系人', phones: const [ContactValue('13600000001')]);
    await actions.save(c, systemAccount: const {'name': '小米账号', 'type': 'com.xiaomi.account'});
    expect(bridge.createResult, isNotNull);
    expect(bridge.createResult!['accountName'], '小米账号');
    final saved = (await db.getContacts()).first;
    expect(saved.nativeRawId, '9001');
    expect(saved.isSystemCached, isTrue);
    expect(saved.syncBirthday, isFalse);
    expect(saved.syncEvents, isFalse);
    expect(saved.bookIds, contains(SystemContactCacheBooks.bookIdFor('com.xiaomi.account', '小米账号')));
    expect(saved.bookIds.contains('remoteA'), isFalse);
    expect(saved.bookIds.contains(AddressBook.systemDefaultId), isFalse);
  });

  test('应用内编辑/删除系统缓存联系人：写回系统原账号 raw contact，不推远程', () async {
    final actions = container.read(contactActionsProvider);
    final service = SystemAccountSyncService(bridge: bridge);
    bridge.otherContacts = [
      const SystemContactRow(
        sourceId: '', providerId: '7201', displayName: '王五',
        phones: [ContactValue('13500000001')], rawContactId: '721',
        accountName: '小米账号', accountType: 'com.xiaomi.account',
      ),
    ];
    await service.importOtherAccountContacts();
    final cached = (await db.getContacts()).first;

    final edited = cached.copyWith(displayName: '王五（编辑）');
    await actions.save(edited);
    expect(bridge.updatedRawId, '721');
    expect(bridge.updatedPayload!['displayName'], '王五（编辑）');
    expect((await db.getContactByUid(cached.uid))!.displayName, '王五（编辑）');
    expect(bridge.pushedContacts, isEmpty);

    await actions.delete((await db.getContactByUid(cached.uid))!);
    expect(bridge.deletedRawId, '721');
    expect(await db.getContactByUid(cached.uid), isNull);
    expect(bridge.pushedContacts, isEmpty);
  });

  test('复制到远程通讯录：生成独立新联系人，原系统缓存联系人保持不动', () async {
    await seedRemoteBook('remoteA');
    final actions = container.read(contactActionsProvider);
    final service = SystemAccountSyncService(bridge: bridge);
    bridge.otherContacts = [
      const SystemContactRow(
        sourceId: '', providerId: '7301', displayName: '赵六',
        phones: [ContactValue('13400000001')], rawContactId: '731',
        accountName: '小米账号', accountType: 'com.xiaomi.account',
      ),
    ];
    await service.importOtherAccountContacts();
    final cached = (await db.getContacts()).first;

    final n = await actions.copyToRemoteBooks([cached], 'remoteA', triggerSync: false);
    expect(n, 1);
    final all = await db.getContacts();
    expect(all.length, 2);
    final copy = all.firstWhere((c) => c.uid != cached.uid);
    expect(copy.uid, isNot(cached.uid));
    expect(copy.displayName, '赵六');
    expect(copy.isSystemCached, isFalse);
    expect(copy.bookIds, contains('remoteA'));
    final original = await db.getContactByUid(cached.uid);
    expect(original!.bookIds.contains('remoteA'), isFalse);
    expect(original.isSystemCached, isTrue);
    expect(bridge.updatedRawId, isNull);
    expect(bridge.createResult, isNull);
  });
}
