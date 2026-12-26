import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/contact_type_mapping.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';
import 'package:magic_schedule/core/sync/sync_source_share.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/core/utils/qr_utils.dart';
import 'package:magic_schedule/features/contacts/contact_editor.dart';
import 'package:magic_schedule/features/contacts/contact_type_mapping_dialog.dart';
import 'package:magic_schedule/features/contacts/contacts_view.dart';
import 'package:magic_schedule/features/sync_center/sync_center.dart';
import 'package:magic_schedule/features/sync_center/sync_source_qr.dart';
import 'package:material_ui/material_ui.dart';

class _FakeSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => const {
        'theme_id': 'clear_sky',
        'brightness': 'light',
        'week_start': '1',
      };
}

class _ActionBox {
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

const _books = <Map<String, Object?>>[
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

void main() {
  group('v0.1.4 姓名中文无空格与字段映射', () {
    test('中文姓名不加空格，英文/混合姓名保留空格', () {
      expect(composeContactFullName('张', '啊', '三'), '张啊三');
      expect(composeContactFullName('张', '', '三'), '张三');
      expect(composeContactFullName('John', 'Middle', 'Doe'), 'John Middle Doe');
      expect(composeContactFullName('张', 'A', '三'), '张 A 三');
      expect(composeContactFullName('', '', '李四'), '李四');
      expect(composeContactFullName('', '', ''), '');
    });

    test('既有中文全名显示归一化仅去中文空格，英文/混合保留空格', () {
      expect(displayContactName('李 全 蛋'), '李全蛋');
      expect(displayContactName(' 张　啊  三 '), '张啊三');
      expect(displayContactName('John Middle Doe'), 'John Middle Doe');
      expect(displayContactName('张 A 三'), '张 A 三');
      expect(displayContactName('李四'), '李四');
    });

    test('类型映射默认值、自定义原始=显示、增删与编解码', () {
      final m = ContactTypeMappings.defaults;
      expect(m.label('home'), '住宅');
      expect(m.label('work'), '工作');
      expect(m.label('blog'), '博客');
      expect(m.label('profile'), '个人主页');
      expect(m.label('unknown'), 'unknown');
      expect(m.label(null), '');

      final updated = m.upsert('office', '');
      expect(updated.label('office'), 'office');
      final updated2 = updated.upsert('home', '家');
      expect(updated2.label('home'), '家');
      final decoded = ContactTypeMappings.decode(updated2.encode());
      expect(decoded.label('home'), '家');
      expect(decoded.label('office'), 'office');
      expect(decoded.removeRaw('home').label('home'), 'home');
      expect(ContactTypeMappings.decode('').label('home'), '住宅');
    });

    test('电话自定义标签原始=显示，地址按类型：国家 省份 城市 地址 地址2（邮编）拼接', () {
      final m = ContactTypeMappings.defaults;
      expect(m.valueLabel(const ContactValue('138', type: 'custom', label: '公司总机')), '公司总机');
      expect(m.valueLabel(const ContactValue('138', type: 'cell')), '手机');
      expect(m.valueLabel(const ContactValue('a@b.c', type: 'work')), '工作');

      const adr = ContactField(
        key: 'ADR',
        type: 'home',
        components: ['', '2单元', '测试街道', '成都', '四川', '610000', '中国'],
      );
      expect(adr.displayValue, '中国 四川 成都 测试街道 2单元（610000）');
      expect(m.addressLine(adr), '住宅：中国 四川 成都 测试街道 2单元（610000）');

      const adr2 = ContactField(
        key: 'ADR',
        type: 'work',
        components: ['', '', '科技路1号', '成都', '四川', '', '中国'],
      );
      expect(m.addressLine(adr2), '工作：中国 四川 成都 科技路1号');
    });

    testWidgets('映射管理弹窗可添加自定义映射并保存', (tester) async {
      ContactTypeMappings? result;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  result = await showContactTypeMappingDialog(ctx,
                      initial: ContactTypeMappings.defaults);
                },
                child: const Text('打开映射'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('打开映射'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contact-mapping-dialog')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('contact-mapping-new-raw')), 'office');
      await tester.enterText(find.byKey(const Key('contact-mapping-new-display')), '办公室');
      await tester.tap(find.byKey(const Key('contact-mapping-add')));
      await tester.pump();
      expect(find.text('办公室'), findsWidgets);
      await tester.tap(find.byKey(const Key('contact-mapping-save')));
      await tester.pumpAndSettle();
      expect(result, isNotNull);
      expect(result!.label('office'), '办公室');
      expect(result!.label('home'), '住宅');
    });
  });

  group('v0.1.4 编辑弹窗与地址编辑', () {
    Future<_ActionBox> pumpEditor(WidgetTester tester, Contact? contact,
        {ContactTypeMappings? mappings}) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final box = _ActionBox();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          addressBooksProvider.overrideWith((ref) async => _books),
          contactTypeMappingsProvider.overrideWith((ref) async => mappings ?? ContactTypeMappings.defaults),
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

    testWidgets('中文姓名自动拼全名无空格，编辑弹窗下拉使用映射显示文字', (tester) async {
      final existing = Contact.create(
        displayName: '张三',
        phones: const [ContactValue('13800138000', type: 'home')],
        emails: const [ContactValue('a@example.com', type: 'custom', label: '公司邮箱')],
      );
      await pumpEditor(tester, existing, mappings: ContactTypeMappings.defaults.upsert('home', '家'));
      // 电话类型映射 home → 家，自定义邮箱标签保持原文
      expect(find.text('家'), findsWidgets);
      expect(find.text('公司邮箱'), findsWidgets);

      await tester.enterText(find.byKey(const Key('contact-family-name-field')), '张');
      await tester.pump();
      await tester.enterText(find.byKey(const Key('contact-middle-name-field')), '啊');
      await tester.pump();
      await tester.enterText(find.byKey(const Key('contact-given-name-field')), '三');
      await tester.pump();
      final nameField =
          tester.widget<TextField>(find.byKey(const Key('contact-display-name-field')));
      expect(nameField.controller!.text, '张啊三');
    });

    testWidgets('编辑地址字段顺序与保存组件（国家/省份/城市/地址/地址2/邮编）', (tester) async {
      final existing = Contact.create(
        displayName: '地址用户',
        extraFields: const [
          ContactField(
            key: 'ADR',
            type: 'home',
            components: ['', '2单元', '测试路', '成都', '四川', '610000', '中国'],
          ),
        ],
      );
      final box = await pumpEditor(tester, existing);
      expect(find.textContaining('门牌/扩展'), findsNothing);
      expect(find.textContaining('街道'), findsNothing);
      final country = find.byKey(const Key('contact-adr-6-0'));
      final province = find.byKey(const Key('contact-adr-4-0'));
      final city = find.byKey(const Key('contact-adr-3-0'));
      final addr = find.byKey(const Key('contact-adr-2-0'));
      final addr2 = find.byKey(const Key('contact-adr-1-0'));
      final postal = find.byKey(const Key('contact-adr-5-0'));
      expect(tester.widget<TextField>(country).controller!.text, '中国');
      expect(tester.widget<TextField>(province).controller!.text, '四川');
      expect(tester.widget<TextField>(city).controller!.text, '成都');
      expect(tester.widget<TextField>(addr).controller!.text, '测试路');
      expect(tester.widget<TextField>(addr2).controller!.text, '2单元');
      expect(tester.widget<TextField>(postal).controller!.text, '610000');

      await tester.enterText(country, '中国');
      await tester.enterText(province, '新省');
      await tester.enterText(city, '新城');
      await tester.enterText(addr, '新路1号');
      await tester.enterText(addr2, '3栋');
      await tester.enterText(postal, '620000');
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final saved = box.value!.savedContact!;
      expect(saved.addresses.single.components,
          ['', '3栋', '新路1号', '新城', '新省', '620000', '中国']);
      expect(saved.addresses.single.displayValue, '中国 新省 新城 新路1号 3栋（620000）');
    });
  });

  group('v0.1.4 详情展示与点击操作', () {
    testWidgets('详情分类无前缀、地址按新顺序拼接、点击拨号/邮件/浏览器/复制', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String? copied;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      final launched = <String>[];
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (call) async {
          if (call.method == 'launch') {
            launched.add((call.arguments as Map)['url'] as String);
            return true;
          }
          return true;
        },
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), null);
      });

      final contact = Contact.create(
        displayName: '详情用户',
        phones: const [ContactValue('13800138000', type: 'cell')],
        emails: const [ContactValue('user@example.com', type: 'work')],
        extraFields: const [
          ContactField(
            key: 'ADR',
            type: 'home',
            components: ['', '2单元', '测试街道', '成都', '四川', '610000', '中国'],
          ),
          ContactField(key: 'URL', value: 'example.com/blog', label: 'blog'),
          ContactField(key: 'X-SKYPE', value: 'skype_user'),
          ContactField(key: 'ROLE', value: '架构师'),
        ],
        note: '备注内容',
      );

      await tester.pumpWidget(ProviderScope(
        overrides: [
          addressBooksProvider.overrideWith((ref) async => _books),
          contactTypeMappingsProvider.overrideWith((ref) async => ContactTypeMappings.defaults),
        ],
        child: MaterialApp(
          theme: AppTheme.build('clear_sky', ThemeMode.light),
          home: Scaffold(body: ContactDetailPanel(contact: contact)),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.textContaining('地址·'), findsNothing);
      expect(find.textContaining('网址·'), findsNothing);
      expect(find.textContaining('社交·'), findsNothing);
      expect(find.text('手机'), findsOneWidget);
      expect(find.text('工作'), findsOneWidget);
      expect(find.textContaining('住宅：中国 四川 成都 测试街道 2单元（610000）'), findsOneWidget);
      expect(find.text('博客'), findsOneWidget);
      expect(find.text('Skype'), findsOneWidget);
      expect(find.text('角色'), findsOneWidget);

      // 点击拨号、邮箱、网址
      await tester.tap(find.text('13800138000'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('user@example.com'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('example.com/blog'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(launched, ['tel:13800138000', 'mailto:user@example.com', 'https://example.com/blog']);

      // 地址 / 社交 / 其他字段点击复制
      await tester.tap(find.textContaining('住宅：中国 四川 成都'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(copied, '住宅：中国 四川 成都 测试街道 2单元（610000）');
      await tester.tap(find.text('skype_user'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(copied, 'skype_user');
      await tester.tap(find.text('架构师'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(copied, '架构师');
      await tester.tap(find.text('备注内容'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(copied, '备注内容');
    });
  });

  group('v0.1.4 同步源加密字符串与二维码', () {
    const share = SyncSourceShare(
      protocol: 'carddav',
      provider: 'synology',
      displayName: '群晖 Contacts',
      baseUrl: 'https://nas.example.com:5001/carddav/t1/abc/',
      username: 't1',
      password: 'secret-pass',
      allowSelfSigned: false,
    );

    test('加密字符串往返、不泄露明文、篡改与非法输入报错', () async {
      final token = await SyncSourceShareCodec.encode(share);
      expect(token, startsWith(SyncSourceShareCodec.prefix));
      expect(token.contains('secret-pass'), isFalse);
      expect(token.contains('nas.example.com'), isFalse);
      final decoded = await SyncSourceShareCodec.decode(token);
      expect(decoded.protocol, 'carddav');
      expect(decoded.provider, 'synology');
      expect(decoded.displayName, '群晖 Contacts');
      expect(decoded.baseUrl, share.baseUrl);
      expect(decoded.username, 't1');
      expect(decoded.password, 'secret-pass');
      expect(decoded.allowSelfSigned, isFalse);

      final tampered = token.substring(0, token.length - 1) + (token.endsWith('A') ? 'B' : 'A');
      await expectLater(SyncSourceShareCodec.decode(tampered), throwsA(isA<FormatException>()));
      await expectLater(SyncSourceShareCodec.decode('abc'), throwsA(isA<FormatException>()));
    });

    test('二维码 PNG 生成并可识别回原加密字符串', () async {
      final token = await SyncSourceShareCodec.encode(share);
      final png = renderQrPng(token, moduleSize: 6, quietModules: 4);
      expect(png.length, greaterThan(500));
      expect(decodeQrImageBytes(png), token);
    });

    testWidgets('远程同步源二维码弹窗可复制加密字符串', (tester) async {
      String? copied;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final account = <String, Object?>{
        'id': 'acc_qr',
        'protocol': 'carddav',
        'provider': 'synology',
        'display_name': '群晖 Contacts',
        'base_url': 'https://nas.example.com:5001/carddav/t1/abc/',
        'username': 't1',
        'allow_self_signed': 0,
      };
      await tester.pumpWidget(ProviderScope(
        overrides: [
          settingsProvider.overrideWith(_FakeSettings.new),
          addressBooksProvider.overrideWith((ref) async => const []),
          syncEngineProvider.overrideWithValue(
              SyncEngine(secretReader: (id) async => 'secret-pass')),
        ],
        child: MaterialApp(
          theme: AppTheme.build('clear_sky', ThemeMode.light),
          home: Consumer(
            builder: (ctx, ref, _) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showSyncSourceQrDialog(ctx, ref, account),
                  child: const Text('打开同步源二维码'),
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('打开同步源二维码'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sync-source-qr-dialog')), findsOneWidget);
      expect(find.byKey(const Key('sync-source-qr')), findsOneWidget);
      expect(find.textContaining('群晖 Contacts · CardDAV'), findsOneWidget);
      await tester.tap(find.byKey(const Key('sync-source-qr-copy')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(copied, isNotNull);
      expect(copied, startsWith(SyncSourceShareCodec.prefix));
      final decoded = await SyncSourceShareCodec.decode(copied!);
      expect(decoded.password, 'secret-pass');
      expect(decoded.username, 't1');
    });

    testWidgets('添加远程同步源支持导入字符串并回填，且远程卡片有二维码入口', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final token = await SyncSourceShareCodec.encode(const SyncSourceShare(
        protocol: 'caldav',
        provider: 'synology',
        displayName: '导入的 CalDAV',
        baseUrl: 'https://nas.example.com:5001/caldav/u1/',
        username: 'u1',
        password: 'p1',
      ));
      await tester.pumpWidget(ProviderScope(
        overrides: [
          settingsProvider.overrideWith(_FakeSettings.new),
          syncAccountsProvider.overrideWith((ref) async => [
                {
                  'id': 'acc_remote',
                  'protocol': 'carddav',
                  'provider': 'synology',
                  'display_name': '远程群晖',
                  'base_url': 'https://nas.example.com:5001/carddav/t1/abc/',
                  'enabled': 1,
                  'last_sync_at': null,
                }
              ]),
          addressBooksProvider.overrideWith((ref) async => const []),
          syncEngineProvider.overrideWithValue(
              SyncEngine(secretReader: (id) async => 'secret-pass')),
        ],
        child: MaterialApp(
          theme: AppTheme.build('clear_sky', ThemeMode.light),
          home: const Scaffold(body: SyncCenterView()),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // 远程卡片有二维码按钮
      await tester.scrollUntilVisible(
        find.byKey(const Key('account-qr-acc_remote')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('account-qr-acc_remote')), findsOneWidget);

      // 打开添加同步源弹窗并导入字符串
      await tester.scrollUntilVisible(
        find.text('添加群晖 CardDAV（通讯录）'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('添加群晖 CardDAV（通讯录）'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const Key('sync-import-string')), findsOneWidget);
      expect(find.byKey(const Key('sync-import-scan')), findsOneWidget);
      expect(find.byKey(const Key('sync-import-upload')), findsOneWidget);

      await tester.tap(find.byKey(const Key('sync-import-string')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.enterText(find.byKey(const Key('sync-token-input')), token);
      await tester.tap(find.byKey(const Key('sync-token-import')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(tester.widget<TextField>(find.byKey(const Key('sync-add-name'))).controller!.text,
          '导入的 CalDAV');
      expect(tester.widget<TextField>(find.byKey(const Key('sync-add-host'))).controller!.text,
          'https://nas.example.com:5001/caldav/u1/');
      expect(tester.widget<TextField>(find.byKey(const Key('sync-add-user'))).controller!.text, 'u1');
      expect(tester.widget<TextField>(find.byKey(const Key('sync-add-pass'))).controller!.text, 'p1');
      expect(find.textContaining('已导入：CalDAV · 导入的 CalDAV'), findsOneWidget);
    });
  });
}
