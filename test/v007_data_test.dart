import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/address_book.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';

class _FakeEngine extends SyncEngine {
  int calls = 0;
  @override
  Future<SyncResult> syncAccount(Map<String, Object?> account) async {
    calls++;
    return SyncResult(account['display_name'] as String? ?? 'fake', pulled: 0, pushed: 1);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v007_data_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await AppDatabase.instance.database;
  });

  setUp(() async {
    await AppDatabase.instance.clearAllContacts();
    for (final a in await AppDatabase.instance.getSyncAccounts()) {
      await AppDatabase.instance.deleteSyncAccount(a['id'] as String);
    }
  });

  ProviderContainer newContainer() {
    final c = ProviderContainer(overrides: [syncEngineProvider.overrideWithValue(_FakeEngine())]);
    addTearDown(c.dispose);
    return c;
  }

  test('日历清单按 sort_order 持久化重排，新建清单追加到末尾', () async {
    final db = AppDatabase.instance;
    final initial = await db.getCalendars();
    final ids = initial.map((c) => c['id'] as String).toList();
    expect(ids.length, greaterThanOrEqualTo(3));
    final reversed = ids.reversed.toList();
    await db.reorderCalendars(reversed);
    final after = await db.getCalendars();
    expect(after.map((c) => c['id'] as String).toList(), reversed);

    final container = newContainer();
    final newId = await container.read(calendarActionsProvider).create(
          name: '排序新增清单',
          colorHex: '#6D4AC4',
        );
    final afterCreate = await db.getCalendars();
    expect(afterCreate.last['id'], newId);
    expect(afterCreate.last['name'], '排序新增清单');
    await db.deleteCalendar(newId);
    // 恢复到初始顺序，避免影响其它用例
    await db.reorderCalendars(ids);
  });

  test('本地通讯录：新建 / 重命名 / 改色 / 删除，删除仅解除归属并回落本地通讯录', () async {
    final db = AppDatabase.instance;
    final container = newContainer();
    final actions = container.read(addressBookActionsProvider);
    final id = await actions.createLocal(name: '客户', colorHex: '#16806A');
    var books = await db.getAddressBooks();
    expect(books.last['id'], id);
    expect(books.last['kind'], 'local');
    expect(books.last['sort_order'] as int, greaterThan(0));

    await actions.renameLocal(id, '重要客户');
    await actions.recolor(id, '#B45373');
    var book = await db.getAddressBook(id);
    expect(book!['name'], '重要客户');
    expect(book['color_hex'], '#B45373');

    // 联系人仅属于该本地通讯录
    final c = Contact.create(
      displayName: '只属于客户的联系人',
      phones: const [ContactValue('13900001111', type: 'cell')],
    );
    await db.saveContact(c);
    await db.setContactBooks(c.uid, {id});

    // 默认通讯录 / 系统通讯录 / 远程通讯录不可删除
    expect(await db.deleteAddressBook(AddressBook.localDefaultId), isFalse);
    expect(await db.deleteAddressBook(AddressBook.systemDefaultId), isFalse);
    await db.upsertAddressBook({
      'id': 'card_fake_delete',
      'name': '远程通讯录',
      'color_hex': '#7C3AED',
      'kind': 'carddav',
      'account_id': 'acc',
      'url': 'https://nas.example.com/carddav/x/',
      'read_only': 0,
      'enabled': 1,
      'created_at': 1,
      'sort_order': 999,
    });
    expect(await db.deleteAddressBook('card_fake_delete'), isFalse);

    expect(await actions.delete(id), isTrue);
    books = await db.getAddressBooks();
    expect(books.any((b) => b['id'] == id), isFalse);
    // 联系人保留，并自动回落本地通讯录
    final kept = await db.getContactByUid(c.uid);
    expect(kept, isNotNull);
    expect(kept!.bookIds, [AddressBook.localDefaultId]);
    await db.deleteContact(c.uid, hard: true);
    await db.deleteAddressBook('card_fake_delete');
    // 默认通讯录允许重命名
    await actions.renameLocal(AddressBook.localDefaultId, '我的本地通讯录');
    expect((await db.getAddressBook(AddressBook.localDefaultId))!['name'], '我的本地通讯录');
    await actions.renameLocal(AddressBook.localDefaultId, '本地通讯录');
  });

  test('远程通讯录启用/禁用：仅本地标记，禁用后不在启用集合中', () async {
    final db = AppDatabase.instance;
    final container = newContainer();
    final actions = container.read(addressBookActionsProvider);
    final id = await actions.createLocal(name: '待禁用通讯录');
    expect(await db.getEnabledAddressBookIds(), contains(id));
    await actions.setEnabled(id, false);
    expect(await db.getEnabledAddressBookIds(), isNot(contains(id)));
    expect((await db.getAddressBook(id))!['enabled'], 0);
    await actions.setEnabled(id, true);
    expect(await db.getEnabledAddressBookIds(), contains(id));
    await db.deleteAddressBook(id);
  });

  test('同步源重命名：去首尾空格、非空校验、最长 40 字、不改地址与密钥引用', () async {
    final db = AppDatabase.instance;
    final container = newContainer();
    await db.upsertSyncAccount({
      'id': 'acc_rename',
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': '群晖 Contacts',
      'base_url': 'https://nas.example.com/carddav/u/',
      'username': 'u',
      'secret_ref': 'sync_secret_acc_rename',
      'enabled': 1,
      'allow_self_signed': 1,
    });
    final actions = container.read(syncAccountActionsProvider);
    expect(await actions.rename('acc_rename', '   '), isFalse);
    expect(await actions.rename('acc_rename', '  家庭通讯录  '), isTrue);
    var acc = (await db.getSyncAccounts()).firstWhere((a) => a['id'] == 'acc_rename');
    expect(acc['display_name'], '家庭通讯录');
    expect(acc['base_url'], 'https://nas.example.com/carddav/u/');
    expect(acc['secret_ref'], 'sync_secret_acc_rename');
    final longName = '同' * 60;
    expect(await actions.rename('acc_rename', longName), isTrue);
    acc = (await db.getSyncAccounts()).firstWhere((a) => a['id'] == 'acc_rename');
    expect((acc['display_name'] as String).length, 40);
  });

  test('联系人保存时设置所属通讯录：保留只读远程归属，空集合回落本地；批量删除', () async {
    final db = AppDatabase.instance;
    final container = newContainer();
    final actions = container.read(contactActionsProvider);
    final localExtra = await container.read(addressBookActionsProvider).createLocal(name: '我的家人');
    await db.upsertAddressBook({
      'id': 'card_ro_keep',
      'name': 'Team Contacts',
      'color_hex': '#7C3AED',
      'kind': 'carddav',
      'account_id': 'acc_x',
      'url': 'https://nas.example.com/carddav/team/',
      'read_only': 1,
      'enabled': 1,
      'created_at': 1,
      'sort_order': 900,
    });

    // 1) 新建：选择本地默认 + 新建本地通讯录
    final c1 = Contact.create(
      displayName: '保存归属测试',
      phones: const [ContactValue('13800002222', type: 'cell')],
    );
    await actions.save(c1, bookIds: {AddressBook.localDefaultId, localExtra});
    expect((await db.getContactByUid(c1.uid))!.bookIds.toSet(),
        {AddressBook.localDefaultId, localExtra});

    // 2) 编辑：传入的集合不含只读远程通讯录，也不能移除已存在的只读归属
    await db.addContactToBook(c1.uid, 'card_ro_keep');
    await actions.save(c1.copyWith(displayName: '保存归属测试2'), bookIds: {AddressBook.localDefaultId});
    expect((await db.getContactByUid(c1.uid))!.bookIds.toSet(),
        {AddressBook.localDefaultId, 'card_ro_keep'});

    // 3) 编辑：全部取消可写项且无只读归属时回落到本地默认通讯录
    final c2 = Contact.create(displayName: '回落测试');
    await actions.save(c2);
    await actions.save(c2.copyWith(note: '全部取消'), bookIds: <String>{});
    expect((await db.getContactByUid(c2.uid))!.bookIds, [AddressBook.localDefaultId]);

    // 4) 批量删除：软删除并清理生日/事件生成日程
    final removed = await actions.deleteMany([c1, c2]);
    expect(removed, 2);
    expect(await db.getContacts(), isEmpty);
    expect((await db.getContactByUid(c1.uid))!.deleted, isTrue);
    // 硬清理测试数据
    await db.deleteContact(c1.uid, hard: true);
    await db.deleteContact(c2.uid, hard: true);
    await db.deleteAddressBook(localExtra);
    await db.deleteAddressBook('card_ro_keep');
  });

  test('内容 revision 刷新时数据 Provider 保留旧值（不回到骨架屏）', () async {
    final container = newContainer();
    container.listen(dataRefreshBridgeProvider, (_, __) {});
    await container.read(itemsProvider.future);
    final before = container.read(itemsProvider);
    expect(before.hasValue, isTrue);
    container.read(syncRevisionProvider.notifier).state++;
    final during = container.read(itemsProvider);
    expect(during.hasValue, isTrue, reason: 'invalidate 刷新应保留旧值');
    expect(during.value, isNotNull);
    // 等待刷新完成
    await container.read(itemsProvider.future);
    expect(container.read(itemsProvider).isLoading, isFalse);
  });
}
