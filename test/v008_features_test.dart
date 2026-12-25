import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/address_book.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/core/update/update_controller.dart';
import 'package:magic_schedule/features/contacts/contacts_view.dart';
import 'package:magic_schedule/features/sync_center/sync_center.dart';
import 'package:magic_schedule/shared/widgets/adaptive_scaffold.dart';

import 'package:flutter/services.dart';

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

class _StubSystemAccountBridge implements SystemAccountBridge {
  @override
  bool get isSupported => true;
  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}
  @override
  Future<SystemAccountStatus> status() async => const SystemAccountStatus(
        supported: true,
        accountExists: true,
        accountName: kSystemAccountName,
        calendarId: 1,
        calendarDisplayName: '神奇日程',
        contactsCount: 12,
        eventsCount: 5,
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
  Future<Map<String, String>> pushContacts(List<Map<String, Object?>> contacts) async => const {};
  @override
  Future<List<SystemContactRow>> pullContacts() async => const [];
  @override
  Future<List<SystemContactRow>> pullOtherContacts() async => const [];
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

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v008_feat_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
  });

  test('新装数据库仅保留必要结构：无演示日程/联系人，仅内置日历与默认通讯录', () async {
    final appDb = AppDatabase.instance;
    expect(await appDb.getItems(), isEmpty);
    expect(await appDb.getContacts(), isEmpty);
    final cals = await appDb.getCalendars();
    expect(cals.map((c) => c['id']).toSet(), {'local_work', 'tasks_work', 'local_birthday'});
    expect((await appDb.getCalendar('local_work'))!['name'], '我的日程');
    expect((await appDb.getCalendar('tasks_work'))!['name'], '我的任务');
    expect((await appDb.getCalendar('local_birthday'))!['name'], '生日与纪念日');
    final books = await appDb.getAddressBooks();
    expect(books.map((b) => b['id']).toSet(),
        {AddressBook.localDefaultId, AddressBook.systemDefaultId});
    final settings = await appDb.allSettings();
    expect(settings.containsKey('seeded_demo'), isFalse);
    expect(settings['theme_id'], 'clear_sky');
  });

  test('v7 迁移清理可确认的演示数据，保留用户数据与仍在使用的演示日历', () async {
    final appDb = AppDatabase.instance;
    final db = await appDb.database;
    // 构造旧版遗留：演示日历 + 演示联系人 + 演示条目 + 用户条目（含用户自建在演示日历内的条目）
    await db.insert('calendars', {
      'id': 'local_personal',
      'name': '个人生活',
      'color_hex': '#16806A',
      'kind': 'event',
      'source_type': 'local',
      'visible': 1,
      'sync_enabled': 1,
    });
    await db.insert('calendars', {
      'id': 'local_reading',
      'name': '阅读清单',
      'color_hex': '#B45373',
      'kind': 'event',
      'source_type': 'local',
      'visible': 1,
      'sync_enabled': 1,
    });
    final demoContact = Contact.create(displayName: '林蔚').copyWith(uid: 'demo_contact_linwei');
    await appDb.saveContact(demoContact);
    final realContact = Contact.create(displayName: '真实用户联系人');
    await appDb.saveContact(realContact);

    Future<void> insertItem(ScheduleItem item) async {
      await db.insert('items', item.toMap());
      for (final m in item.alarmMinutes) {
        await db.insert('alarms', {'item_uid': item.uid, 'trigger_minutes': m});
      }
    }

    final demoItem = ScheduleItem.create(
      kind: ItemKind.event,
      title: '牙科复查',
      calendarId: 'local_personal',
      startAt: DateTime.utc(2026, 12, 1, 6),
      endAt: DateTime.utc(2026, 12, 1, 7),
    );
    final demoTask = ScheduleItem.create(
      kind: ItemKind.task,
      title: '整理同步冲突日志',
      calendarId: 'tasks_work',
      dueAt: DateTime.utc(2026, 12, 2, 9),
    );
    final userItem = ScheduleItem.create(
      kind: ItemKind.event,
      title: '我的重要会议',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 12, 3, 6),
      endAt: DateTime.utc(2026, 12, 3, 7),
    );
    final userItemInDemoCal = ScheduleItem.create(
      kind: ItemKind.event,
      title: '用户读书笔记',
      calendarId: 'local_reading',
      startAt: DateTime.utc(2026, 12, 4, 6),
      endAt: DateTime.utc(2026, 12, 4, 7),
    );
    await insertItem(demoItem);
    await insertItem(demoTask);
    await insertItem(userItem);
    await insertItem(userItemInDemoCal);
    await db.delete('settings', where: 'key = ?', whereArgs: ['seeded_demo']);
    await db.insert('settings', {'key': 'seeded_demo', 'value': '1'});

    await AppDatabase.migrateV7CleanDemoData(db);

    // 演示联系人与演示条目被清理
    final contacts = await appDb.getContacts();
    expect(contacts.map((c) => c.uid), [realContact.uid]);
    expect(await appDb.getItemByUid(demoItem.uid), isNull);
    expect(await appDb.getItemByUid(demoTask.uid), isNull);
    final alarms = await db.query('alarms', where: 'item_uid = ?', whereArgs: [demoItem.uid]);
    expect(alarms, isEmpty);
    // 用户数据保留
    expect((await appDb.getItemByUid(userItem.uid))?.title, '我的重要会议');
    expect((await appDb.getItemByUid(userItemInDemoCal.uid))?.title, '用户读书笔记');
    // 空演示日历被删；仍有用户条目的演示日历保留
    expect(await appDb.getCalendar('local_personal'), isNull);
    expect(await appDb.getCalendar('local_reading'), isNotNull);
    // 演示标记清除
    expect((await appDb.allSettings()).containsKey('seeded_demo'), isFalse);

    // 清理测试数据，避免影响后续用例
    await appDb.deleteItem(userItem.uid, hard: true);
    await appDb.deleteItem(userItemInDemoCal.uid, hard: true);
    await appDb.deleteCalendar('local_reading', deleteItems: false);
    await appDb.deleteContact(realContact.uid);
  });

  test('更新失败状态携带线路诊断信息（截断 ≤120 字符）', () {
    const st = UpdateState(
      phase: UpdatePhase.error,
      error: '无法连接 GitHub 或所有加速线路，请检查网络后重试',
      failedStage: UpdateFailureStage.check,
      attemptsCount: 6,
      attempts: [
        'github.cnxiaobai.com: SocketException: Connection refused',
        'gh-proxy.org: TimeoutException',
      ],
    );
    expect(st.diagnosticText, 'github.cnxiaobai.com: SocketException: Connection refused');
    final long = UpdateState(attempts: ['x' * 200]);
    expect(long.diagnosticText.length, 121);
    const empty = UpdateState();
    expect(empty.diagnosticText, '');
  });

  testWidgets('移动端日历显示日期导航条，可切换上一页/下一页/今天', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var prev = 0, next = 0, today = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        syncAccountsProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: AdaptiveScaffold(
          view: AppView.calendar,
          onViewChanged: (_) {},
          onQuickAdd: () {},
          title: '12月21日 – 12月27日',
          anchor: DateTime(2020, 1, 1),
          onPrev: () => prev++,
          onNext: () => next++,
          onToday: () => today++,
          onDatePicked: (_) {},
          child: const SizedBox.expand(),
        ),
      ),
    ));
    await tester.pump();
    expect(find.byKey(const Key('mobile-date-prev')), findsOneWidget);
    expect(find.byKey(const Key('mobile-date-next')), findsOneWidget);
    expect(find.text('12月21日 – 12月27日'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    await tester.tap(find.byKey(const Key('mobile-date-prev')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('mobile-date-next')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('mobile-date-today')));
    await tester.pump();
    expect(prev, 1);
    expect(next, 1);
    expect(today, 1);
  });

  testWidgets('移动端联系人页不显示日期导航控件；桌面端仅日历显示日期导航', (tester) async {
    // 移动端联系人
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        syncAccountsProvider.overrideWith((ref) async => const []),
        calendarsProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: AdaptiveScaffold(
          view: AppView.contacts,
          onViewChanged: (_) {},
          onQuickAdd: () {},
          title: '联系人',
          anchor: DateTime(2026, 12, 25),
          onPrev: () {},
          onNext: () {},
          onToday: () {},
          child: const SizedBox.expand(),
        ),
      ),
    ));
    await tester.pump();
    expect(find.byKey(const Key('mobile-date-prev')), findsNothing);
    expect(find.text('今天'), findsNothing);

    // 桌面端联系人
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        syncAccountsProvider.overrideWith((ref) async => const []),
        calendarsProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: AdaptiveScaffold(
          view: AppView.contacts,
          onViewChanged: (_) {},
          onQuickAdd: () {},
          title: '联系人',
          anchor: DateTime(2026, 12, 25),
          onPrev: () {},
          onNext: () {},
          onToday: () {},
          onSearchChanged: (_) {},
          child: const SizedBox.expand(),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('今天'), findsNothing);

    // 桌面端日历：显示「今天」日期导航
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        syncAccountsProvider.overrideWith((ref) async => const []),
        calendarsProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: AdaptiveScaffold(
          view: AppView.calendar,
          onViewChanged: (_) {},
          onQuickAdd: () {},
          title: '12月21日 – 12月27日',
          anchor: DateTime(2026, 12, 25),
          onPrev: () {},
          onNext: () {},
          onToday: () {},
          onSearchChanged: (_) {},
          calendarMode: 1,
          onCalendarModeChanged: (_) {},
          child: const SizedBox.expand(),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('今天'), findsOneWidget);
  });

  testWidgets('联系人页：通讯录筛选条可横向滚动（多标签不溢出）', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final books = <Map<String, Object?>>[
      for (final b in const [
        ['b1', '本地通讯录'],
        ['b2', '系统通讯录'],
        ['b3', '客户通讯录'],
        ['b4', '大学同学'],
        ['b5', '家人'],
        ['b6', '同事'],
        ['b7', '跑友'],
        ['b8', '读书会'],
      ])
        {
          'id': b[0],
          'name': b[1],
          'color_hex': '#2563EB',
          'kind': b[0] == 'b2' ? 'system' : 'local',
          'enabled': 1,
        },
    ];
    final contact = Contact.create(displayName: '陈晨').copyWith(
      bookIds: ['b1', 'b2', 'b3', 'b4', 'b5', 'b6', 'b7', 'b8'],
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        contactsProvider.overrideWith((ref) async => [contact]),
        addressBooksProvider.overrideWith((ref) async => books),
        syncAccountsProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const Scaffold(body: ContactsView()),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('contacts-book-filter-strip')), findsOneWidget);
    final scrollable = find.descendant(
      of: find.byKey(const Key('contacts-book-filter-strip')),
      matching: find.byType(Scrollable),
    );
    expect(scrollable, findsOneWidget);
    final state = tester.state<ScrollableState>(scrollable);
    expect(state.position.maxScrollExtent, greaterThan(0));
    await tester.drag(
      find.byKey(const Key('contacts-book-filter-strip')),
      const Offset(-120, 0),
    );
    await tester.pump();
    expect(state.position.pixels, greaterThan(0));
  });

  testWidgets('联系人详情：所属通讯录标签单行可横向滚动', (tester) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ids = ['b1', 'b2', 'b3', 'b4', 'b5', 'b6'];
    final books = <Map<String, Object?>>[
      for (final id in ids)
        {
          'id': id,
          'name': '通讯录$id',
          'color_hex': '#2563EB',
          'kind': 'local',
          'enabled': 1,
        },
    ];
    final contact = Contact.create(displayName: '陈晨').copyWith(bookIds: ids);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        addressBooksProvider.overrideWith((ref) async => books),
        contactsProvider.overrideWith((ref) async => [contact]),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: Scaffold(body: ContactDetailPanel(contact: contact)),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('contact-detail-books-strip')), findsOneWidget);
    expect(find.text('标签较多时可左右滑动查看全部'), findsOneWidget);
    final scrollable = find.descendant(
      of: find.byKey(const Key('contact-detail-books-strip')),
      matching: find.byType(Scrollable),
    );
    final state = tester.state<ScrollableState>(scrollable);
    expect(state.position.maxScrollExtent, greaterThan(0));
  });

  testWidgets('同步中心移动版（360 宽）：重排后无溢出，同步源操作收进更多菜单', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        syncAccountsProvider.overrideWith((ref) async => [
              {
                'id': 'acc1',
                'protocol': 'caldav',
                'provider': 'synology',
                'display_name': '群晖 Calendar',
                'base_url': 'https://n.iyun.org:50443/caldav/',
                'enabled': 1,
                'last_sync_at': null,
              },
              {
                'id': 'acc2',
                'protocol': 'carddav',
                'provider': 'synology',
                'display_name': '群晖 Contacts',
                'base_url': 'https://n.iyun.org:50443/carddav/t1/2e129a54-03c5-428c-acc0-81428e00bc42/',
                'enabled': 1,
                'last_sync_at': null,
                'last_error': 'HTTP 401 请检查账号密码（用于验证移动端错误文字换行省略）',
              },
            ]),
        addressBooksProvider.overrideWith((ref) async => [
              {
                'id': 'book1',
                'name': 'Team Contacts',
                'color_hex': '#2563EB',
                'kind': 'carddav',
                'account_id': 'acc2',
                'enabled': 1,
                'read_only': 1,
              },
              {
                'id': 'book2',
                'name': '客户通讯录',
                'color_hex': '#16806A',
                'kind': 'carddav',
                'account_id': 'acc2',
                'enabled': 1,
                'read_only': 0,
                'last_synced_at': DateTime.now().millisecondsSinceEpoch,
              },
            ]),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const Scaffold(body: SyncCenterView()),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    // v0.1.0：统一同步状态横幅常驻，同步策略卡片位置下移，需滚动到可见
    await tester.scrollUntilVisible(
      find.text('同步策略'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('同步策略'), findsOneWidget);
    // v0.0.9：新增三方同步总线/后台同步卡片后，同步源卡片位于下方，需滚动到可见
    await tester.scrollUntilVisible(
      find.byKey(const Key('account-more-acc1')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    expect(find.byKey(const Key('account-more-acc1')), findsOneWidget);
    expect(find.byKey(const Key('rename-account-acc1')), findsNothing);
    expect(find.byKey(const Key('book-toggle-book1')), findsOneWidget);
  });

  testWidgets('同步中心移动版：Android 系统账号卡片（已接入）正常渲染且无溢出', (tester) async {
    final original = SystemAccountBridge.instance;
    SystemAccountBridge.instance = _StubSystemAccountBridge();
    addTearDown(() => SystemAccountBridge.instance = original);
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        syncAccountsProvider.overrideWith((ref) async => [
              {
                'id': 'sys1',
                'protocol': 'native',
                'provider': 'native',
                'display_name': '系统账号 · 神奇日程',
                'base_url': '',
                'enabled': 1,
                'last_sync_at': DateTime.now().millisecondsSinceEpoch,
              },
            ]),
        addressBooksProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const Scaffold(body: SyncCenterView()),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('system-account-card')), findsOneWidget);
    expect(find.text('系统账号同步'), findsOneWidget);
    expect(find.text('已接入并修复'), findsOneWidget);
    expect(find.byKey(const Key('system-account-sync')), findsOneWidget);
    expect(find.byKey(const Key('system-account-remove')), findsOneWidget);
    expect(find.byKey(const Key('system-account-contacts-switch')), findsOneWidget);
    expect(find.byKey(const Key('system-account-calendar-switch')), findsOneWidget);
    expect(find.byKey(const Key('system-account-import-switch')), findsOneWidget);
    // 系统账号不重复出现在「已配置同步源」卡片列表中
    expect(find.byKey(const Key('account-card-sys1')), findsNothing);
  });
}
