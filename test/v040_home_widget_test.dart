import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/features/home/home_page.dart';

class _StaticSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => const {};
}

ScheduleItem _item({
  required ItemKind kind,
  required String title,
  String calendarId = 'local_work',
  DateTime? start,
  DateTime? due,
  bool allDay = false,
  int priority = 0,
  bool done = false,
}) =>
    ScheduleItem(
      uid: 'uid-$title',
      kind: kind,
      title: title,
      calendarId: calendarId,
      startAt: start?.toUtc(),
      endAt: start?.add(const Duration(hours: 1)).toUtc(),
      dueAt: due?.toUtc(),
      allDay: allDay,
      priority: priority,
      status: done ? ItemStatus.done : ItemStatus.todo,
      createdAt: DateTime.now().toUtc(),
      updatedAt: DateTime.now().toUtc(),
    );

Widget _wrap({required List<ScheduleItem> items}) => ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_StaticSettings.new),
        cacheStatsProvider.overrideWith((ref) async => const {
              'events': 42,
              'tasks': 8,
              'contacts': 748, // 大数值：验证窄屏 FittedBox 不折行不溢出
              'conflicts': 2,
            }),
        itemsProvider.overrideWith((ref) async => items),
        calendarsProvider.overrideWith((ref) async => const [
              {'id': 'local_work', 'kind': 'event', 'sync_enabled': 1, 'visible': 1, 'name': '我的日程', 'color_hex': '#2E7D6B'},
            ]),
        contactsProvider.overrideWith((ref) async => const []),
        syncAccountsProvider.overrideWith((ref) async => const []),
        pendingConflictsProvider.overrideWith((ref) async => const []),
      ],
      child: const MaterialApp(
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: [Locale('zh', 'CN')],
        locale: Locale('zh', 'CN'),
        home: Scaffold(body: HomePage()),
      ),
    );

void main() {
  testWidgets('首页：同步卡 / 概览 / 裁决入口 / 最近日程 / 最近任务 全部渲染', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340); // 390x844 @3x
    tester.view.devicePixelRatio = 3.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final items = [
      _item(kind: ItemKind.event, title: '今日评审', start: today.add(const Duration(hours: 10))),
      _item(kind: ItemKind.event, title: '今日全天事项', start: today, allDay: true),
      _item(kind: ItemKind.event, title: '明日例会', start: today.add(const Duration(days: 1, hours: 9))),
      _item(kind: ItemKind.task, title: '写周报', due: today.add(const Duration(hours: 18)), priority: 3),
      _item(kind: ItemKind.task, title: '已过期任务', due: today.subtract(const Duration(days: 2)), priority: 2),
      _item(kind: ItemKind.task, title: '无日期任务'),
      _item(kind: ItemKind.task, title: '已完成任务', done: true),
    ];

    await tester.pumpWidget(_wrap(items: items));
    await tester.pump(); // FutureProvider 首帧
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('首页'), findsOneWidget);
    expect(find.text('同步一切正常'), findsOneWidget);
    expect(find.text('42 项'), findsOneWidget);
    expect(find.text('2 条差异待裁决'), findsOneWidget);
    expect(find.text('今日评审'), findsOneWidget);
    expect(find.text('写周报'), findsOneWidget);
    expect(find.text('更多'), findsNWidgets(2));
    // 窄屏概览卡：纵向紧凑布局，无「点按…」截断副注
    expect(find.text('点按进入日程页'), findsNothing);
    expect(find.text('748 位'), findsOneWidget);
  });

  testWidgets('首页：空数据与移动端窄屏不崩', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_wrap(items: const []));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('42 项'), findsOneWidget);
    expect(find.text('今天没有日程'), findsOneWidget);
  });
}
