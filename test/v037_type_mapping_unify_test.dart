import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/contact_type_mapping.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/update_controller.dart';
import 'package:magic_schedule/core/utils/vcard_codec.dart';
import 'package:magic_schedule/features/settings/settings_view.dart';
import 'package:material_ui/material_ui.dart';

class _StaticSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => const {
        'auto_update_check': '0',
        'background_service_enabled': '1',
        'auto_sync_enabled': '1',
      };
}

class _NoopUpdateController extends UpdateController {
  @override
  void scheduleAutoCheck({Duration delay = const Duration(milliseconds: 1500)}) {}
}

class _Bridge implements SystemAccountBridge {
  @override
  Future<Set<String>> pullDeletedEventUids() async => const <String>{};

  List<SystemContactRow> systemContacts = [];
  List<Map<String, Object?>> pushedContacts = [];

  @override
  bool get isSupported => true;
  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}
  @override
  Future<SystemAccountStatus> status() async => const SystemAccountStatus(
        supported: true,
        accountExists: true,
        contactsAccountExists: true,
        contactsPermission: true,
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
    systemContacts = [
      for (final c in contacts)
        SystemContactRow(
          sourceId: c['uid'].toString(),
          providerId: 'p${c['uid']}',
          displayName: c['displayName']?.toString() ?? '',
        ),
    ];
    return {for (final c in contacts) c['uid'].toString(): 'p${c['uid']}'};
  }

  @override
  Future<List<SystemContactRow>?> pullContacts() async => systemContacts;
  @override
  Future<List<SystemContactRow>> pullOtherContacts() async => const [];
  @override
  Future<Set<String>> pullDeletedContactSourceIds() async => const {};
  @override
  Future<Map<String, String>?> createSystemContact(
          Map<String, Object?> contact, {String? accountName, String? accountType}) async =>
      null;
  @override
  Future<bool> updateSystemContact(String rawContactId, Map<String, Object?> contact) async =>
      false;
  @override
  Future<bool> deleteSystemContact(String rawContactId) async => false;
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
    tempDir = Directory.systemTemp.createTempSync('magic_v037_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await db.database;
  });

  setUp(() async {
    await db.clearAllContacts();
    await db.setSetting('contact_type_mappings', '');
  });

  test('v0.3.7：字段类型映射默认包含社交协议，别名归一且显示文字可配置', () {
    final m = ContactTypeMappings.defaults;
    expect(m.label('qq'), 'QQ');
    expect(m.label('skype'), 'Skype');
    expect(m.label('wechat'), '微信');
    expect(m.label('gtalk'), 'Google Talk');
    expect(ContactTypeMappings.canonicalProtocol('QQ'), 'qq');
    expect(ContactTypeMappings.canonicalProtocol('X-WECHAT'), 'wechat');
    expect(ContactTypeMappings.canonicalProtocol('weixin'), 'wechat');
    expect(ContactTypeMappings.canonicalProtocol('google_talk'), 'gtalk');
    expect(ContactTypeMappings.canonicalProtocol('Windows Live'), 'msn');
    expect(ContactTypeMappings.isPresetSocial('QQ'), isTrue);
    expect(ContactTypeMappings.isPresetSocial('custom'), isFalse);

    // 详情/编辑展示统一走映射显示文字：QQ 不再显示为 Skype
    expect(m.fieldCategory(const ContactField(key: 'IMPP', value: '1', type: 'QQ')), 'QQ');
    expect(m.fieldCategory(const ContactField(key: 'X-SKYPE', value: '1')), 'Skype');
    expect(m.fieldCategory(const ContactField(key: 'IMPP', value: '1', type: 'custom', label: '钉钉')), '钉钉');

    final custom = m.upsert('qq', '腾讯QQ');
    expect(custom.fieldCategory(const ContactField(key: 'IMPP', value: '1', type: 'qq')), '腾讯QQ');
  });

  test('v0.3.7：vCard IMPP 协议名统一小写归一，QQ 往返保持 qq', () {
    const vcard = 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:im-1\r\nFN:IM用户\r\n'
        'IMPP;X-SERVICE-TYPE=QQ:qq:123456\r\n'
        'IMPP;TYPE=Google_Talk:gtalk:user\r\n'
        'X-SKYPE:live:skype_user\r\n'
        'END:VCARD\r\n';
    final c = VCardCodec.decodeAll(vcard).single;
    expect(c.socials.length, 3);
    expect(c.socials[0].type, 'qq');
    expect(c.socials[0].value, 'qq:123456');
    expect(c.socials[1].type, 'gtalk');
    expect(c.socials[2].key, 'X-SKYPE');
    final encoded = VCardCodec.fold(VCardCodec.encode(c));
    expect(encoded, contains('IMPP;TYPE=qq;X-SERVICE-TYPE=qq:qq:123456'));
    expect(encoded, contains('IMPP;TYPE=gtalk:gtalk:user'));
    final round = VCardCodec.decodeAll(encoded).single;
    expect(round.socials[0].type, 'qq');
    expect(round.socials[1].type, 'gtalk');
  });

  test('v0.3.7：系统通讯录读回 IMPP/qq 与本地 X-QQ 等表示归一，不误判系统修改', () async {
    final bridge = _Bridge();
    final service = SystemAccountSyncService(bridge: bridge, db: db);
    final c = Contact.create(
      displayName: 'QQ用户',
      extraFields: const [
        ContactField(key: 'IMPP', type: 'qq', value: '123456'),
        ContactField(key: 'X-SKYPE', value: 'live:skype_user'),
      ],
    );
    await db.saveContact(c);
    await service.sync(contacts: true, calendar: false, importOther: false);
    expect(bridge.pushedContacts.single['uid'], c.uid);

    // 模拟修复后的 Android 读回：IMPP 协议 qq / skype，handle 去掉 URI 前缀
    bridge.systemContacts = [
      SystemContactRow(
        sourceId: c.uid,
        providerId: 'p${c.uid}',
        displayName: 'QQ用户',
        extraFields: const [
          ContactField(key: 'IMPP', type: 'qq', value: '123456'),
          ContactField(key: 'IMPP', type: 'skype', value: 'skype_user'),
        ],
      ),
    ];
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.contactsUpdated, 0, reason: '同一社交字段的 X-QQ/IMPP 与协议大小写不应触发系统侧修改');
    final after = await db.getContactByUid(c.uid);
    expect(after!.socials.any((f) => f.key == 'X-SKYPE'), isTrue);
    expect(after.socials.any((f) => f.type == 'skype' && f.value == 'qq:123456'), isFalse);
  });

  test('v0.3.7：原生 IM/地址/组织列映射已修正（源码约束防回归）', () {
    final fields = File(
            'android/app/src/main/kotlin/com/magicschedule/magic_schedule/ContactFields.kt')
        .readAsStringSync();
    // IM 协议必须读 DATA5(PROTOCOL)/DATA6(CUSTOM_PROTOCOL)，不能再用 DATA2(TYPE)
    expect(fields, contains('imProtocolName(data5.toIntOrNull(), data6)'));
    expect(fields, isNot(contains('imProtocolName(data2.toIntOrNull(), data3)')));
    expect(fields, contains('Im.PROTOCOL_QQ -> "qq"'));
    expect(fields, contains('canonicalProtocol(custom)'));
    // ADR 七段按 Android 列别名还原，包含 COUNTRY=DATA10
    expect(fields, contains('listOf(data5, data6, data4, data7, data8, data9, data10)'));
    expect(fields, contains('ContactsContract.Data.DATA10'));
    // Organization.DEPARTMENT = DATA5
    expect(fields, contains('if (data5.isNotBlank()) department = data5'));
    final bridge = File(
            'android/app/src/main/kotlin/com/magicschedule/magic_schedule/SystemAccountBridge.kt')
        .readAsStringSync();
    // Organization.TITLE = DATA4（两处读取函数均已修正）
    expect(RegExp(r'if \(data4\.isNotEmpty\(\)\) title = data4').allMatches(bridge).length, 2);
  });

  testWidgets('v0.3.7：设置页提供联系人字段类型映射入口并可保存', (tester) async {
    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    addTearDown(() => tester.view.resetDevicePixelRatio());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_StaticSettings.new),
        contactTypeMappingsProvider.overrideWith((ref) async => ContactTypeMappings.defaults),
        updateControllerProvider.overrideWith(_NoopUpdateController.new),
        appInfoProvider.overrideWith((ref) async => const AppInfo(
              version: '0.3.7',
              buildNumber: '1',
              platform: UpdatePlatform.android,
            )),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const Scaffold(body: SettingsPage()),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    // v0.4.0：设置页按分组展示，先切到「字段映射」分组
    final groupTab = find.text('字段映射').first;
    await tester.tap(groupTab);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final entry = find.byKey(const Key('open-contact-type-mapping'));
    expect(entry, findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.pump();
    await tester.tap(entry);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('contact-mapping-dialog')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('contact-mapping-new-raw')), 'office');
    await tester.enterText(find.byKey(const Key('contact-mapping-new-display')), '办公室');
    await tester.tap(find.byKey(const Key('contact-mapping-add')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('contact-mapping-save')));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
    await tester.pump();
    final saved = await tester.runAsync(() => db.getSetting('contact_type_mappings', ''));
    expect(saved, contains('office'));
    expect(saved, contains('办公室'));
  });
}
