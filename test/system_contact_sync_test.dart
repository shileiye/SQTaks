import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/platform/native_contacts.dart';
import 'package:magic_schedule/core/sync/system_contact_sync.dart';

class FakeContactsBridge implements ContactsBridge {
  @override
  bool isSupported = true;
  bool permission = true;
  final List<NativeContactPayload> native = [];
  int upsertCalls = 0;
  int _next = 1;

  void addNative(NativeContactPayload p) => native.add(p);

  @override
  Future<bool> requestPermission() async => permission;

  @override
  Future<List<NativeContactPayload>> fetchContacts() async => List.of(native);

  @override
  Future<String?> upsertContact(Contact contact) async {
    upsertCalls++;
    final id = contact.nativeId ?? 'n${_next++}';
    final payload = NativeContactPayload(
      id: id,
      displayName: contact.displayName,
      givenName: contact.givenName,
      familyName: contact.familyName,
      phones: contact.phones,
      emails: contact.emails,
      company: contact.company,
      title: contact.title,
      note: contact.note,
      birthday: contact.birthday,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final idx = native.indexWhere((e) => e.id == id);
    if (idx >= 0) {
      native[idx] = payload;
    } else {
      native.add(payload);
    }
    return id;
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = Directory.systemTemp.createTempSync('magic_sys_contacts_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    await AppDatabase.instance.database;
  });

  setUp(() async {
    await AppDatabase.instance.clearAllContacts();
    await AppDatabase.instance.clearAllItems();
  });

  test('系统联系人导入本地并生成生日日程，二次同步不回声', () async {
    final bridge = FakeContactsBridge()
      ..addNative(const NativeContactPayload(
        id: 'n1',
        displayName: '王五',
        phones: [ContactValue('13700000001', type: 'cell')],
        birthday: ContactDate(year: 1990, month: 8, day: 8),
        updatedAt: 1000,
      ));
    final svc = SystemContactSyncService(bridge: bridge);
    final r1 = await svc.sync();
    expect(r1.ok, isTrue, reason: r1.error);
    expect(r1.pulled, 1);
    var contacts = await AppDatabase.instance.getContacts();
    expect(contacts.length, 1);
    expect(contacts.single.displayName, '王五');
    expect(contacts.single.nativeId, 'n1');
    expect(contacts.single.nativeSyncHash, isNotNull);
    final events = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((e) => e.title == '王五的生日')
        .toList();
    expect(events, isNotEmpty);
    expect(bridge.upsertCalls, 0);

    final r2 = await svc.sync();
    expect(r2.ok, isTrue);
    expect(r2.pulled, 0);
    expect(r2.pushed, 0);
    expect(bridge.upsertCalls, 0, reason: '内容一致时不应写回系统通讯录，避免回声');
  });

  test('系统侧更新按较新时间同步到本地并保留同步开关', () async {
    final bridge = FakeContactsBridge()
      ..addNative(const NativeContactPayload(id: 'n2', displayName: '张三', note: '旧备注', updatedAt: 1000));
    final svc = SystemContactSyncService(bridge: bridge);
    await svc.sync();
    var local = (await AppDatabase.instance.getContacts()).single;
    await AppDatabase.instance.saveContact(local.copyWith(syncBirthday: false, syncEvents: false));
    // 系统侧修改且更新时间晚于本地修改时间
    bridge.native[0] = NativeContactPayload(
      id: 'n2',
      displayName: '张三',
      note: '系统新备注',
      updatedAt: DateTime.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch,
    );
    final r = await svc.sync();
    expect(r.ok, isTrue);
    expect(r.updated, 1);
    local = (await AppDatabase.instance.getContacts()).single;
    expect(local.note, '系统新备注');
    expect(local.syncBirthday, isFalse);
    expect(local.syncEvents, isFalse);
  });

  test('本地修改写回系统通讯录，不新增重复联系人', () async {
    final bridge = FakeContactsBridge()
      ..addNative(const NativeContactPayload(id: 'n3', displayName: '李四', note: '旧', updatedAt: 1000));
    final svc = SystemContactSyncService(bridge: bridge);
    await svc.sync();
    final local = (await AppDatabase.instance.getContacts()).single;
    await AppDatabase.instance.saveContact(local.copyWith(note: '本地新备注'));
    final before = bridge.upsertCalls;
    final r = await svc.sync();
    expect(r.ok, isTrue);
    expect(r.pushed, 1);
    expect(bridge.upsertCalls, before + 1);
    expect(bridge.native.length, 1);
    expect(bridge.native.single.note, '本地新备注');
    final after = await AppDatabase.instance.getContacts();
    expect(after.length, 1);
    expect(after.single.uid, local.uid);
  });

  test('本地新增联系人写入系统通讯录并记录 native_id；未绑定本地联系人按特征匹配系统联系人', () async {
    final bridge = FakeContactsBridge()
      ..addNative(const NativeContactPayload(
        id: 'n4',
        displayName: '赵六',
        phones: [ContactValue('13900001234', type: 'cell')],
        note: '系统原备注',
        updatedAt: 1000,
      ));
    final svc = SystemContactSyncService(bridge: bridge);
    // 本地已有同电话联系人（未绑定 nativeId）
    final local = Contact.create(
      displayName: '赵六',
      phones: const [ContactValue('+86 139-0000-1234', type: 'cell')],
      note: '本地备注',
    );
    await AppDatabase.instance.saveContact(local);
    final r1 = await svc.sync();
    expect(r1.ok, isTrue, reason: r1.error);
    expect(r1.matched, 1);
    expect(r1.pushed, 1);
    var contacts = await AppDatabase.instance.getContacts();
    expect(contacts.length, 1);
    expect(contacts.single.nativeId, 'n4');
    expect(contacts.single.note, '本地备注');
    expect(bridge.native.single.note, '本地备注');

    // 再新增一个仅本地的联系人，写入系统通讯录
    final local2 = Contact.create(displayName: '钱七', phones: const [ContactValue('13600000000')]);
    await AppDatabase.instance.saveContact(local2);
    final r2 = await svc.sync();
    expect(r2.ok, isTrue);
    expect(r2.pushed, 1);
    contacts = await AppDatabase.instance.getContacts();
    expect(contacts.length, 2);
    final qian = contacts.firstWhere((c) => c.displayName == '钱七');
    expect(qian.nativeId, isNotNull);
    expect(bridge.native.length, 2);
  });

  test('未授权或非移动平台返回明确错误', () async {
    final denied = FakeContactsBridge()..permission = false;
    final r1 = await SystemContactSyncService(bridge: denied).sync();
    expect(r1.ok, isFalse);
    expect(r1.error, contains('权限'));

    final unsupported = FakeContactsBridge()..isSupported = false;
    final r2 = await SystemContactSyncService(bridge: unsupported).sync();
    expect(r2.ok, isFalse);
    expect(r2.error, contains('Android / iOS'));
  });
}
