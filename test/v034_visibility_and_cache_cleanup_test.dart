import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/address_book.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/sync/cache_reconcile.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';

/// v0.3.4：可控权限/账户来源的假桥。
class _SourcesBridge implements SystemAccountBridge {
  @override
  Future<Set<String>> pullDeletedEventUids() async => const <String>{};

  Set<String> deletedSourceIds = <String>{};
  bool supported = true;
  bool contactsPermission = false;
  bool accountExists = false;
  bool contactsAccountExists = false;
  bool calendarSyncable = false;

  @override
  bool get isSupported => supported;
  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}

  @override
  Future<SystemAccountStatus> status() async => SystemAccountStatus(
        supported: supported,
        accountExists: accountExists,
        contactsAccountExists: contactsAccountExists,
        contactsPermission: contactsPermission,
        calendarSyncable: calendarSyncable,
        contactsSettingsVisible: true,
        contactsGroupVisible: true,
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
  Future<Map<String, String>> pushContacts(List<Map<String, Object?>> contacts) async => const {};
  @override
  Future<List<SystemContactRow>?> pullContacts() async => const [];
  @override
  Future<List<SystemContactRow>> pullOtherContacts() async => const [];
  @override
  Future<Map<String, String>?> createSystemContact(
    Map<String, Object?> contact, {
    String? accountName,
    String? accountType,
  }) async =>
      null;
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
  final db = AppDatabase.instance;
  late Directory tempDir;
  late _SourcesBridge bridge;
  late CacheReconcileService service;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v034_cache_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await db.database;
  });

  setUp(() async {
    await db.clearAllItems();
    await db.clearAllContacts();
    final raw = await db.database;
    await raw.delete('sync_accounts');
    await raw.delete('conflict_reviews');
    await raw.delete('address_books');
    await raw.delete('contact_books');
    bridge = _SourcesBridge();
    service = CacheReconcileService(db: db, bridge: bridge);
  });

  Future<void> seedRemoteAccount(String id) async {
    await db.upsertSyncAccount({
      'id': id,
      'protocol': 'carddav',
      'display_name': id,
      'base_url': 'https://nas.example.com/carddav/u/$id/',
      'username': 'u',
      'secret_ref': 'ref_$id',
      'enabled': 1,
      'allow_self_signed': 1,
    });
  }

  test('系统账号状态：contactsGroupVisible 解析与旧版默认兼容', () {
    final st = SystemAccountStatus.fromMap({
      'supported': true,
      'contactsGroupVisible': false,
    });
    expect(st.contactsGroupVisible, isFalse);
    expect(const SystemAccountStatus().contactsGroupVisible, isTrue);
    expect(SystemAccountStatus.fromMap({'supported': true}).contactsGroupVisible, isTrue);
  });

  test('未授权系统通讯录且无远程账户：缓存快照为空，清理历史脏数据', () async {
    final contact = Contact.create(displayName: '历史脏联系人');
    await db.saveContact(contact);
    await db.addContactToBook(contact.uid, AddressBook.localDefaultId);
    await db.upsertContactSyncState({
      'account_id': 'deleted_account',
      'book_id': 'old_book',
      'contact_uid': contact.uid,
    });
    final item = ScheduleItem.create(
      kind: ItemKind.event,
      title: '历史脏日程',
      calendarId: 'local_work',
      startAt: DateTime.now().toUtc(),
    );
    await db.saveItem(item);
    await db.upsertSyncState({
      'account_id': SystemAccountSyncService.calendarStateAccountId,
      'item_uid': item.uid,
    });
    await db.enqueueConflict(
      uid: contact.uid,
      entity: 'contact',
      accountId: 'deleted_account',
      local: const {},
      remote: const {},
    );

    final before = await service.snapshot();
    expect(before.sources.hasAny, isFalse);
    expect(before.contacts, isEmpty);
    expect(before.items, isEmpty);
    expect(before.orphanContacts, 1);
    expect(before.orphanItems, 1);

    final result = await service.reconcile();
    expect(result.contactsRemoved, 1);
    expect(result.itemsRemoved, 1);
    expect(result.hasChanges, isTrue);
    expect(await db.getContacts(includeDeleted: true), isEmpty);
    expect(await db.getItems(includeDeleted: true), isEmpty);
    expect(await db.getAllContactSyncStates(), isEmpty);
    expect(await db.getAllSyncStates(), isEmpty);
    expect(await db.getPendingConflicts(), isEmpty);
    expect(await (await db.database).query('contact_books'), isEmpty);
  });

  test('有真实来源时仅保留系统/远程缓存，清理无来源条目', () async {
    bridge.contactsPermission = true;
    bridge.accountExists = true;
    bridge.contactsAccountExists = true;
    bridge.calendarSyncable = true;
    await seedRemoteAccount('acc1');

    final sysContact = Contact.create(displayName: '系统镜像联系人');
    await db.saveContact(sysContact);
    await db.updateContactNativeMeta(sysContact.uid,
        nativeId: '1001', nativeSyncHash: 'hash1');

    final remoteContact = Contact.create(displayName: '远程联系人');
    await db.saveContact(remoteContact);
    await db.upsertContactSyncState({
      'account_id': 'acc1',
      'book_id': 'bookA',
      'contact_uid': remoteContact.uid,
      'remote_href': 'https://nas.example.com/carddav/u/acc1/bookA/remote.vcf',
    });

    final dirty = Contact.create(displayName: '无来源脏数据');
    await db.saveContact(dirty);

    final sysItem = ScheduleItem.create(
        kind: ItemKind.event, title: '系统日程', calendarId: 'local_work',
        startAt: DateTime.now().toUtc());
    await db.saveItem(sysItem);
    await db.upsertSyncState({
      'account_id': SystemAccountSyncService.calendarStateAccountId,
      'item_uid': sysItem.uid,
    });
    final dirtyItem = ScheduleItem.create(
        kind: ItemKind.task, title: '无来源任务', calendarId: 'local_work');
    await db.saveItem(dirtyItem);

    final snap = await service.snapshot();
    expect(snap.sources.hasAny, isTrue);
    expect(snap.contacts.map((c) => c.displayName).toSet(),
        {'系统镜像联系人', '远程联系人'});
    expect(snap.items.map((i) => i.title).toSet(), {'系统日程'});
    expect(snap.orphanContacts, 1);
    expect(snap.orphanItems, 1);

    final result = await service.reconcile();
    expect(result.contactsRemoved, 1);
    expect(result.itemsRemoved, 1);
    expect((await db.getContacts()).map((c) => c.displayName).toSet(),
        {'系统镜像联系人', '远程联系人'});
    expect((await db.getItems()).map((i) => i.title).toSet(), {'系统日程'});
  });

  test('权限撤销与远程账户移除后再次对账：缓存清空', () async {
    bridge.contactsPermission = true;
    bridge.accountExists = true;
    bridge.contactsAccountExists = true;
    await seedRemoteAccount('acc1');
    final c = Contact.create(displayName: '远程联系人');
    await db.saveContact(c);
    await db.upsertContactSyncState({
      'account_id': 'acc1',
      'book_id': 'bookA',
      'contact_uid': c.uid,
    });
    expect((await service.snapshot()).contacts.length, 1);

    // 撤销权限并移除远程账户
    bridge.contactsPermission = false;
    bridge.accountExists = false;
    bridge.contactsAccountExists = false;
    await db.deleteSyncAccount('acc1');

    final result = await service.reconcile();
    expect(result.contactsRemoved, 1);
    expect(await db.getContacts(includeDeleted: true), isEmpty);
    expect(await db.getAllContactSyncStates(), isEmpty);
  });

  test('schema v13：新建库不再创建遗留「本地通讯录」「系统通讯录」', () async {
    final books = await db.getAddressBooks();
    expect(books.any((b) => b['id'] == AddressBook.localDefaultId), isFalse);
    expect(books.any((b) => b['id'] == AddressBook.systemDefaultId), isFalse);
  });
}
