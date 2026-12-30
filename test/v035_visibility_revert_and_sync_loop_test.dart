import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/platform/camera_permission.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/sync/system_account_sync.dart';

/// v0.3.5：记录 ensureAccount 调用次数的假桥，用于验证同步循环已被切断。
class _LoopProbeBridge implements SystemAccountBridge {
  @override
  Future<Set<String>> pullDeletedEventUids() async => const <String>{};

  Set<String> deletedSourceIds = <String>{};
  bool supported = true;
  bool accountExists = true;
  bool contactsAccountExists = true;
  bool contactsPermission = true;
  bool contactsSettingsVisible = false;
  bool contactsGroupVisible = false;
  int ensureAccountCalls = 0;

  @override
  bool get isSupported => supported;
  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}

  @override
  Future<SystemAccountStatus> status() async => SystemAccountStatus(
        supported: supported,
        accountExists: accountExists,
        contactsAccountExists: contactsAccountExists,
        contactsPermission: contactsPermission,
        contactsSettingsVisible: contactsSettingsVisible,
        contactsGroupVisible: contactsGroupVisible,
        contactsSyncable: contactsAccountExists,
        calendarSyncable: accountExists,
        autoSync: accountExists,
      );

  @override
  Future<SystemAccountStatus> ensureAccount({
    String accountName = kSystemAccountName,
    int periodSeconds = 0,
  }) async {
    ensureAccountCalls++;
    return status();
  }

  @override
  Future<void> updatePeriodicSync(int minutes) async {}
  @override
  Future<void> scheduleBackgroundSync({required int minutes, required bool enabled}) async {}
  @override
  Future<void> removeAccount() async {}
  @override
  Future<Map<String, String>> pushContacts(List<Map<String, Object?>> contacts) async => const {};
  @override
  Future<List<SystemContactRow>?> pullContacts() async => const [];
  @override
  Future<List<SystemContactRow>> pullOtherContacts() async => const [];
  @override
  Future<Map<String, String>?> createSystemContact(
    Map<String, Object?> contact, {
    String? accountName,
    String? accountType,
  }) async =>
      null;
  @override
  Future<bool> updateSystemContact(String rawContactId, Map<String, Object?> contact) async => false;
  @override
  Future<bool> deleteSystemContact(String rawContactId) async => false;
  @override
  Future<Set<String>> pullDeletedContactSourceIds() async => deletedSourceIds;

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
    tempDir = Directory.systemTemp.createTempSync('magic_v035_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await db.database;
  });

  setUp(() async {
    await db.clearAllItems();
    await db.clearAllContacts();
  });

  test('v0.3.5：显示设置/分组诊断值为 false 时不再反复 ensureAccount（切断同步循环）', () async {
    final bridge = _LoopProbeBridge();
    final service = SystemAccountSyncService(bridge: bridge, db: db);
    await service.sync(contacts: true, calendar: false, importOther: false);
    expect(bridge.ensureAccountCalls, 0,
        reason: 'v0.3.5 恢复 v0.3.1 自愈条件：Settings/分组诊断值不应触发 ensureAccount 写操作');
  });

  test('v0.3.5：联系人账号缺失时仍会自愈 ensureAccount 一次', () async {
    final bridge = _LoopProbeBridge()..contactsAccountExists = false;
    final service = SystemAccountSyncService(bridge: bridge, db: db);
    await service.sync(contacts: true, calendar: false, importOther: false);
    expect(bridge.ensureAccountCalls, 1);
  });

  test('v0.3.5：相机权限通道在非 Android 环境安全降级', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('com.magicschedule/camera_permission'), null);
    expect(await CameraPermission.check(), isTrue);
    expect(await CameraPermission.request(), isFalse);
    expect(await CameraPermission.openSettings(), isFalse);
  });

  test('v0.3.5：相机权限通道按原生结果返回', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.magicschedule/camera_permission'),
      (call) async {
        switch (call.method) {
          case 'check':
            return false;
          case 'request':
            return true;
          case 'openSettings':
            return true;
        }
        return null;
      },
    );
    expect(await CameraPermission.check(), isFalse);
    expect(await CameraPermission.request(), isTrue);
    expect(await CameraPermission.openSettings(), isTrue);
    messenger.setMockMethodCallHandler(
        const MethodChannel('com.magicschedule/camera_permission'), null);
  });
}
