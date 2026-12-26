import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/platform/native_contacts.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/sync/dedupe.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/core/utils/vcard_codec.dart';
import 'package:magic_schedule/features/contacts/contact_editor.dart';
import 'package:magic_schedule/features/contacts/contacts_view.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _ActionsBox {
  _FakeContactActions? value;
}

class _FakeContactActions extends ContactActions {
  _FakeContactActions(super.ref);
  Contact? savedContact;

  @override
  Future<void> save(Contact c, {Set<String>? bookIds}) async {
    savedContact = c;
  }
}

const _onePixelPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

void main() {
  group('v0.1.3 姓名拆分 / 头像 / 年龄', () {
    test('vCard N 字段解析并写出 姓氏/中间名/名字，头像 base64 往返无损', () {
      const raw = '''BEGIN:VCARD
VERSION:3.0
UID:u-v013
FN:张 啊 三
N:三;张;啊;;
PHOTO;ENCODING=b;TYPE=PNG:$_onePixelPngBase64
END:VCARD''';
      final c = VCardCodec.decodeAll(raw).single;
      expect(c.familyName, '三');
      expect(c.givenName, '张');
      expect(c.middleName, '啊');
      expect(c.avatar, 'data:image/png;base64,$_onePixelPngBase64');
      expect(c.addresses, isEmpty);
      expect(c.extraFields.where((f) => f.key == 'N'), isEmpty);

      final encoded = VCardCodec.encode(c);
      expect(encoded, contains('N:三;张;啊;;'));
      expect(encoded, contains('PHOTO;ENCODING=b;TYPE=PNG:$_onePixelPngBase64'));
      final decoded = VCardCodec.decodeAll(VCardCodec.fold(encoded)).single;
      expect(decoded.familyName, '三');
      expect(decoded.givenName, '张');
      expect(decoded.middleName, '啊');
      expect(decoded.avatar, c.avatar);
    });

    test('头像 URI 形式解析，移除头像后不再写出 PHOTO', () {
      const raw = '''BEGIN:VCARD
VERSION:3.0
UID:u-photo-uri
FN:头像联系人
PHOTO;VALUE=uri:https://example.com/a.jpg
END:VCARD''';
      final c = VCardCodec.decodeAll(raw).single;
      expect(c.avatar, 'https://example.com/a.jpg');
      final encoded = VCardCodec.encode(c);
      expect(encoded, contains('PHOTO;VALUE=uri:https://example.com/a.jpg'));
      final cleared = VCardCodec.encode(c.copyWith(avatar: ''));
      expect(cleared, isNot(contains('PHOTO')));
    });

    test('头像、中间名参与内容比较与原生载荷解析', () {
      final a = Contact.create(
        displayName: '张三',
        middleName: '啊',
        avatar: 'data:image/png;base64,$_onePixelPngBase64',
      );
      final b = a.copyWith(avatar: '');
      expect(sameContactContent(a, b), isFalse);
      final c = a.copyWith(middleName: '阿');
      expect(sameContactContent(a, c), isFalse);

      final payload = NativeContactPayload.fromMap({
        'id': '1',
        'displayName': '张 啊 三',
        'givenName': '张',
        'middleName': '啊',
        'familyName': '三',
        'nickname': '小张',
        'avatar': a.avatar,
        'phones': [
          {'value': '13800138000', 'type': 'custom', 'label': '公司总机'}
        ],
        'emails': [],
        'extraFields': [],
      });
      expect(payload.middleName, '啊');
      expect(payload.avatar, a.avatar);
      expect(payload.phones.single.label, '公司总机');
      expect(payload.toContact().middleName, '啊');
      expect(payload.toContact().avatar, a.avatar);

      final row = SystemContactRow.fromMap({
        'sourceId': 'u',
        'providerId': '2',
        'displayName': '张 啊 三',
        'givenName': '张',
        'middleName': '啊',
        'familyName': '三',
        'avatar': a.avatar,
        'phones': [
          {'value': '13800138000', 'type': 'custom', 'label': '公司总机'}
        ],
        'emails': [],
        'extraFields': [],
      });
      expect(row.middleName, '啊');
      expect(row.avatar, a.avatar);
      expect(row.phones.single.label, '公司总机');
    });

    test('年龄计算：仅合法且有年份的生日显示，未来/非法/无年份返回 null', () {
      final now = DateTime(2026, 12, 26);
      final c1 = Contact.create(
          displayName: '甲', birthday: const ContactDate(year: 2000, month: 12, day: 27));
      expect(c1.ageAt(now), 25);
      expect(c1.ageAt(DateTime(2026, 12, 27)), 26);
      expect(
          Contact.create(displayName: '乙', birthday: const ContactDate(month: 12, day: 26))
              .ageAt(now),
          isNull);
      expect(Contact.create(displayName: '丙').ageAt(now), isNull);
      expect(
          Contact.create(displayName: '丁', birthday: const ContactDate(year: 2030, month: 1, day: 1))
              .ageAt(now),
          isNull);
      expect(
          Contact.create(displayName: '戊', birthday: const ContactDate(year: 2025, month: 2, day: 30))
              .ageAt(now),
          isNull);
    });

    testWidgets('详情姓名后显示年龄小字，生日为空时不显示', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final books = <Map<String, Object?>>[
        {
          'id': 'local_default',
          'name': '本地通讯录',
          'alias': null,
          'color_hex': '#2563EB',
          'kind': 'local',
          'enabled': 1,
          'read_only': 0,
        }
      ];
      final withBirthday = Contact.create(
        displayName: '年龄测试',
        birthday: const ContactDate(year: 2000, month: 1, day: 1),
      );
      final age = withBirthday.ageAt(DateTime.now())!;
      await tester.pumpWidget(ProviderScope(
        overrides: [addressBooksProvider.overrideWith((ref) async => books)],
        child: MaterialApp(
          theme: AppTheme.build('clear_sky', ThemeMode.light),
          home: Scaffold(body: ContactDetailPanel(contact: withBirthday)),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contact-age')), findsOneWidget);
      expect(find.text('$age岁'), findsOneWidget);

      await tester.pumpWidget(ProviderScope(
        overrides: [addressBooksProvider.overrideWith((ref) async => books)],
        child: MaterialApp(
          theme: AppTheme.build('clear_sky', ThemeMode.light),
          home: Scaffold(
              body: ContactDetailPanel(contact: Contact.create(displayName: '无生日'))),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contact-age')), findsNothing);
    });
  });

  group('v0.1.3 编辑弹窗交互', () {
    final books = [
      {
        'id': 'local_default',
        'name': '本地通讯录',
        'alias': null,
        'color_hex': '#2563EB',
        'kind': 'local',
        'enabled': 1,
        'read_only': 0,
      },
    ];

    Future<_ActionsBox> pumpEditor(WidgetTester tester, Contact? contact) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final box = _ActionsBox();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          addressBooksProvider.overrideWith((ref) async => books),
          contactActionsProvider.overrideWith((ref) => box.value = _FakeContactActions(ref)),
        ],
        child: MaterialApp(
          theme: AppTheme.build('clear_sky', ThemeMode.light),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showContactEditorDialog(ctx, contact: contact),
                  child: const Text('打开编辑'),
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('打开编辑'));
      await tester.pumpAndSettle();
      return box;
    }

    testWidgets('填写姓氏/中间名/名字自动拼出全名；只改全名不联动拆分字段；旧单地址入口已移除',
        (tester) async {
      final box = await pumpEditor(tester, null);
      expect(find.textContaining('旧版单地址'), findsNothing);

      await tester.enterText(find.byKey(const Key('contact-family-name-field')), '张');
      await tester.pump();
      await tester.enterText(find.byKey(const Key('contact-middle-name-field')), '啊');
      await tester.pump();
      await tester.enterText(find.byKey(const Key('contact-given-name-field')), '三');
      await tester.pump();
      final nameField = tester.widget<TextField>(find.byKey(const Key('contact-display-name-field')));
      expect(nameField.controller!.text, '张 啊 三');

      await tester.enterText(find.byKey(const Key('contact-display-name-field')), '李四');
      await tester.pump();
      expect(
          tester
              .widget<TextField>(find.byKey(const Key('contact-family-name-field')))
              .controller!
              .text,
          '张');
      expect(
          tester
              .widget<TextField>(find.byKey(const Key('contact-middle-name-field')))
              .controller!
              .text,
          '啊');
      expect(
          tester
              .widget<TextField>(find.byKey(const Key('contact-given-name-field')))
              .controller!
              .text,
          '三');

      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(box.value?.savedContact, isNotNull);
      final saved = box.value!.savedContact!;
      expect(saved.displayName, '李四');
      expect(saved.familyName, '张');
      expect(saved.middleName, '啊');
      expect(saved.givenName, '三');
    });

    testWidgets('电话/邮箱/社交下拉均可选择自定义并输入自定义内容保存', (tester) async {
      final existing = Contact.create(
        displayName: '下拉测试',
        phones: const [ContactValue('13800138000', type: 'cell')],
        emails: const [ContactValue('a@example.com', type: 'home')],
      );
      final box = await pumpEditor(tester, existing);

      // 电话类型选自定义
      await tester.tap(find.byKey(const Key('contact-phone-type-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('contact-phone-custom-0')), '公司总机');

      // 邮箱类型选自定义
      await tester.ensureVisible(find.byKey(const Key('contact-email-type-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('contact-email-type-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('contact-email-custom-0')), '工作邮箱');

      // 添加社交工具并选自定义协议
      await tester.ensureVisible(find.text('添加社交工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加社交工具'));
      await tester.pumpAndSettle();
      final socialIndex = tester
          .widgetList<TextField>(find.byKey(const Key('contact-social-value-0')))
          .isEmpty
          ? 1
          : 0;
      await tester.ensureVisible(find.byKey(Key('contact-social-type-$socialIndex')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('contact-social-type-$socialIndex')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(Key('contact-social-custom-$socialIndex')), 'dingtalk');
      await tester.enterText(
          find.byKey(Key('contact-social-value-$socialIndex')), 'ding_123');

      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(box.value?.savedContact, isNotNull);
      final saved = box.value!.savedContact!;
      expect(saved.phones.single.type, 'custom');
      expect(saved.phones.single.label, '公司总机');
      expect(saved.emails.single.type, 'custom');
      expect(saved.emails.single.label, '工作邮箱');
      expect(saved.socials.single.type, 'dingtalk');
      expect(saved.socials.single.value, 'ding_123');
    });
  });

  group('v0.1.3 数据库迁移 v9 → v10', () {
    late Directory tempDir;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      tempDir = Directory.systemTemp.createTempSync('magic_v013_migration_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => tempDir.path,
      );
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final path = p.join(tempDir.path, 'magic_schedule.db');
      final old = await openDatabase(path, version: 9, onCreate: (db, v) async {
        await db.execute('''
          CREATE TABLE contacts (
            id INTEGER PRIMARY KEY AUTOINCREMENT, uid TEXT NOT NULL UNIQUE,
            display_name TEXT NOT NULL, given_name TEXT DEFAULT '', family_name TEXT DEFAULT '',
            nickname TEXT DEFAULT '', phones TEXT DEFAULT '[]', emails TEXT DEFAULT '[]',
            company TEXT DEFAULT '', department TEXT DEFAULT '', title TEXT DEFAULT '',
            address TEXT DEFAULT '', note TEXT DEFAULT '', birthday TEXT, events TEXT DEFAULT '[]',
            extra_fields TEXT DEFAULT '[]',
            sync_birthday INTEGER NOT NULL DEFAULT 1, sync_events INTEGER NOT NULL DEFAULT 1,
            version INTEGER NOT NULL DEFAULT 1, deleted INTEGER NOT NULL DEFAULT 0,
            native_id TEXT, native_sync_hash TEXT,
            created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)
        ''');
        await db.execute(
            'CREATE TABLE contact_books (contact_uid TEXT NOT NULL, book_id TEXT NOT NULL, PRIMARY KEY(contact_uid, book_id))');
        await db.execute(
            "CREATE TABLE contact_sync_state (account_id TEXT NOT NULL, book_id TEXT NOT NULL DEFAULT '', contact_uid TEXT NOT NULL, remote_etag TEXT, remote_href TEXT, last_synced_at INTEGER, conflict_payload TEXT, PRIMARY KEY(account_id, book_id, contact_uid))");
        await db.execute(
            "CREATE TABLE address_books (id TEXT PRIMARY KEY, name TEXT NOT NULL, alias TEXT, color_hex TEXT NOT NULL DEFAULT '#2563EB', kind TEXT NOT NULL DEFAULT 'local', account_id TEXT, url TEXT, read_only INTEGER NOT NULL DEFAULT 0, enabled INTEGER NOT NULL DEFAULT 1, last_synced_at INTEGER, created_at INTEGER NOT NULL DEFAULT 0, sort_order INTEGER NOT NULL DEFAULT 0)");
        await db.execute(
            'CREATE TABLE sync_status (key TEXT PRIMARY KEY, revision INTEGER NOT NULL DEFAULT 0, payload TEXT NOT NULL, updated_at INTEGER NOT NULL)');
        await db.execute('CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
      });
      await old.insert('contacts', {
        'uid': 'v9_contact',
        'display_name': '旧版单地址用户',
        'address': '成都市高新区天府大道 1 号',
        'extra_fields': jsonEncode([
          {'k': 'URL', 'v': 'https://example.com'}
        ]),
        'created_at': 1,
        'updated_at': 1,
      });
      await old.close();
    });

    tearDownAll(() async {
      await AppDatabase.instance.database.then((db) => db.close());
      tempDir.deleteSync(recursive: true);
    });

    test('新增 middle_name/avatar 列，旧版单地址迁移为结构化 ADR 动态字段', () async {
      final db = await AppDatabase.instance.database;
      expect((await db.rawQuery('PRAGMA user_version')).first.values.first, 10);
      final cols =
          (await db.rawQuery('PRAGMA table_info(contacts)')).map((r) => r['name']).toList();
      expect(cols, contains('middle_name'));
      expect(cols, contains('avatar'));

      final legacy = await AppDatabase.instance.getContactByUid('v9_contact');
      expect(legacy, isNotNull);
      expect(legacy!.middleName, '');
      expect(legacy.avatar, '');
      expect(legacy.addresses.single.components![2], '成都市高新区天府大道 1 号');
      expect(legacy.urls.single.value, 'https://example.com');
    });
  });
}
