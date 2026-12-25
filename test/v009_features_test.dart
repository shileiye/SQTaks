import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/platform/system_account.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/features/calendar/calendar_view.dart';
import 'package:magic_schedule/features/sync_center/sync_center.dart';

class _FakeSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => const {
        'auto_update_check': '0',
        'update_prefer_mirrors': '1',
        'theme_id': 'clear_sky',
        'brightness': 'light',
        'week_start': '1',
        'close_to_tray': '1',
        'auto_sync_enabled': '1',
        'sync_mode': 'realtime',
        'sync_interval_minutes': '15',
        'system_account_contacts_enabled': '1',
        'system_account_calendar_enabled': '1',
        'system_account_import_other': '1',
      };
}

class _StubBridge implements SystemAccountBridge {
  _StubBridge({this.calendarName = '神奇日程'});
  String? calendarName;
  bool autoSync = true;
  int ensureCalls = 0;

  @override
  bool get isSupported => true;
  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {}

  @override
  Future<SystemAccountStatus> status() async => SystemAccountStatus(
        supported: true,
        accountExists: true,
        accountName: kSystemAccountName,
        calendarId: 1,
        calendarDisplayName: calendarName,
        contactsCount: 12,
        eventsCount: 5,
        contactsSyncable: true,
        calendarSyncable: true,
        autoSync: autoSync,
      );

  @override
  Future<SystemAccountStatus> ensureAccount({
    String accountName = kSystemAccountName,
    int periodSeconds = 0,
  }) async {
    ensureCalls++;
    calendarName = '神奇日程';
    autoSync = true;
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
    tempDir = Directory.systemTemp.createTempSync('magic_v009_feat_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await AppDatabase.instance.database;
  });

  group('日历展开性能优化正确性', () {
    final items = [
      ScheduleItem.create(
        kind: ItemKind.event,
        title: '每周例会',
        calendarId: 'local_work',
        startAt: DateTime.utc(2026, 12, 1, 2),
        endAt: DateTime.utc(2026, 12, 1, 3),
        rrule: 'FREQ=WEEKLY;BYDAY=TU',
        alarmMinutes: const [],
      ),
      ScheduleItem.create(
        kind: ItemKind.event,
        title: '三日闭关',
        calendarId: 'local_work',
        startAt: DateTime.utc(2026, 12, 24),
        endAt: DateTime.utc(2026, 12, 27),
        allDay: true,
        alarmMinutes: const [],
      ),
      ScheduleItem.create(
        kind: ItemKind.event,
        title: '普通日程',
        calendarId: 'local_work',
        startAt: DateTime.utc(2026, 12, 25, 1),
        endAt: DateTime.utc(2026, 12, 25, 2),
        alarmMinutes: const [],
      ),
    ];

    List<String> keys(List<ScheduleItem> list) =>
        list.map((e) => '${e.uid}@${e.effectiveStart?.millisecondsSinceEpoch}').toList()..sort();

    test('预展开后按天筛选与逐日 itemsOnDay 结果一致（周窗口）', () {
      final first = DateTime(2026, 12, 21);
      final last = DateTime(2026, 12, 27);
      final expanded = expandForDays(items, first, last);
      for (var d = 21; d <= 27; d++) {
        final day = DateTime(2026, 12, d);
        expect(keys(itemsOnDayFromExpanded(expanded, day)), keys(itemsOnDay(items, day)),
            reason: '2026-12-$d 结果应与逐日展开一致');
      }
      final tuesday = itemsOnDayFromExpanded(expanded, DateTime(2026, 12, 22));
      expect(tuesday.any((e) => e.title == '每周例会'), isTrue);
      final friday = itemsOnDayFromExpanded(expanded, DateTime(2026, 12, 25));
      expect(friday.any((e) => e.title == '三日闭关' && e.allDay), isTrue);
      expect(friday.any((e) => e.title == '普通日程'), isTrue);
    });

    test('跨年窗口一次预展开后与逐日计算一致', () {
      final expanded = expandForDays(items, DateTime(2026, 12, 28), DateTime(2027, 1, 5));
      for (final day in [DateTime(2026, 12, 29), DateTime(2027, 1, 1), DateTime(2027, 1, 5)]) {
        expect(keys(itemsOnDayFromExpanded(expanded, day)), keys(itemsOnDay(items, day)),
            reason: '$day 结果应一致');
      }
    });
  });

  testWidgets('日历年视图渲染重复日程与多日事件无异常', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final recurring = ScheduleItem.create(
      kind: ItemKind.event,
      title: '每日站会',
      calendarId: 'local_work',
      startAt: DateTime.utc(2026, 1, 5, 1),
      endAt: DateTime.utc(2026, 1, 5, 1, 30),
      rrule: 'FREQ=WEEKLY',
      alarmMinutes: const [],
    );
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build('clear_sky', ThemeMode.light),
      home: Scaffold(
        body: CalendarView(
          anchor: DateTime(2026, 12, 25),
          mode: 3,
          items: [recurring],
          weekStart: 1,
          compact: false,
          onDayTap: (_) {},
          onItemTap: (_) {},
          onToggleDone: (_) {},
          colorOf: (_) => const Color(0xFF2563EB),
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('12 月'), findsOneWidget);
  });

  testWidgets('同步中心：三方同步总线卡与后台自动同步卡渲染且无溢出', (tester) async {
    final original = SystemAccountBridge.instance;
    final stub = _StubBridge();
    SystemAccountBridge.instance = stub;
    addTearDown(() => SystemAccountBridge.instance = original);
    tester.view.physicalSize = const Size(360, 900);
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
                'enabled': 1,
              },
              {
                'id': 'cal1',
                'protocol': 'caldav',
                'provider': 'synology',
                'display_name': '群晖 Calendar',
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
    expect(find.byKey(const Key('sync-bus-card')), findsOneWidget);
    expect(find.text('三方同步总线'), findsOneWidget);
    expect(find.text('本应用'), findsOneWidget);
    expect(find.text('系统账号'), findsOneWidget);
    expect(find.text('远程服务'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const Key('background-sync-card')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    expect(find.byKey(const Key('background-sync-card')), findsOneWidget);
    expect(find.text('后台自动同步'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统账号诊断异常时显示修复提示，修复页可一键修复', (tester) async {
    final original = SystemAccountBridge.instance;
    final stub = _StubBridge(calendarName: null);
    SystemAccountBridge.instance = stub;
    addTearDown(() => SystemAccountBridge.instance = original);
    tester.view.physicalSize = const Size(360, 900);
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
                'enabled': 1,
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
    await tester.scrollUntilVisible(
      find.byKey(const Key('system-account-repair-banner')),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    expect(find.byKey(const Key('system-account-repair-banner')), findsOneWidget);
    expect(find.text('需修复'), findsOneWidget);

    await tester.tap(find.byKey(const Key('system-account-repair-banner-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('account-repair-page')), findsOneWidget);
    expect(find.byKey(const Key('account-repair-diagnostics')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('account-repair-run')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('account-repair-run')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(stub.ensureCalls, 1);
    expect(find.textContaining('已修复系统账号与日历'), findsOneWidget);
    // 返回同步中心后状态恢复为已接入并修复
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('已接入并修复'), findsOneWidget);
  });
}
