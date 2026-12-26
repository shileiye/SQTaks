import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/address_book.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';

class _Res {
  final String body;
  final int status;
  const _Res(this.body, this.status);
}

class _FakeClient extends http.BaseClient {
  final _Res Function(http.BaseRequest) responder;
  final List<http.BaseRequest> requests = [];

  _FakeClient(this.responder);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final r = responder(request);
    return http.StreamedResponse(Stream.value(utf8.encode(r.body)), r.status,
        headers: {'content-type': 'application/xml; charset=utf-8'});
  }
}

void main() {
  late Directory tempDir;
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempDir = Directory.systemTemp.createTempSync('magic_v012_upgrade_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
  });

  test('v0.1.2 升级：ETag 未变但内容指纹不同，拉取远端完整动态字段补齐存量联系人', () async {
    final db = AppDatabase.instance;
    await db.database;
    const accountId = 'acc_upgrade';
    const bookUrl = 'https://nas.example.com/carddav/t1/contacts/';
    const href = 'https://nas.example.com/carddav/t1/contacts/zhang.vcf';
    const etag = '"same-etag"';
    const uid = 'zhang-uid';
    final bookId = AddressBook.remoteIdFor(accountId, bookUrl);

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    // 模拟 v0.1.1 旧库：ORG 多段被压平在 company，无 department / extra_fields
    final legacy = Contact.create(
      displayName: '张 啊 三',
      company: '三大公司;两大部门',
      title: '一大职位',
      address: '住宅2 啊是打算大 中和镇盛世佳苑37栋 成都市 四川省 610000 中国 成都 四川 610000 中国',
    ).copyWith(
      uid: uid,
      createdAt: DateTime.fromMillisecondsSinceEpoch(nowMs - 10000, isUtc: true),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs - 10000, isUtc: true),
    );
    await db.saveContact(legacy, bumpVersion: false);
    await db.addContactToBook(uid, bookId);
    await db.upsertContactSyncState({
      'account_id': accountId,
      'book_id': bookId,
      'contact_uid': uid,
      'remote_etag': etag,
      'remote_href': href,
      'last_synced_at': nowMs,
    });

    const vcard = 'BEGIN:VCARD\r\n'
        'VERSION:3.0\r\n'
        'UID:zhang-uid\r\n'
        'FN:张 啊 三\r\n'
        'N:张;啊 三;;;\r\n'
        'ORG:三大公司;两大部门\r\n'
        'TITLE:一大职位\r\n'
        'item1.ADR;TYPE=home:;;住宅2 啊是打算大;成都市;四川省;610000;中国\r\n'
        'item1.X-ABLabel:住宅\r\n'
        'item2.URL;TYPE=profile:https://example.com/profile\r\n'
        'item2.X-ABLabel:profile\r\n'
        'IMPP;TYPE=qq:qq:123456\r\n'
        'X-SKYPE:live:skype_user\r\n'
        'REV:20261225T000000Z\r\n'
        'END:VCARD\r\n';

    final client = _FakeClient((req) {
      if (req.method == 'PROPFIND' && req.url.toString() == bookUrl) {
        return const _Res(
          '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" '
          'xmlns:C="urn:ietf:params:xml:ns:carddav"><D:response>'
          '<D:href>/carddav/t1/contacts/</D:href><D:propstat><D:prop>'
          '<D:resourcetype><D:collection/><C:addressbook/></D:resourcetype>'
          '<D:displayname>测试通讯录</D:displayname>'
          '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>'
          '</D:response></D:multistatus>',
          207,
        );
      }
      if (req.method == 'PROPFIND') return const _Res('', 404);
      if (req.method == 'REPORT') {
        final escaped = const HtmlEscape().convert(vcard);
        return _Res(
          '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:" '
          'xmlns:C="urn:ietf:params:xml:ns:carddav"><D:response>'
          '<D:href>/carddav/t1/contacts/zhang.vcf</D:href><D:propstat><D:prop>'
          '<D:getetag>$etag</D:getetag><C:address-data>$escaped</C:address-data>'
          '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>'
          '</D:response></D:multistatus>',
          207,
        );
      }
      return const _Res('', 204);
    });

    final result = await SyncEngine(client: client).syncAccount({
      'id': accountId,
      'protocol': 'carddav',
      'display_name': '升级测试 CardDAV',
      'base_url': bookUrl,
      'username': 't1',
      'enabled': 1,
    });
    expect(result.ok, isTrue, reason: result.error);
    expect(result.pulled, 1);
    expect(client.requests.where((r) => r.method == 'PUT'), isEmpty);

    final updated = await db.getContactByUid(uid);
    expect(updated, isNotNull);
    expect(updated!.company, '三大公司');
    expect(updated.department, '两大部门');
    expect(updated.addresses.length, 1);
    expect(updated.urls.length, 1);
    expect(updated.socials.length, 2);

    // 第二次同步内容已一致，不再重复写入
    final result2 = await SyncEngine(client: client).syncAccount({
      'id': accountId,
      'protocol': 'carddav',
      'display_name': '升级测试 CardDAV',
      'base_url': bookUrl,
      'username': 't1',
      'enabled': 1,
    });
    expect(result2.ok, isTrue);
    expect(result2.pulled, 0);
  });
}
