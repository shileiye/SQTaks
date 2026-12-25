import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/app.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/navigation/navigation_provider.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/github_update_service.dart';
import 'package:magic_schedule/core/update/update_controller.dart';
import 'package:magic_schedule/core/update/update_models.dart';
import 'package:magic_schedule/features/contacts/contact_editor.dart';
import 'package:magic_schedule/features/contacts/contacts_view.dart';
import 'package:magic_schedule/shared/widgets/adaptive_scaffold.dart';

class _FakeSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => const {
        'auto_update_check': '0',
        'update_prefer_mirrors': '1',
        'theme_id': 'clear_sky',
        'brightness': 'light',
        'week_start': '1',
        'close_to_tray': '1',
      };
}

class _FakeContactActions extends ContactActions {
  _FakeContactActions(super.ref);
  Contact? savedContact;
  Set<String>? savedBooks;
  List<Contact>? deleted;

  @override
  Future<void> save(Contact contact, {Set<String>? bookIds}) async {
    savedContact = contact;
    savedBooks = bookIds;
  }

  @override
  Future<int> deleteMany(List<Contact> contacts) async {
    deleted = contacts;
    return contacts.length;
  }
}

class _FakeAddressBookActions extends AddressBookActions {
  _FakeAddressBookActions(super.ref);
  List<String>? reordered;
  Map<String, bool> enabled = {};
  List<String> deleted = [];

  @override
  Future<void> reorder(List<String> orderedIds) async {
    reordered = orderedIds;
  }

  @override
  Future<void> setEnabled(String id, bool value) async {
    enabled[id] = value;
  }

  @override
  Future<bool> delete(String id) async {
    deleted.add(id);
    return true;
  }
}

class _FakeSyncAccountActions extends SyncAccountActions {
  _FakeSyncAccountActions(super.ref);
  String? renamedId;
  String? renamedValue;

  @override
  Future<bool> rename(String id, String name) async {
    renamedId = id;
    renamedValue = name;
    return true;
  }
}

class _FakeUpdateService extends UpdateService {
  UpdateCheckResult checkResult = const UpdateCheckResult.error('network down');
  Completer<void>? downloadGate;

  @override
  Future<UpdateCheckResult> checkForUpdate({
    required AppInfo appInfo,
    bool preferMirrors = true,
    String? lastGoodMirrorKey,
    void Function(String mirrorKey)? onGoodMirror,
  }) async =>
      checkResult;

  @override
  Future<DownloadOutcome> downloadAsset({
    required UpdateRelease release,
    required UpdateAsset asset,
    required String destinationDir,
    required bool Function() isCancelled,
    required void Function(DownloadProgress progress) onProgress,
    void Function()? onVerifying,
    bool preferMirrors = true,
    String? lastGoodMirrorKey,
    void Function(String mirrorKey)? onGoodMirror,
  }) async {
    onProgress(DownloadProgress(
      received: 7 * 1024 * 1024,
      total: 14 * 1024 * 1024,
      bytesPerSecond: 2 * 1024 * 1024,
      currentUrl: 'https://gh-proxy.org/x.zip',
      attemptIndex: 1,
      attemptCount: 8,
    ));
    if (downloadGate != null) await downloadGate!.future;
    if (isCancelled()) throw const DownloadCancelledException();
    final path = '${Directory.systemTemp.path}/sqtaks_v007_${DateTime.now().microsecondsSinceEpoch}.zip';
    File(path).writeAsStringSync('x');
    return DownloadOutcome(
      filePath: path,
      asset: asset,
      verified: true,
      verifiedSha256: asset.sha256Hex,
      mirrorKey: 'https://gh-proxy.org/',
      usedUrl: 'https://gh-proxy.org/x.zip',
    );
  }
}

UpdateRelease _release(String version) => UpdateRelease(
      version: AppVersion.tryParse(version)!,
      tagName: 'v$version',
      title: '神奇日程管理 v$version',
      notes: '## 神奇日程管理 v$version\n- 新增测试更新内容\n- 修复后台同步刷新打断操作',
      releasePageUrl: 'https://github.com/shileiye/SQTaks/releases/tag/v$version',
      publishedAt: DateTime.utc(2026, 12, 30, 2),
      assets: [
        UpdateAsset(
          name: 'SQTaks-v$version-windows-x64.zip',
          url: 'https://github.com/shileiye/SQTaks/releases/download/v$version/SQTaks-v$version-windows-x64.zip',
          size: 14 * 1024 * 1024,
          sha256Hex: 'a' * 64,
        ),
      ],
    );

UpdateCheckResult _availableCheck(String version) {
  final release = _release(version);
  return UpdateCheckResult(
    ok: true,
    hasUpdate: true,
    release: release,
    asset: release.assets.first,
    installSupported: true,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('magic_v007_widget_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
  });

  final localBook = <String, Object?>{
    'id': 'local_default',
    'name': '本地通讯录',
    'alias': null,
    'color_hex': '#2563EB',
    'kind': 'local',
    'enabled': 1,
  };
  final extraBook = <String, Object?>{
    'id': 'local_extra',
    'name': '我的家人',
    'alias': null,
    'color_hex': '#C2790A',
    'kind': 'local',
    'enabled': 1,
  };
  final teamBook = <String, Object?>{
    'id': 'card_team',
    'name': 'Team Contacts',
    'alias': '团队通讯录',
    'color_hex': '#7C3AED',
    'kind': 'carddav',
    'account_id': 'acc1',
    'read_only': 1,
    'enabled': 1,
  };
  final workBook = <String, Object?>{
    'id': 'card_work',
    'name': 'Work Contacts',
    'alias': null,
    'color_hex': '#16806A',
    'kind': 'carddav',
    'account_id': 'acc1',
    'read_only': 0,
    'enabled': 1,
  };
  final disabledBook = <String, Object?>{
    'id': 'card_old',
    'name': '旧团队通讯录',
    'alias': null,
    'color_hex': '#0E7490',
    'kind': 'carddav',
    'account_id': 'acc1',
    'read_only': 0,
    'enabled': 0,
  };

  testWidgets('联系人：标签最多展示 2 个 + +N 弹层，禁用通讯录与其孤立联系人不显示', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final many = Contact.create(displayName: '多通讯录联系人')
        .copyWith(bookIds: const ['local_default', 'local_extra', 'card_team', 'card_work', 'card_old']);
    final hidden = Contact.create(displayName: '仅属禁用通讯录').copyWith(bookIds: const ['card_old']);
    final mixed = Contact.create(displayName: '跨启用禁用联系人')
        .copyWith(bookIds: const ['local_default', 'card_old']);
    final fakeActions = <String, dynamic>{};
    await tester.pumpWidget(ProviderScope(
      overrides: [
        contactsProvider.overrideWith((ref) async => [many, hidden, mixed]),
        addressBooksProvider.overrideWith((ref) async => [
              localBook,
              extraBook,
              teamBook,
              workBook,
              disabledBook,
            ]),
        syncAccountsProvider.overrideWith((ref) async => const []),
        contactActionsProvider.overrideWith((ref) => _FakeContactActions(ref)),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const Scaffold(body: ContactsView()),
      ),
    ));
    await tester.pump();
    // 禁用通讯录中的孤立联系人不显示；跨启用/禁用的联系人仍显示
    expect(find.text('仅属禁用通讯录'), findsNothing);
    expect(find.text('跨启用禁用联系人'), findsOneWidget);
    expect(find.text('多通讯录联系人'), findsWidgets);
    // 标签最多 2 个 + +2（4 个可见通讯录；已禁用的 1 个不计入 +N）
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('旧团队通讯录'), findsNothing);
    // 点击 +N 弹出完整通讯录列表
    await tester.tap(find.byKey(Key('book-overflow-${many.uid}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('contact-books-popup')), findsOneWidget);
    expect(find.text('所属通讯录（4）'), findsOneWidget);
    expect(find.text('管理通讯录 →'), findsOneWidget);
    expect(fakeActions, isEmpty);
    await tester.tap(find.byKey(const Key('contact-books-popup-manage')));
    await tester.pumpAndSettle();
    expect(find.text('通讯录管理'), findsOneWidget);
  });

  testWidgets('联系人：多选批量操作栏包含删除并弹出危险确认框', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final contact = Contact.create(displayName: '待删除联系人')
        .copyWith(bookIds: const ['local_default', 'card_work']);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        contactsProvider.overrideWith((ref) async => [contact]),
        addressBooksProvider.overrideWith((ref) async => [localBook, extraBook, workBook]),
        syncAccountsProvider.overrideWith((ref) async => const []),
        contactActionsProvider.overrideWith((ref) => _FakeContactActions(ref)),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const Scaffold(body: ContactsView()),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const Key('contacts-batch-mode')));
    await tester.pump();
    expect(find.byKey(const Key('contacts-batch-delete')), findsOneWidget);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    expect(find.text('已选 1 人'), findsOneWidget);
    await tester.tap(find.byKey(const Key('contacts-batch-delete')));
    await tester.pumpAndSettle();
    expect(find.text('删除所选 1 位联系人？'), findsOneWidget);
    expect(find.textContaining('CardDAV'), findsWidgets);
    expect(find.text('此操作不可恢复，请确认后继续。'), findsOneWidget);
    expect(find.byKey(const Key('batch-delete-confirm')), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('batch-delete-confirm')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('联系人编辑：选择所属通讯录、全选仅作用于可写项、只读项不列出但保留', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fakeRef = <String, dynamic>{};
    late _FakeContactActions fakeActions;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        addressBooksProvider.overrideWith((ref) async => [
              localBook,
              extraBook,
              teamBook,
              workBook,
              disabledBook,
              {
                'id': 'system_default',
                'name': '系统通讯录',
                'kind': 'system',
                'color_hex': '#16806A',
                'enabled': 1,
              },
            ]),
        contactActionsProvider.overrideWith((ref) {
          fakeActions = _FakeContactActions(ref);
          return fakeActions;
        }),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showContactEditorDialog(ctx),
                child: const Text('打开新建'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开新建'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('contact-books-section')), findsOneWidget);
    // 只读 / 禁用 / 系统通讯录不出现在可选项中
    expect(find.text('Team Contacts'), findsNothing);
    expect(find.text('旧团队通讯录'), findsNothing);
    expect(find.text('系统通讯录'), findsNothing);
    expect(find.text('我的家人'), findsOneWidget);
    expect(find.text('Work Contacts'), findsOneWidget);
    // 新建默认勾选本地通讯录
    final boxes = tester.widgetList<Checkbox>(find.byType(Checkbox)).toList();
    expect(boxes.where((b) => b.value == true).length, 1);
    expect(find.text('全选'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('contact-books-select-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('contact-books-select-all')));
    await tester.pump();
    expect(find.text('取消全选'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '新联系人甲');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(fakeActions.savedContact?.displayName, '新联系人甲');
    expect(fakeActions.savedBooks, {'local_default', 'local_extra', 'card_work'});
    expect(fakeRef, isEmpty);
    expect(find.text('打开新建'), findsOneWidget);
    expect(find.byKey(const Key('contact-books-section')), findsNothing);
  });

  testWidgets('编辑联系人：已有只读通讯录归属不被列出但保留并提示', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final existing = Contact.create(displayName: '已有联系人')
        .copyWith(id: 9, bookIds: const ['local_default', 'card_team', 'card_old']);
    late _FakeContactActions fakeActions;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        addressBooksProvider.overrideWith((ref) async => [localBook, extraBook, teamBook, workBook, disabledBook]),
        contactActionsProvider.overrideWith((ref) {
          fakeActions = _FakeContactActions(ref);
          return fakeActions;
        }),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showContactEditorDialog(ctx, contact: existing),
                child: const Text('编辑'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已关联 2 个只读/系统通讯录'), findsOneWidget);
    expect(find.text('Team Contacts'), findsNothing);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(fakeActions.savedBooks, {'local_default'});
  });

  testWidgets('通讯录管理：长按拖动列表、本地通讯录可改可删、默认不可删、远程可设别名', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late _FakeAddressBookActions fakeActions;
    final contact = Contact.create(displayName: '成员').copyWith(bookIds: const ['local_extra']);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        contactsProvider.overrideWith((ref) async => [contact]),
        addressBooksProvider.overrideWith((ref) async => [localBook, extraBook, teamBook, disabledBook]),
        syncAccountsProvider.overrideWith((ref) async => const []),
        addressBookActionsProvider.overrideWith((ref) {
          fakeActions = _FakeAddressBookActions(ref);
          return fakeActions;
        }),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const Scaffold(body: ContactsView()),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const Key('contacts-manage-books')));
    await tester.pumpAndSettle();
    expect(find.text('通讯录管理'), findsOneWidget);
    expect(find.byKey(const Key('address-books-reorder')), findsOneWidget);
    // 禁用通讯录不在管理弹窗中显示
    expect(find.text('旧团队通讯录'), findsNothing);
    // 默认本地通讯录可重命名但不可删除；新建的本地通讯录可重命名与删除
    expect(find.byKey(const Key('book-rename-local_default')), findsOneWidget);
    expect(find.byKey(const Key('book-delete-local_default')), findsNothing);
    expect(find.byKey(const Key('book-rename-local_extra')), findsOneWidget);
    expect(find.byKey(const Key('book-delete-local_extra')), findsOneWidget);
    expect(find.byKey(const Key('book-alias-card_team')), findsOneWidget);
    expect(find.text('原名：Team Contacts'), findsOneWidget);

    // 拖动排序：将「我的家人」(索引 1) 拖到最前
    final list = tester.widget<ReorderableListView>(find.byKey(const Key('address-books-reorder')));
    list.onReorderItem!(1, 0);
    await tester.pump();
    expect(fakeActions.reordered, ['local_extra', 'local_default', 'card_team']);

    // 打开新建本地通讯录弹窗
    await tester.tap(find.byKey(const Key('new-local-book')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('new-book-name')), findsOneWidget);
    expect(find.text('新建本地通讯录'), findsWidgets);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    // 删除本地通讯录二次确认
    await tester.tap(find.byKey(const Key('book-delete-local_extra')));
    await tester.pumpAndSettle();
    expect(find.text('删除通讯录「我的家人」？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('book-delete-confirm')));
    await tester.pumpAndSettle();
    expect(fakeActions.deleted, ['local_extra']);
  });

  testWidgets('同步中心：远程通讯录开关、同步源改名，且同步/设置页顶栏无日期与搜索控件', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late _FakeAddressBookActions fakeBooks;
    late _FakeSyncAccountActions fakeAccounts;
    final account = <String, Object?>{
      'id': 'acc1',
      'protocol': 'carddav',
      'provider': 'synology',
      'display_name': '群晖 Contacts（旧）',
      'base_url': 'https://nas.example.com/carddav/u/',
      'enabled': 1,
      'last_sync_at': null,
      'last_error': null,
    };
    final books = <Map<String, Object?>>[
      localBook,
      {
        ...workBook,
        'last_synced_at': DateTime(2026, 12, 25, 10, 30).millisecondsSinceEpoch,
      },
      {
        ...disabledBook,
        'read_only': 1,
      },
    ];
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appViewProvider.overrideWith((ref) => AppView.sync),
        settingsProvider.overrideWith(_FakeSettings.new),
        weekStartProvider.overrideWith((ref) async => 1),
        calendarsProvider.overrideWith((ref) async => const []),
        itemsProvider.overrideWith((ref) async => const []),
        contactsProvider.overrideWith((ref) async => const []),
        syncAccountsProvider.overrideWith((ref) async => [account]),
        addressBooksProvider.overrideWith((ref) async => books),
        addressBookActionsProvider.overrideWith((ref) {
          fakeBooks = _FakeAddressBookActions(ref);
          return fakeBooks;
        }),
        syncAccountActionsProvider.overrideWith((ref) {
          fakeAccounts = _FakeSyncAccountActions(ref);
          return fakeAccounts;
        }),
      ],
      child: const MagicScheduleApp(),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.takeException(), isNull);
    // 顶栏不显示日期切换与搜索日程控件
    expect(find.text('搜索日程或任务'), findsNothing);
    expect(find.text('今天'), findsNothing);
    // v0.0.9：新增卡片后需滚动到同步源卡片
    await tester.scrollUntilVisible(
      find.text('同步的通讯录 (1/2)'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    // 远程通讯录开关与状态
    expect(find.text('同步的通讯录 (1/2)'), findsOneWidget);
    expect(find.byKey(const Key('sync-book-row-card_work')), findsOneWidget);
    expect(find.byKey(const Key('sync-book-row-card_old')), findsOneWidget);
    expect(find.text('已停用 · 不同步、不显示'), findsOneWidget);
    expect(tester.widget<Switch>(find.byKey(const Key('book-toggle-card_old'))).value, isFalse);
    expect(tester.widget<Switch>(find.byKey(const Key('book-toggle-card_work'))).value, isTrue);

    // 关闭「我的联系人」开关（不触发网络同步）
    await tester.tap(find.byKey(const Key('book-toggle-card_work')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(fakeBooks.enabled['card_work'], isFalse);
    expect(find.textContaining('已停用「Work Contacts」'), findsOneWidget);

    // 重命名同步源：先滚回同步源卡片头部
    await tester.scrollUntilVisible(
      find.byKey(const Key('rename-account-acc1')),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('rename-account-acc1')));
    await tester.pumpAndSettle();
    expect(find.text('编辑同步源名称'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('rename-account-field')), '家庭通讯录');
    await tester.tap(find.byKey(const Key('rename-account-save')));
    await tester.pumpAndSettle();
    expect(fakeAccounts.renamedId, 'acc1');
    expect(fakeAccounts.renamedValue, '家庭通讯录');

    // 设置页顶栏同样无日期与搜索控件
    final container = ProviderScope.containerOf(tester.element(find.byType(MagicScheduleApp)));
    container.read(appViewProvider.notifier).state = AppView.settings;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('外观主题'), findsOneWidget);
    expect(find.text('搜索日程或任务'), findsNothing);
    expect(find.text('今天'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('主界面：无左下角同步提示，发现新版本时版本号后出现升级图标并可打开更新弹窗', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fakeService = _FakeUpdateService();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        weekStartProvider.overrideWith((ref) async => 1),
        calendarsProvider.overrideWith((ref) async => const []),
        itemsProvider.overrideWith((ref) async => const []),
        contactsProvider.overrideWith((ref) async => const []),
        syncAccountsProvider.overrideWith((ref) async => const []),
        addressBooksProvider.overrideWith((ref) async => const []),
        appInfoProvider.overrideWith((ref) async => const AppInfo(
            version: '0.0.7', buildNumber: '7', platform: UpdatePlatform.windows)),
        updateServiceProvider.overrideWithValue(fakeService),
        updateExitAppProvider.overrideWithValue(() async {}),
      ],
      child: const MagicScheduleApp(),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.takeException(), isNull);
    // 左下角不再显示同步成功提示
    expect(find.textContaining('上次成功同步'), findsNothing);
    expect(find.textContaining('同步就绪'), findsNothing);
    expect(find.text('v0.0.7'), findsOneWidget);
    // 未发现新版本时不显示升级图标
    expect(find.byKey(const Key('sidebar-update-button')), findsNothing);

    // 发现新版本后显示升级图标
    fakeService.checkResult = _availableCheck('0.0.8');
    final container = ProviderScope.containerOf(tester.element(find.byType(MagicScheduleApp)));
    await container.read(updateControllerProvider.notifier).checkForUpdate();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.byKey(const Key('sidebar-update-button')), findsOneWidget);

    // 点击升级图标打开更新弹窗，展示更新内容与下载按钮
    await tester.tap(find.byKey(const Key('sidebar-update-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('update-dialog')), findsOneWidget);
    expect(find.text('发现新版本 v0.0.8'), findsWidgets);
    expect(find.textContaining('新增测试更新内容'), findsOneWidget);
    expect(find.byKey(const Key('update-dialog-download-button')), findsOneWidget);
    expect(find.byKey(const Key('update-dialog-later')), findsOneWidget);

    // 下载中展示进度与取消，关闭弹窗不改变状态
    fakeService.downloadGate = Completer<void>();
    await tester.tap(find.byKey(const Key('update-dialog-download-button')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('正在下载 v0.0.8…'), findsWidgets);
    expect(find.textContaining('50%'), findsOneWidget);
    expect(find.textContaining('gh-proxy.org'), findsOneWidget);
    expect(find.byKey(const Key('update-dialog-cancel-button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('update-dialog-cancel-button')));
    await tester.pump();
    fakeService.downloadGate!.complete();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.textContaining('已取消下载'), findsOneWidget);

    // 稍后提醒关闭弹窗，升级图标仍在（有可用更新）
    await tester.tap(find.byKey(const Key('update-dialog-later')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('update-dialog')), findsNothing);
    expect(find.byKey(const Key('sidebar-update-button')), findsOneWidget);
  });

  testWidgets('主界面：已是最新版本时不显示升级图标', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fakeService = _FakeUpdateService();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        weekStartProvider.overrideWith((ref) async => 1),
        calendarsProvider.overrideWith((ref) async => const []),
        itemsProvider.overrideWith((ref) async => const []),
        contactsProvider.overrideWith((ref) async => const []),
        syncAccountsProvider.overrideWith((ref) async => const []),
        addressBooksProvider.overrideWith((ref) async => const []),
        appInfoProvider.overrideWith((ref) async => const AppInfo(
            version: '0.0.7', buildNumber: '7', platform: UpdatePlatform.windows)),
        updateServiceProvider.overrideWithValue(fakeService),
      ],
      child: const MagicScheduleApp(),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    fakeService.checkResult = UpdateCheckResult(
      ok: true,
      hasUpdate: false,
      release: _release('0.0.7'),
      installSupported: true,
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(MagicScheduleApp)));
    await container.read(updateControllerProvider.notifier).checkForUpdate();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.byKey(const Key('sidebar-update-button')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
