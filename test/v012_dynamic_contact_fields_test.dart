import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/sync/dedupe.dart';
import 'package:magic_schedule/core/utils/vcard_codec.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 测试服务器实际 vCard 3.0 样本（含部门、两条结构化地址、两条带标签网址、
/// X-SKYPE、两条 IMPP 社交工具、多条 X-ABDATE 事件）。
const synologyVCard = '''BEGIN:VCARD
VERSION:3.0
REV:20261226T004609Z
FN:张 啊 三
UID:c264d34e-0aba-435b-90ae-8300c1d7a905
N:三;张;啊;;
NICKNAME:啊张三
BDAY:20261224
EMAIL;TYPE=cell:shileiye@qq.com
EMAIL;TYPE=cell:sl@iyun.com
EMAIL;TYPE=home:shileiye@qq.com
TEL;TYPE=cell:15196666712
TEL;TYPE=home:14455556666
ADR;TYPE=home:;住宅2;啊是打算大 中和镇盛世佳苑37栋 成都市 四川省 610000 中国;成都;四川;610000;中国
ADR;TYPE=work:;3楼;中和镇盛世佳苑37栋;成都市;四川省;111111;阿萨德
ORG:三大公司;两大部门
TITLE:一大职位
item1.URL:https\\://www.shileiye.com
item1.X-ABLabel:profile
item2.URL:https\\://shileiye.com
item2.X-ABLabel:blog
item3.X-ABDATE:20261224
item3.X-ABLabel:纪念日
item4.X-ABDATE:20261225
item4.X-ABLabel:重要日期
item5.X-ABDATE:20261225
item5.X-ABLabel:pref
NOTE:备注
X-SKYPE:1000000
IMPP;TYPE=telegram:1111111
IMPP;TYPE=QQ:23213
END:VCARD''';

void main() {
  group('v0.1.2 三方动态联系人字段', () {
    test('CardDAV 实际 vCard 的全部动态字段被解析出来', () {
      final c = VCardCodec.decodeAll(synologyVCard).single;
      expect(c.displayName, '张 啊 三');
      expect(c.givenName, '张');
      expect(c.familyName, '三');
      expect(c.nickname, '啊张三');
      expect(c.company, '三大公司');
      expect(c.department, '两大部门');
      expect(c.title, '一大职位');
      expect(c.phones.length, 2);
      expect(c.emails.length, 3);
      expect(c.events.length, 3);
      expect(c.addresses.length, 2);
      expect(c.addresses[0].type, 'home');
      expect(c.addresses[0].components![4], '四川');
      expect(c.addresses[1].type, 'work');
      expect(c.addresses[1].components![6], '阿萨德');
      expect(c.urls.length, 2);
      expect(c.urls.map((f) => f.label).toList(), ['profile', 'blog']);
      expect(c.urls.map((f) => f.value).toList(),
          ['https://www.shileiye.com', 'https://shileiye.com']);
      expect(c.socials.length, 3);
      expect(c.socials.any((f) => f.key == 'X-SKYPE' && f.value == '1000000'), isTrue);
      expect(c.socials.any((f) => f.key == 'IMPP' && f.type == 'telegram' && f.value == '1111111'), isTrue);
      expect(c.socials.any((f) => f.key == 'IMPP' && f.type == 'qq' && f.value == '23213'), isTrue);
    });

    test('动态字段 vCard 编码/解码往返无损（含未知自定义属性与特殊字符）', () {
      final c = VCardCodec.decodeAll(synologyVCard).single.copyWith(
            extraFields: [
              ...VCardCodec.decodeAll(synologyVCard).single.extraFields,
              const ContactField(key: 'ROLE', value: '技术;负责人'),
              const ContactField(key: 'X-CUSTOM-TAG', value: '含,逗号与;分号', label: '内部'),
            ],
          );
      final encoded = VCardCodec.fold(VCardCodec.encode(c));
      final d = VCardCodec.decodeAll(encoded).single;
      expect(d.company, c.company);
      expect(d.department, c.department);
      expect(d.title, c.title);
      expect(d.nickname, c.nickname);
      expect(d.addresses.length, 2);
      expect(d.addresses[0].components, c.addresses[0].components);
      expect(d.addresses[1].components, c.addresses[1].components);
      expect(d.urls.map((f) => '${f.value}|${f.label}').toList(),
          c.urls.map((f) => '${f.value}|${f.label}').toList());
      expect(d.socials.map((f) => '${f.key}|${f.type}|${f.value}').toList(),
          c.socials.map((f) => '${f.key}|${f.type}|${f.value}').toList());
      expect(d.customFields.any((f) => f.key == 'ROLE' && f.value == '技术;负责人'), isTrue);
      expect(d.customFields.any((f) => f.key == 'X-CUSTOM-TAG' && f.value == '含,逗号与;分号'), isTrue);
      expect(d.events.length, c.events.length);
      // 二次编码稳定，不累积重复字段
      expect(VCardCodec.encode(d).replaceAll('\r\n', '\n'),
          VCardCodec.encode(c).replaceAll('\r\n', '\n'));
    });

    test('部门与动态字段变化会被 sameContactContent 识别', () {
      final base = VCardCodec.decodeAll(synologyVCard).single;
      expect(sameContactContent(base, base.copyWith()), isTrue);
      expect(sameContactContent(base, base.copyWith(department: '另一部门')), isFalse);
      expect(sameContactContent(base, base.copyWith(extraFields: [
            ...base.extraFields,
            const ContactField(key: 'URL', value: 'https://new.example.com'),
          ])), isFalse);
    });

  });

  group('SQLite schema v8 → v9 迁移与动态字段持久化', () {
    late Directory tempDir;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      tempDir = Directory.systemTemp.createTempSync('magic_v012_migration_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => tempDir.path,
      );
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final path = p.join(tempDir.path, 'magic_schedule.db');
      // 构造 schema v8 的真实旧库（含一条联系人）
      final old = await openDatabase(path,
          version: 8,
          onCreate: (db, v) async {
            await db.execute('''
              CREATE TABLE contacts (
                id INTEGER PRIMARY KEY AUTOINCREMENT, uid TEXT NOT NULL UNIQUE,
                display_name TEXT NOT NULL, given_name TEXT DEFAULT '', family_name TEXT DEFAULT '',
                nickname TEXT DEFAULT '', phones TEXT DEFAULT '[]', emails TEXT DEFAULT '[]',
                company TEXT DEFAULT '', title TEXT DEFAULT '', address TEXT DEFAULT '',
                note TEXT DEFAULT '', birthday TEXT, events TEXT DEFAULT '[]',
                sync_birthday INTEGER NOT NULL DEFAULT 1, sync_events INTEGER NOT NULL DEFAULT 1,
                version INTEGER NOT NULL DEFAULT 1, deleted INTEGER NOT NULL DEFAULT 0,
                native_id TEXT, native_sync_hash TEXT,
                created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)
            ''');
            await db.execute('CREATE TABLE contact_books (contact_uid TEXT NOT NULL, book_id TEXT NOT NULL, PRIMARY KEY(contact_uid, book_id))');
            await db.execute('CREATE TABLE contact_sync_state (account_id TEXT NOT NULL, book_id TEXT NOT NULL DEFAULT \'\', contact_uid TEXT NOT NULL, remote_etag TEXT, remote_href TEXT, last_synced_at INTEGER, conflict_payload TEXT, PRIMARY KEY(account_id, book_id, contact_uid))');
            await db.execute('CREATE TABLE address_books (id TEXT PRIMARY KEY, name TEXT NOT NULL, alias TEXT, color_hex TEXT NOT NULL DEFAULT \'#2563EB\', kind TEXT NOT NULL DEFAULT \'local\', account_id TEXT, url TEXT, read_only INTEGER NOT NULL DEFAULT 0, enabled INTEGER NOT NULL DEFAULT 1, last_synced_at INTEGER, created_at INTEGER NOT NULL DEFAULT 0, sort_order INTEGER NOT NULL DEFAULT 0)');
            await db.execute('CREATE TABLE sync_status (key TEXT PRIMARY KEY, revision INTEGER NOT NULL DEFAULT 0, payload TEXT NOT NULL, updated_at INTEGER NOT NULL)');
            await db.execute('CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          });
      await old.insert('contacts', {
        'uid': 'v8_contact',
        'display_name': '旧版联系人',
        'company': '旧公司',
        'created_at': 1,
        'updated_at': 1,
      });
      await old.close();
    });

    tearDownAll(() async {
      await AppDatabase.instance.database.then((db) => db.close());
      tempDir.deleteSync(recursive: true);
    });

    test('旧数据保留且新增 department / extra_fields 列可读写', () async {
      final db = await AppDatabase.instance.database;
      final cols = (await db.rawQuery('PRAGMA table_info(contacts)'))
          .map((r) => r['name'])
          .toList();
      expect(cols, contains('department'));
      expect(cols, contains('extra_fields'));
      final legacy = await AppDatabase.instance.getContactByUid('v8_contact');
      expect(legacy, isNotNull);
      expect(legacy!.department, '');
      expect(legacy.extraFields, isEmpty);

      final updated = legacy.copyWith(
        department: '两大部门',
        extraFields: const [
          ContactField(key: 'ADR', components: ['', '', '科技路', '成都', '四川', '610000', '中国'], type: 'work'),
          ContactField(key: 'URL', value: 'https://example.com', label: 'blog'),
          ContactField(key: 'X-SKYPE', value: '1000000'),
        ],
      );
      await AppDatabase.instance.saveContact(updated, bumpVersion: false);
      final reloaded = await AppDatabase.instance.getContactByUid('v8_contact');
      expect(reloaded!.department, '两大部门');
      expect(reloaded.addresses.length, 1);
      expect(reloaded.urls.single.label, 'blog');
      expect(reloaded.socials.single.value, '1000000');
    });
  });

}
