import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/app.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/features/calendar/calendar_view.dart';
import 'package:magic_schedule/features/calendars/calendar_lists_dialog.dart';
import 'package:magic_schedule/features/contacts/contacts_view.dart';
import 'package:magic_schedule/shared/widgets/adaptive_scaffold.dart';
import 'package:magic_schedule/shared/widgets/common.dart';

void main() {
  testWidgets('三套主题日间/夜间 Token 全部可构建且含 8 语义色', (tester) async {
    for (final id in ['clear_sky', 'warm_paper', 'nebula']) {
      for (final dark in [false, true]) {
        final theme = AppTheme.build(id, dark ? ThemeMode.dark : ThemeMode.light);
        final c = theme.extension<ScheduleColors>();
        expect(c, isNotNull);
        expect(c!.calendarColors.length, 5);
        expect(c.primary, isNot(equals(c.bg)));
        expect(c.text, isNot(equals(c.surface)));
      }
    }
  });

  testWidgets('日历周视图渲染星期与当日日程块', (tester) async {
    final item = ScheduleItem.create(
      kind: ItemKind.event,
      title: '神奇日程 UI 走查',
      calendarId: 'local_work',
      startAt: DateTime(2026, 12, 24, 9),
      endAt: DateTime(2026, 12, 24, 10),
    );
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build('clear_sky', ThemeMode.light),
      home: Scaffold(
        body: CalendarView(
          anchor: DateTime(2026, 12, 24),
          mode: 1,
          items: [item],
          weekStart: 1,
          compact: false,
          onDayTap: (_) {},
          onItemTap: (_) {},
          onToggleDone: (_) {},
          colorOf: (_) => Colors.blue,
        ),
      ),
    ));
    expect(find.text('神奇日程 UI 走查'), findsWidgets);
    expect(find.text('全天'), findsOneWidget);
    expect(find.text('08:00'), findsOneWidget);
  });

  testWidgets('空数据状态显示引导文案', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build('warm_paper', ThemeMode.light),
      home: const Scaffold(body: EmptyState(title: '今天还没有日程或任务')),
    ));
    expect(find.text('今天还没有日程或任务'), findsOneWidget);
  });

  testWidgets('应用启动后直接进入日历界面且无框架异常', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final today = DateTime.now();
    final sample = ScheduleItem.create(
      kind: ItemKind.event,
      title: '神奇日程 UI 走查',
      calendarId: 'local_work',
      startAt: DateTime(today.year, today.month, today.day, 15),
      endAt: DateTime(today.year, today.month, today.day, 16, 30),
    );

    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        itemsProvider.overrideWith((ref) async => [sample]),
        weekStartProvider.overrideWith((ref) async => 1),
        calendarsProvider.overrideWith((ref) async => [
              {
                'id': 'local_work',
                'name': '工作日程',
                'color_hex': '#2563EB',
                'kind': 'event',
                'source_type': 'local',
                'visible': 1,
              },
            ]),
      ],
      child: const MagicScheduleApp(),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(tester.takeException(), isNull);
    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('神奇日程'), findsOneWidget);
    expect(find.text('今日聚焦'), findsOneWidget);
    expect(find.text('全天'), findsOneWidget);
    expect(find.text('神奇日程 UI 走查'), findsWidgets);
  });
  testWidgets('搜索框连续输入不失焦', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(ProviderScope(
      overrides: [settingsProvider.overrideWith(_FakeSettings.new)],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const _SearchHost(),
      ),
    ));
    await tester.pump();

    final field = find.byType(TextField);
    expect(field, findsOneWidget);
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, 'a');
    await tester.pump();
    expect(FocusScope.of(tester.element(field)).hasFocus, isTrue);
    await tester.enterText(field, 'ab');
    await tester.pump();
    expect(find.text('ab'), findsOneWidget);
    expect(FocusScope.of(tester.element(field)).hasFocus, isTrue);
  });

  testWidgets('联系人视图展示列表、详情与生日/事件同步开关', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final contact = Contact.create(
      displayName: '林蔚',
      company: '神奇工作室',
      title: '产品经理',
      phones: const [ContactValue('13800138000', type: 'cell')],
      birthday: const ContactDate(year: 1992, month: 3, day: 18),
      events: const [ContactEvent(label: '相识纪念日', date: ContactDate(year: 2018, month: 9, day: 1))],
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        contactsProvider.overrideWith((ref) async => [contact]),
        syncAccountsProvider.overrideWith((ref) async => []),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const Scaffold(body: ContactsView()),
      ),
    ));
    await tester.pump();
    expect(find.text('林蔚'), findsWidgets);
    expect(find.text('生日同步到日程'), findsOneWidget);
    expect(find.text('事件同步到日程'), findsOneWidget);
    expect(find.textContaining('下次：'), findsOneWidget);
    expect(find.textContaining('相识纪念日'), findsOneWidget);
  });

  testWidgets('日历清单管理弹窗展示本地清单与最近同步时间', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        calendarsProvider.overrideWith((ref) async => [
              {
                'id': 'local_work',
                'name': '工作日程',
                'color_hex': '#2563EB',
                'kind': 'event',
                'source_type': 'local',
                'visible': 1,
              },
              {
                'id': 'caldav_a',
                'name': '群晖 · 家庭',
                'color_hex': '#16806A',
                'kind': 'event',
                'source_type': 'caldav',
                'source_account': 'acc1',
                'visible': 1,
                'last_synced_at': DateTime(2026, 12, 24, 19, 30).millisecondsSinceEpoch,
              },
            ]),
        syncAccountsProvider.overrideWith((ref) async => [
              {
                'id': 'acc1',
                'protocol': 'caldav',
                'display_name': '群晖测试',
                'last_sync_at': DateTime(2026, 12, 24, 19, 30).millisecondsSinceEpoch,
              },
            ]),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: Scaffold(
          body: Consumer(builder: (ctx, ref, _) {
            return TextButton(
              onPressed: () => showCalendarListsDialog(ctx, ref),
              child: const Text('打开清单管理'),
            );
          }),
        ),
      ),
    ));
    await tester.tap(find.text('打开清单管理'));
    await tester.pumpAndSettle();
    expect(find.text('日历清单管理'), findsOneWidget);
    expect(find.text('工作日程'), findsOneWidget);
    expect(find.text('群晖 · 家庭'), findsOneWidget);
    expect(find.textContaining('上次成功同步：今天 19:30'), findsOneWidget);
    expect(find.text('新建清单'), findsOneWidget);
  });

}

class _SearchHost extends StatefulWidget {
  const _SearchHost();
  @override
  State<_SearchHost> createState() => _SearchHostState();
}

class _SearchHostState extends State<_SearchHost> {
  String _query = '';
  @override
  Widget build(BuildContext context) => AdaptiveScaffold(
        view: AppView.calendar,
        onViewChanged: (_) {},
        onQuickAdd: () {},
        title: '日历',
        anchor: DateTime.now(),
        searchQuery: _query,
        onSearchChanged: (q) => setState(() => _query = q),
        child: const SizedBox.shrink(),
      );
}

class _FakeSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => const {
        'theme_id': 'clear_sky',
        'brightness': 'light',
        'week_start': '1',
      };
}
