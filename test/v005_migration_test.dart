import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/address_book.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v0.0.4（schema v4）→ v0.0.5（schema v5）升级迁移验证：
/// 新增 calendars.alias、address_books、contact_books，contact_sync_state 按地址簿拆分。
void main() {
  late Directory tempDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempDir = Directory.systemTemp.createTempSync('magic_v005_migration_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final path = p.join(tempDir.path, 'magic_schedule.db');
    final old = await openDatabase(path,
        version: 4,
        onCreate: (db, v) async {
          await db.execute('''
            CREATE TABLE items (
              id INTEGER PRIMARY KEY AUTOINCREMENT, uid TEXT NOT NULL UNIQUE,
              kind TEXT NOT NULL CHECK(kind IN ('event','task')), title TEXT NOT NULL,
              description TEXT DEFAULT '', location TEXT DEFAULT '', calendar_id TEXT NOT NULL,
              start_at INTEGER, end_at INTEGER, due_at INTEGER, all_day INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL DEFAULT 'todo', priority INTEGER NOT NULL DEFAULT 0,
              rrule TEXT, parent_uid TEXT, sort_order INTEGER NOT NULL DEFAULT 0,
              color_hex TEXT, version INTEGER NOT NULL DEFAULT 1,
              deleted INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)
          ''');
          await db.execute('''
            CREATE TABLE calendars (
              id TEXT PRIMARY KEY, name TEXT NOT NULL, color_hex TEXT NOT NULL, kind TEXT NOT NULL,
              source_type TEXT NOT NULL, source_account TEXT, external_url TEXT,
              visible INTEGER NOT NULL DEFAULT 1, sync_enabled INTEGER NOT NULL DEFAULT 1,
              ctag TEXT, last_synced_at INTEGER)
          ''');
          await db.execute('''
            CREATE TABLE contacts (
              id INTEGER PRIMARY KEY AUTOINCREMENT, uid TEXT NOT NULL UNIQUE, display_name TEXT NOT NULL,
              given_name TEXT DEFAULT '', family_name TEXT DEFAULT '', nickname TEXT DEFAULT '',
              phones TEXT DEFAULT '[]', emails TEXT DEFAULT '[]', company TEXT DEFAULT '',
              title TEXT DEFAULT '', address TEXT DEFAULT '', note TEXT DEFAULT '', birthday TEXT,
              events TEXT DEFAULT '[]', sync_birthday INTEGER NOT NULL DEFAULT 1,
              sync_events INTEGER NOT NULL DEFAULT 1, version INTEGER NOT NULL DEFAULT 1,
              deleted INTEGER NOT NULL DEFAULT 0, native_id TEXT, native_sync_hash TEXT,
              created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)
          ''');
          await db.execute('''
            CREATE TABLE contact_sync_state (
              account_id TEXT NOT NULL, contact_uid TEXT NOT NULL, remote_etag TEXT,
              remote_href TEXT, last_synced_at INTEGER, conflict_payload TEXT,
              PRIMARY KEY(account_id, contact_uid))
          ''');
          await db.execute('''
            CREATE TABLE sync_accounts (
              id TEXT PRIMARY KEY, protocol TEXT NOT NULL, provider TEXT,
              display_name TEXT NOT NULL, base_url TEXT, username TEXT,
              secret_ref TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1,
              allow_self_signed INTEGER NOT NULL DEFAULT 1,
              last_sync_at INTEGER, last_error TEXT)
          ''');
          await db.execute('CREATE TABLE sync_state (account_id TEXT NOT NULL, item_uid TEXT NOT NULL, remote_etag TEXT, remote_href TEXT, local_hash TEXT, last_synced_at INTEGER, conflict_payload TEXT, PRIMARY KEY(account_id, item_uid))');
          await db.execute('CREATE TABLE alarms (id INTEGER PRIMARY KEY AUTOINCREMENT, item_uid TEXT NOT NULL, trigger_minutes INTEGER NOT NULL, action TEXT NOT NULL DEFAULT \'notification\', delivered_at INTEGER)');
          await db.execute('CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
        });
    await old.insert('calendars', {
      'id': 'local_work',
      'name': '工作日程',
      'color_hex': '#2563EB',
      'kind': 'event',
      'source_type': 'local',
      'visible': 1,
      'sync_enabled': 1,
    });
    await old.insert('contacts', {
      'uid': 'local_contact',
      'display_name': '本地联系人',
      'created_at': 1,
      'updated_at': 1,
    });
    await old.insert('contacts', {
      'uid': 'synced_contact',
      'display_name': '已同步联系人',
      'created_at': 1,
      'updated_at': 1,
    });
    await old.insert('sync_accounts', {
      'id': 'acc_card',
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': '群晖 Contacts',
      'base_url': 'https://nas.example.com/carddav/u/addrA/',
      'username': 'u',
      'secret_ref': 'sync_secret_acc_card',
      'enabled': 1,
      'allow_self_signed': 1,
    });
    await old.insert('contact_sync_state', {
      'account_id': 'acc_card',
      'contact_uid': 'synced_contact',
      'remote_etag': '"e1"',
      'remote_href': 'https://nas.example.com/carddav/u/addrA/synced_contact.vcf',
      'last_synced_at': 123456,
    });
    await old.insert('settings', {'key': 'close_to_tray', 'value': '1'});
    await old.close();
  });

  test('v4 数据库升级到 v13：别名列、历史归属与同步状态迁移并移除遗留占位通讯录', () async {
    final db = AppDatabase.instance;
    await db.database; // 触发 onUpgrade(4 -> 13)

    // 1) v0.3.4 移除遗留的「本地通讯录」「系统通讯录」占位项，但联系人正文保留
    final books = await db.getAddressBooks();
    expect(books.any((b) => b['id'] == AddressBook.localDefaultId), isFalse);
    expect(books.any((b) => b['id'] == AddressBook.systemDefaultId), isFalse);
    final local = await db.getContactByUid('local_contact');
    expect(local, isNotNull);
    expect(local!.bookIds.contains(AddressBook.localDefaultId), isFalse);
    final synced = await db.getContactByUid('synced_contact');
    expect(synced, isNotNull);

    // 2) CardDAV 账户历史通讯录与归属、同步状态迁移到 book_id 维度
    final remote = books.firstWhere((b) => b['kind'] == 'carddav');
    final expectedBookId = AddressBook.remoteIdFor(
        'acc_card', 'https://nas.example.com/carddav/u/addrA/');
    expect(remote['id'], expectedBookId);
    expect(remote['url'], 'https://nas.example.com/carddav/u/addrA/');
    expect(synced!.bookIds, contains(expectedBookId));
    final state = await db.getContactSyncState('acc_card', expectedBookId, 'synced_contact');
    expect(state, isNotNull);
    expect(state!['remote_etag'], '"e1"');
    expect(state['remote_href'], contains('synced_contact.vcf'));
    expect(state['last_synced_at'], 123456);

    // 3) 别名列与配置默认值
    await db.updateCalendarFields('local_work', {'alias': '工作'});
    final cal = await db.getCalendar('local_work');
    expect(cal!['alias'], '工作');
    expect(await db.getSetting('auto_sync_enabled', '1'), '1');
  });
}
