import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';
import 'package:magic_schedule/core/sync/sync_hub.dart';
import 'package:magic_schedule/core/sync/sync_targets.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';

class _FakeClient extends http.BaseClient {
  final http.Response Function(http.BaseRequest) responder;
  _FakeClient(this.responder);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = responder(request);
    final headers = Map<String, String>.from(r.headers);
    headers.putIfAbsent('content-type', () => 'application/xml; charset=utf-8');
    return http.StreamedResponse(
        Stream.value(r.bodyBytes), r.statusCode, headers: headers);
  }
}

String _vcard(String uid, String name, String tel) =>
    'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:$uid\r\nFN:$name\r\nTEL;TYPE=cell:$tel\r\n'
    'REV:20261220T000000Z\r\nEND:VCARD\r\n';

/// v0.3.6：可编辑/可删除的假系统账号桥。
/// - 支持系统侧新建无 SOURCE_ID 的 raw contact 并按 providerId 认领；
/// - 支持 deletedSourceIds 模拟 DELETED=1 标记。
class _EditableBridge implements SystemAccountBridge {
  @override
  Future<Set<String>> pullDeletedEventUids() async => const <String>{};

  bool supported = true;
  bool contactsPermission = true;
  List<SystemContactRow> systemContacts = [];
  Set<String> deletedSourceIds = <String>{};
  List<Map<String, Object?>> pushedContacts = [];
  int _nextPid = 8000;

  @override
  bool get isSupported => supported;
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
    final nextRows = <SystemContactRow>[];
    final idMap = <String, String>{};
    for (final c in contacts) {
      final uid = c['uid']?.toString() ?? '';
      if (uid.isEmpty) continue;
      final hint = c['providerId']?.toString() ?? '';
      final existing = systemContacts.where((r) => r.sourceId == uid).firstOrNull;
      final orphan = systemContacts
          .where((r) => r.sourceId.isEmpty && r.providerId == hint)
          .firstOrNull;
      final pid = existing?.providerId ??
          orphan?.providerId ??
          (hint.isNotEmpty ? hint : '${_nextPid++}');
      idMap[uid] = pid;
      List<ContactValue> values(Object? v) => [
            if (v is List)
              for (final e in v.whereType<Map>())
                ContactValue(e['value'].toString(), type: e['type'].toString()),
          ];
      nextRows.add(SystemContactRow(
        sourceId: uid,
        providerId: pid,
        displayName: c['displayName'] as String? ?? '',
        givenName: c['givenName'] as String? ?? '',
        familyName: c['familyName'] as String? ?? '',
        phones: values(c['phones']),
        emails: values(c['emails']),
        company: c['company'] as String? ?? '',
        title: c['title'] as String? ?? '',
        note: c['note'] as String? ?? '',
        birthday: ContactDate.parseVCard(c['birthday'] as String?),
      ));
    }
    systemContacts = nextRows;
    deletedSourceIds = <String>{};
    return idMap;
  }

  @override
  Future<List<SystemContactRow>?> pullContacts() async => systemContacts;
  @override
  Future<List<SystemContactRow>> pullOtherContacts() async => const [];
  @override
  Future<Set<String>> pullDeletedContactSourceIds() async => deletedSourceIds;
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

/// 模拟单地址簿 CardDAV：支持发现、REPORT、PUT、DELETE。
class _FakeCardDav {
  final Map<String, String> resources = {};
  final Map<String, String> _etags = {};
  int _seq = 0;
  final List<String> puts = [];

  String _etag(String href) => _etags.putIfAbsent(href, () => '"e${++_seq}"');

  http.Response _xml(String body) => http.Response.bytes(
      utf8.encode(body), 207, headers: {'content-type': 'application/xml; charset=utf-8'});

  http.Response handle(http.BaseRequest req) {
    final path = req.url.path;
    if (req.method == 'PROPFIND') {
      if (path == '/carddav/u/') {
        return _xml(
            '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:carddav">'
            '<D:response><D:href>/carddav/u/</D:href><D:propstat><D:prop>'
            '<C:addressbook-home-set><D:href>/carddav/u/</D:href></C:addressbook-home-set>'
            '</D:prop></D:propstat></D:response></D:multistatus>');
      }
      if (path == '/carddav/u/addrA/') {
        return _xml(
            '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:carddav">'
            '<D:response><D:href>/carddav/u/addrA/</D:href><D:propstat><D:prop>'
            '<D:resourcetype><C:addressbook/><D:collection/></D:resourcetype>'
            '<D:displayname>Book A</D:displayname>'
            '<D:current-user-privilege-set><D:privilege><D:write/></D:privilege>'
            '<D:privilege><D:read/></D:privilege></D:current-user-privilege-set>'
            '</D:prop></D:propstat></D:response></D:multistatus>');
      }
      if (path == '/carddav/u/' || path == '/carddav/u') {
        return _xml(
            '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:carddav">'
            '<D:response><D:href>/carddav/u/</D:href><D:propstat><D:prop>'
            '<D:resourcetype><D:collection/></D:resourcetype>'
            '<C:addressbook-home-set><D:href>/carddav/u/</D:href></C:addressbook-home-set>'
            '</D:prop></D:propstat></D:response></D:multistatus>');
      }
      return http.Response('', 404);
    }
    if (req.method == 'REPORT') {
      final bookPath = path.endsWith('/') ? path : '$path/';
      final buf = StringBuffer(
          '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:carddav">');
      resources.forEach((href, vcf) {
        if (!href.startsWith(bookPath)) return;
        buf.write('<D:response><D:href>$href</D:href><D:propstat><D:prop>'
            '<D:getetag>${_etag(href)}</D:getetag>'
            '<C:address-data><![CDATA[$vcf]]></C:address-data>'
            '</D:prop></D:propstat></D:response>');
      });
      buf.write('</D:multistatus>');
      return _xml(buf.toString());
    }
    if (req.method == 'PUT') {
      final body = (req as http.Request).body;
      resources[req.url.path] = body;
      _etags.remove(req.url.path);
      puts.add(body);
      return http.Response('', 201, headers: {'etag': _etag(req.url.path)});
    }
    if (req.method == 'DELETE') {
      resources.remove(req.url.path);
      _etags.remove(req.url.path);
      return http.Response('', 200);
    }
    return http.Response('', 404);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  final db = AppDatabase.instance;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v036_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await db.database;
  });

  setUp(() async {
    await db.clearAllContacts();
    for (final a in await db.getSyncAccounts()) {
      await db.deleteSyncAccount(a['id'] as String);
    }
    await db.setSetting(SyncTargets.defaultContactBookSettingKey, '');
    for (final id in ['bookOn', 'bookOff', 'carddav_acc1']) {
      final books = await db.getAddressBooks();
      if (books.any((b) => b['id'] == id)) await db.deleteAddressBook(id);
    }
    SystemAccountBridge.instance = _EditableBridge();
  });

  Future<void> seedBook(String id, {bool enabled = true}) async {
    await db.upsertAddressBook({
      'id': id,
      'name': id,
      'color_hex': '#2563EB',
      'kind': 'carddav',
      'account_id': 'acc1',
      'url': 'https://nas.example.com/carddav/u/$id/',
      'read_only': 0,
      'enabled': enabled ? 1 : 0,
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'sort_order': 10,
    });
  }

  test('v0.3.6：仅属于已禁用远程通讯录的联系人不推送到神奇通讯录，重新启用后恢复', () async {
    await seedBook('bookOn');
    await seedBook('bookOff', enabled: false);
    final bridge = _EditableBridge();
    final service = SystemAccountSyncService(bridge: bridge, db: db);

    final onlyOn = Contact.create(displayName: '启用甲');
    final onlyOff = Contact.create(displayName: '禁用乙');
    final both = Contact.create(displayName: '双归属丙');
    final noBook = Contact.create(displayName: '无归属丁');
    for (final c in [onlyOn, onlyOff, both, noBook]) {
      await db.saveContact(c);
    }
    await db.addContactToBook(onlyOn.uid, 'bookOn');
    await db.addContactToBook(onlyOff.uid, 'bookOff');
    await db.addContactToBook(both.uid, 'bookOn');
    await db.addContactToBook(both.uid, 'bookOff');

    await service.sync(contacts: true, calendar: false, importOther: false);
    final pushedUids = bridge.pushedContacts.map((e) => e['uid']).toSet();
    expect(pushedUids, contains(onlyOn.uid));
    expect(pushedUids, contains(both.uid));
    expect(pushedUids, contains(noBook.uid));
    expect(pushedUids.contains(onlyOff.uid), isFalse,
        reason: '仅归属已禁用远程通讯录的联系人不推送，分账号数量随之排除');
    expect(bridge.systemContacts.any((r) => r.sourceId == onlyOff.uid), isFalse);
    // 禁用通讯录联系人缓存保留，且清除系统绑定元数据
    final cachedOff = await db.getContactByUid(onlyOff.uid);
    expect(cachedOff!.deleted, isFalse);
    expect(cachedOff.nativeSyncHash, isNull);

    // 重新启用该远程通讯录 → 下次同步恢复推送
    await db.updateAddressBookFields('bookOff', {'enabled': 1});
    await service.sync(contacts: true, calendar: false, importOther: false);
    expect(bridge.pushedContacts.any((e) => e['uid'] == onlyOff.uid), isTrue);
    final restored = await db.getContactByUid(onlyOff.uid);
    expect(restored!.nativeSyncHash, isNotNull);
  });

  test('v0.3.6：系统侧带 DELETED 标记的删光操作传播删除；无标记空结果仍熔断', () async {
    final bridge = _EditableBridge();
    final service = SystemAccountSyncService(bridge: bridge, db: db);
    final a = Contact.create(displayName: '甲');
    final b = Contact.create(displayName: '乙');
    await db.saveContact(a);
    await db.saveContact(b);
    await service.sync(contacts: true, calendar: false, importOther: false);
    expect(bridge.systemContacts.length, 2);

    // 系统侧删光：raw contact 全部标记 DELETED=1，无 SOURCE_ID 活跃行
    bridge.deletedSourceIds = {a.uid, b.uid};
    bridge.systemContacts = [];
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.contactsDeleted, 2);
    expect((await db.getContactByUid(a.uid))!.deleted, isTrue);
    expect((await db.getContactByUid(b.uid))!.deleted, isTrue);
    expect(bridge.pushedContacts, isEmpty);

    // 无任何 DELETED 标记的空拉取仍按异常熔断，不误删
    final c = Contact.create(displayName: '丙');
    await db.saveContact(c);
    await service.sync(contacts: true, calendar: false, importOther: false);
    bridge.systemContacts = [];
    bridge.deletedSourceIds = <String>{};
    final r2 = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r2.contactsDeleted, 0);
    expect((await db.getContactByUid(c.uid))!.deleted, isFalse);
    expect(bridge.systemContacts.any((row) => row.sourceId == c.uid), isTrue);
  });

  test('v0.3.6：系统侧新建/编辑联系人同步到缓存并携带 providerId 认领 raw contact', () async {
    await seedBook('bookOn');
    await db.setSetting(SyncTargets.defaultContactBookSettingKey, 'bookOn');
    final bridge = _EditableBridge();
    final service = SystemAccountSyncService(bridge: bridge, db: db);

    // 系统通讯录「神奇通讯录」账号下直接新建（SOURCE_ID 为空）
    bridge.systemContacts = [
      const SystemContactRow(
        sourceId: '',
        providerId: '7001',
        displayName: '系统新建',
        givenName: '新建',
        phones: [ContactValue('13900000001')],
      ),
    ];
    final r = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r.contactsPulled, 1);
    final created = (await db.getContacts()).single;
    expect(created.displayName, '系统新建');
    expect(created.nativeId, '7001');
    expect(created.bookIds, contains('bookOn'));
    expect(
      bridge.pushedContacts.single['providerId'],
      '7001',
      reason: '推送载荷携带 providerId，原生据此认领系统新建的 raw contact 并补写 SOURCE_ID',
    );
    expect(bridge.systemContacts.single.sourceId, created.uid);
    expect(bridge.systemContacts.single.providerId, '7001');

    // 系统侧编辑：清空姓名分段与电话
    bridge.systemContacts = [
      const SystemContactRow(
        sourceId: '',
        providerId: '7001',
        displayName: '系统改名',
        givenName: '',
        familyName: '',
        phones: [],
      ),
    ];
    bridge.systemContacts[0] = SystemContactRow(
      sourceId: created.uid,
      providerId: '7001',
      displayName: '系统改名',
      givenName: '',
      familyName: '',
      phones: const [],
    );
    final r2 = await service.sync(contacts: true, calendar: false, importOther: false);
    expect(r2.contactsUpdated, 1);
    final edited = (await db.getContactByUid(created.uid))!;
    expect(edited.displayName, '系统改名');
    expect(edited.givenName, isEmpty);
    expect(edited.phones, isEmpty);
  });

  test('v0.3.6：系统↔远端双向同步（系统改→远端；远端改/删→缓存与系统）', () async {
    const accountId = 'acc1';
    await db.upsertSyncAccount({
      'id': 'native1',
      'protocol': 'native',
      'provider': 'native',
      'display_name': '系统账号',
      'base_url': '',
      'username': '',
      'secret_ref': 'sync_secret_native1',
      'enabled': 1,
      'allow_self_signed': 1,
      'last_sync_at': null,
      'last_error': null,
    });
    await db.upsertSyncAccount({
      'id': accountId,
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': 'CardDAV',
      'base_url': 'https://nas.example.com/carddav/u/',
      'username': 'u',
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
      'last_sync_at': null,
      'last_error': null,
    });
    final server = _FakeCardDav();
    server.resources['/carddav/u/addrA/c1.vcf'] = _vcard('c1', '初始', '13800000001');
    final bridge = _EditableBridge();
    final service = SystemAccountSyncService(bridge: bridge, db: db);
    final engine = SyncEngine(
      client: _FakeClient(server.handle),
      secretReader: (_) async => 'pw',
    );
    final hub = SyncHub(engine: engine, db: db, bridge: bridge, systemService: service);

    // 首次同步：远端拉取到缓存，再镜像到「神奇通讯录」
    await hub.run(includeSystem: true, includeRemote: true, importOther: false, lock: false);
    var local = await db.getContactByUid('c1');
    expect(local, isNotNull);
    expect(local!.displayName, '初始');
    expect(bridge.systemContacts.any((r) => r.sourceId == 'c1'), isTrue);

    // 1) 系统侧修改 → 缓存 → 远端
    bridge.systemContacts = [
      SystemContactRow(
        sourceId: 'c1',
        providerId: bridge.systemContacts.first.providerId,
        displayName: '系统改',
        phones: const [ContactValue('13800000001')],
      ),
    ];
    server.puts.clear();
    await hub.run(includeSystem: true, includeRemote: true, importOther: false, lock: false);
    local = await db.getContactByUid('c1');
    expect(local!.displayName, '系统改');
    expect(server.puts.any((b) => b.contains('FN:系统改')), isTrue,
        reason: '系统通讯录改动应同步到应用缓存并推送远程服务器');

    // 2) 远端修改 → 缓存 → 系统
    server.resources['/carddav/u/addrA/c1.vcf'] = _vcard('c1', '远端改', '13800000001');
    server._etags.remove('/carddav/u/addrA/c1.vcf');
    await hub.run(includeSystem: true, includeRemote: true, importOther: false, lock: false);
    local = await db.getContactByUid('c1');
    expect(local!.displayName, '远端改');
    expect(
      bridge.systemContacts.any((r) => r.sourceId == 'c1' && r.displayName == '远端改'),
      isTrue,
      reason: '远程服务器改动应同步到缓存与系统联系人',
    );

    // 3) 远端删除 → 缓存删除 → 系统移除
    server.resources.clear();
    await hub.run(includeSystem: true, includeRemote: true, importOther: false, lock: false);
    local = await db.getContactByUid('c1');
    expect(local?.deleted, isTrue);
    expect(bridge.systemContacts.any((r) => r.sourceId == 'c1'), isFalse,
        reason: '远端已删除的联系人不应残留在系统「神奇通讯录」中');
    expect(bridge.pushedContacts.any((e) => e['uid'] == 'c1'), isFalse);
  });

  test('v0.3.6：contacts.xml 提供 EditSchema 编辑声明，保留 v0.3.5 不写 Settings/Groups 行为', () {
    final contactsXml = File('android/app/src/main/res/xml/contacts.xml').readAsStringSync();
    expect(contactsXml, contains('<ContactsAccountType'));
    expect(contactsXml, contains('<EditSchema>'));
    expect(contactsXml, contains('kind="name"'));
    expect(contactsXml, contains('kind="phone"'));
    expect(contactsXml, contains('kind="email"'));
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('android.provider.CONTACTS_STRUCTURE'));
    expect(manifest, contains('@xml/contacts'));
    final bridgeKt = File(
            'android/app/src/main/kotlin/com/magicschedule/magic_schedule/SystemAccountBridge.kt')
        .readAsStringSync();
    expect(bridgeKt, contains('RAW_CONTACT_IS_READ_ONLY'));
    expect(bridgeKt, contains('pullDeletedContactSourceIds'));
  });
}
