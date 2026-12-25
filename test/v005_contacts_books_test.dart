import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/address_book.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';
import 'package:magic_schedule/shared/widgets/common.dart';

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

/// 模拟群晖 CardDAV：一个账户下 3 个地址簿（A/B 可写、C 只读），支持 REPORT/PUT/DELETE。
class _FakeCardDavServer {
  final Map<String, Map<String, String>> resources = {
    '/carddav/u/addrA/': {
      '/carddav/u/addrA/zhang.vcf': _vcard('zhang-uid', '张三', '13800138001'),
    },
    '/carddav/u/addrB/': {
      '/carddav/u/addrB/zhang.vcf': _vcard('zhang-uid', '张三', '13800138001'),
      '/carddav/u/addrB/li.vcf': _vcard('li-uid', '李四', '13800138002'),
    },
    '/carddav/u/addrC/': {},
  };
  final Map<String, String> etags = {};
  int _seq = 0;
  final List<String> puts = [];
  final List<String> deletes = [];

  String etagFor(String path) => etags.putIfAbsent(path, () => '"e${++_seq}"');

  http.Response _xml(String body) => http.Response.bytes(
      utf8.encode(body), 207, headers: {'content-type': 'application/xml; charset=utf-8'});

  http.Response handle(http.BaseRequest req) {
    final path = req.url.path;
    if (req.method == 'PROPFIND') {
      if (path == '/carddav/u/addrA/') {
        return _xml(
            '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:carddav">'
            '<D:response><D:href>/carddav/u/addrA/</D:href><D:propstat><D:prop>'
            '<D:resourcetype><C:addressbook/><D:collection/></D:resourcetype>'
            '<D:displayname>Book A</D:displayname>'
            '<D:current-user-privilege-set><D:privilege><D:write/></D:privilege><D:privilege><D:read/></D:privilege></D:current-user-privilege-set>'
            '<C:addressbook-home-set><D:href>/carddav/u/</D:href></C:addressbook-home-set>'
            '</D:prop></D:propstat></D:response></D:multistatus>');
      }
      if (path == '/carddav/u/') {
        String book(String href, String name, bool writable) =>
            '<D:response><D:href>$href</D:href><D:propstat><D:prop>'
            '<D:resourcetype><C:addressbook/><D:collection/></D:resourcetype>'
            '<D:displayname>$name</D:displayname>'
            '<D:current-user-privilege-set>'
            '<D:privilege><D:read/></D:privilege>'
            '${writable ? '<D:privilege><D:write/></D:privilege>' : ''}'
            '</D:current-user-privilege-set>'
            '</D:prop></D:propstat></D:response>';
        return _xml(
            '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:carddav">'
            '${book('/carddav/u/addrA/', 'Book A', true)}'
            '${book('/carddav/u/addrB/', 'Book B', true)}'
            '${book('/carddav/u/addrC/', 'Book C', false)}'
            '</D:multistatus>');
      }
      return http.Response('', 404);
    }
    if (req.method == 'REPORT') {
      final bookPath = path.endsWith('/') ? path : '$path/';
      final entries = resources[bookPath] ?? const <String, String>{};
      final buf = StringBuffer(
          '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:carddav">');
      entries.forEach((href, vcf) {
        buf.write('<D:response><D:href>$href</D:href><D:propstat><D:prop>'
            '<D:getetag>${etagFor(href)}</D:getetag>'
            '<C:address-data><![CDATA[$vcf]]></C:address-data>'
            '</D:prop></D:propstat></D:response>');
      });
      buf.write('</D:multistatus>');
      return _xml(buf.toString());
    }
    if (req.method == 'PUT') {
      final body = (req as http.Request).body;
      final bookPath = req.url.path.substring(0, req.url.path.lastIndexOf('/') + 1);
      if (bookPath.endsWith('/addrC/')) return http.Response('', 403);
      resources.putIfAbsent(bookPath, () => {})[req.url.path] = body;
      etags.remove(req.url.path);
      puts.add(req.url.toString());
      return http.Response('', 201, headers: {'etag': etagFor(req.url.path)});
    }
    if (req.method == 'DELETE') {
      deletes.add(req.url.toString());
      resources.forEach((_, map) => map.remove(req.url.path));
      etags.remove(req.url.path);
      return http.Response('', 200);
    }
    return http.Response('', 404);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v005_books_');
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

  test('CardDAV 多通讯录发现、同一联系人归属多个通讯录、指定通讯录推送与移除同步', () async {
    const accountId = 'multi_book_account';
    const account = <String, Object?>{
      'id': accountId,
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': '群晖多通讯录',
      'base_url': 'https://nas.example.com/carddav/u/addrA/',
      'username': 'u',
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    };
    await AppDatabase.instance.upsertSyncAccount(account);
    final server = _FakeCardDavServer();
    final client = _FakeClient(server.handle);
    final engine = SyncEngine(client: client, secretReader: (_) async => 'pw');

    final first = await engine.syncAccount(account);
    expect(first.ok, isTrue, reason: first.error);

    // 1) 发现 3 个通讯录并识别只读
    final books = await AppDatabase.instance.getAddressBooks();
    Map<String, Object?> bookByUrl(String suffix) =>
        books.firstWhere((b) => b['kind'] == 'carddav' && (b['url'] as String).endsWith(suffix));
    final bookA = bookByUrl('/addrA/');
    final bookB = bookByUrl('/addrB/');
    final bookC = bookByUrl('/addrC/');
    expect(bookA['name'], 'Book A');
    expect(bookB['name'], 'Book B');
    expect(bookA['read_only'], 0);
    expect(bookB['read_only'], 0);
    expect(bookC['read_only'], 1);
    expect(bookA['id'], AddressBook.remoteIdFor(accountId, bookA['url'] as String));

    // 2) 同一联系人（张三）同时归属 Book A 与 Book B，李四仅归属 Book B
    var contacts = await AppDatabase.instance.getContacts();
    expect(contacts.length, 2);
    final zhang = contacts.firstWhere((c) => c.displayName == '张三');
    final li = contacts.firstWhere((c) => c.displayName == '李四');
    expect(zhang.bookIds.toSet(), {bookA['id'], bookB['id']});
    expect(li.bookIds, contains(bookB['id']));

    // 3) 批量归属 API：将本地联系人加入指定通讯录
    final wang = Contact.create(
      displayName: '王五',
      phones: const [ContactValue('13800138003', type: 'cell')],
    );
    await AppDatabase.instance.saveContact(wang);
    await AppDatabase.instance.addContactToBook(wang.uid, AddressBook.localDefaultId);
    await AppDatabase.instance.addContactsToBooks([wang.uid], [bookB['id'] as String]);
    expect((await AppDatabase.instance.getContactBookIds(wang.uid)).toSet(),
        {AddressBook.localDefaultId, bookB['id']});

    // 4) 同步：仅推送到成员所在通讯录 Book B（不推送到 Book A / 只读 Book C）
    server.puts.clear();
    final second = await engine.syncAccount(account);
    expect(second.ok, isTrue, reason: second.error);
    expect(server.puts.any((u) => u.contains('/addrB/${wang.uid}.vcf')), isTrue);
    expect(server.puts.any((u) => u.contains('/addrA/')), isFalse);
    expect(server.puts.any((u) => u.contains('/addrC/')), isFalse);
    final stateB =
        await AppDatabase.instance.getContactSyncState(accountId, bookB['id'] as String, wang.uid);
    expect(stateB, isNotNull);
    expect(stateB!['remote_href'], contains('/addrB/${wang.uid}.vcf'));
    expect(await AppDatabase.instance.getContactSyncState(
        accountId, bookA['id'] as String, wang.uid), isNull);

    // 5) 再次同步：远端已包含王五且内容一致，不重复创建/覆盖
    server.puts.clear();
    final third = await engine.syncAccount(account);
    expect(third.ok, isTrue, reason: third.error);
    expect(server.puts, isEmpty);
    contacts = await AppDatabase.instance.getContacts();
    expect(contacts.where((c) => c.displayName == '王五').length, 1);
    expect(contacts.length, 3);

    // 6) 取消某通讯录归属后同步：从该远程通讯录删除对应 vCard，联系人在本地保留
    await AppDatabase.instance.removeContactFromBook(wang.uid, bookB['id'] as String);
    server.deletes.clear();
    final fourth = await engine.syncAccount(account);
    expect(fourth.ok, isTrue, reason: fourth.error);
    expect(server.deletes.any((u) => u.contains('/addrB/${wang.uid}.vcf')), isTrue);
    expect(await AppDatabase.instance.getContactByUid(wang.uid), isNotNull);
    expect(await AppDatabase.instance.getContactSyncState(
        accountId, bookB['id'] as String, wang.uid), isNull);
    expect(await AppDatabase.instance.getContactSyncState(
        accountId, bookA['id'] as String, wang.uid), isNull);

    // 7) 远程通讯录与日历清单别名：设置别名后展示别名，再次同步不丢失
    await AppDatabase.instance.setAddressBookAlias(bookA['id'] as String, '公司通讯录');
    var refreshed = (await AppDatabase.instance.getAddressBooks())
        .firstWhere((b) => b['id'] == bookA['id']);
    expect(addressBookDisplayName(refreshed), '公司通讯录');
    await engine.syncAccount(account);
    refreshed = (await AppDatabase.instance.getAddressBooks())
        .firstWhere((b) => b['id'] == bookA['id']);
    expect(refreshed['alias'], '公司通讯录', reason: '同步刷新地址簿元数据时不应丢失别名');
    await AppDatabase.instance.setAddressBookAlias(bookA['id'] as String, '');
    refreshed = (await AppDatabase.instance.getAddressBooks())
        .firstWhere((b) => b['id'] == bookA['id']);
    expect(addressBookDisplayName(refreshed), 'Book A');

    await AppDatabase.instance.updateCalendarFields('local_work', {'alias': '工作'});
    final cal = await AppDatabase.instance.getCalendar('local_work');
    expect(calendarDisplayName(cal!), '工作');
    await AppDatabase.instance.updateCalendarFields('local_work', {'alias': null});
    expect(calendarDisplayName((await AppDatabase.instance.getCalendar('local_work'))!), '工作日程');
  });

  test('单联系人移除远程通讯录：DELETE 成功并清理该地址簿同步状态', () async {
    const accountId = 'remove_book_account';
    const account = <String, Object?>{
      'id': accountId,
      'protocol': 'carddav',
      'display_name': '群晖通讯录',
      'base_url': 'https://nas.example.com/carddav/u/addrA/',
      'username': 'u',
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    };
    await AppDatabase.instance.upsertSyncAccount(account);
    final server = _FakeCardDavServer();
    final engine = SyncEngine(client: _FakeClient(server.handle), secretReader: (_) async => 'pw');
    await engine.syncAccount(account);
    final books = await AppDatabase.instance.getAddressBooks();
    final bookA = books.firstWhere((b) => b['kind'] == 'carddav' && (b['url'] as String).endsWith('/addrA/'));
    final zhang = (await AppDatabase.instance.getContacts()).firstWhere((c) => c.displayName == '张三');
    expect(await AppDatabase.instance.getContactSyncState(accountId, bookA['id'] as String, zhang.uid), isNotNull);
    final ok = await engine.removeContactFromRemoteBook(account, bookA['id'] as String, zhang.uid);
    expect(ok, isTrue);
    expect(server.deletes.any((u) => u.contains('/addrA/zhang.vcf')), isTrue);
    expect(await AppDatabase.instance.getContactSyncState(accountId, bookA['id'] as String, zhang.uid), isNull);
  });

  test('日程/联系人表与地址簿关联：更新/保留归属', () async {
    final c = Contact.create(displayName: '归属测试', phones: const [ContactValue('13900000000', type: 'cell')]);
    await AppDatabase.instance.saveContact(c);
    await AppDatabase.instance.setContactBooks(c.uid, [AddressBook.localDefaultId, 'extra_book']);
    expect((await AppDatabase.instance.getContactByUid(c.uid))!.bookIds.toSet(),
        {AddressBook.localDefaultId, 'extra_book'});
    await AppDatabase.instance.removeContactFromBook(c.uid, 'extra_book');
    expect((await AppDatabase.instance.getContactByUid(c.uid))!.bookIds, [AddressBook.localDefaultId]);
    expect(await AppDatabase.instance.getContacts(includeDeleted: false).then((l) => l.any((e) => e.uid == c.uid)), isTrue);
    // 清理测试联系人以免影响其它用例
    await AppDatabase.instance.deleteContact(c.uid, hard: true);
  });


  test('远程通讯录禁用：禁用后不拉取不推送不删除，重新启用后恢复，发现流程保留禁用与重命名', () async {
    const accountId = 'disabled_book_account';
    const account = <String, Object?>{
      'id': accountId,
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': '群晖 Contacts（旧名）',
      'base_url': 'https://nas.example.com/carddav/u/addrA/',
      'username': 'u',
      'secret_ref': 'sync_secret_$accountId',
      'enabled': 1,
      'allow_self_signed': 1,
    };
    await AppDatabase.instance.upsertSyncAccount(account);
    await AppDatabase.instance.updateSyncAccountName(accountId, '家庭通讯录');
    final server = _FakeCardDavServer();
    final engine = SyncEngine(client: _FakeClient(server.handle), secretReader: (_) async => 'pw');

    final first = await engine.syncAccount(account);
    expect(first.ok, isTrue, reason: first.error);
    var books = await AppDatabase.instance.getAddressBooks();
    final bookB = books.firstWhere(
        (b) => b['kind'] == 'carddav' && (b['url'] as String).endsWith('/addrB/'));
    expect((await AppDatabase.instance.getContacts()).length, 2);

    // 禁用 Book B：远端 Book B 清空并新增一个联系人
    await AppDatabase.instance.setAddressBookEnabled(bookB['id'] as String, false);
    server.resources['/carddav/u/addrB/']!.clear();
    server.resources['/carddav/u/addrB/']!['/carddav/u/addrB/new.vcf'] =
        _vcard('new-uid', '新联系人', '13800138009');
    server.puts.clear();
    server.deletes.clear();
    final second = await engine.syncAccount(account);
    expect(second.ok, isTrue, reason: second.error);
    // 未对禁用通讯录发出写入/删除，也未拉取其远端变更
    expect(server.puts.any((u) => u.contains('/addrB/')), isFalse);
    expect(server.deletes.any((u) => u.contains('/addrB/')), isFalse);
    var contacts = await AppDatabase.instance.getContacts();
    expect(contacts.any((c) => c.displayName == '新联系人'), isFalse);
    expect(contacts.any((c) => c.displayName == '李四'), isTrue);
    // 发现流程保留禁用状态、重命名后的同步源名称与本地禁用集合
    books = await AppDatabase.instance.getAddressBooks();
    final bAfter = books.firstWhere((b) => b['id'] == bookB['id']);
    expect(bAfter['enabled'], 0);
    expect(await AppDatabase.instance.getEnabledAddressBookIds(),
        isNot(contains(bookB['id'])));
    final renamed =
        (await AppDatabase.instance.getSyncAccounts()).firstWhere((a) => a['id'] == accountId);
    expect(renamed['display_name'], '家庭通讯录');

    // 重新启用：下次同步拉取 Book B 的新联系人，并按远端变更移除李四的该通讯录归属
    await AppDatabase.instance.setAddressBookEnabled(bookB['id'] as String, true);
    final third = await engine.syncAccount(account);
    expect(third.ok, isTrue, reason: third.error);
    contacts = await AppDatabase.instance.getContacts();
    expect(contacts.any((c) => c.displayName == '新联系人'), isTrue);
    expect(contacts.any((c) => c.displayName == '李四'), isFalse);
    await AppDatabase.instance.deleteSyncAccount(accountId);
  });
}
