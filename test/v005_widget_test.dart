import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/features/contacts/contacts_view.dart';
import 'package:magic_schedule/features/timeline/timeline_view.dart';

void main() {
  testWidgets('时间线：单条垂直轴可上下拖动查看过去/现在/将来与未排期任务', (tester) async {
    tester.view.physicalSize = const Size(1100, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final anchor = DateTime(2026, 12, 25, 12);
    ScheduleItem event(String title, int dayOffset) => ScheduleItem.create(
          kind: ItemKind.event,
          title: title,
          calendarId: 'local_work',
          startAt: DateTime(2026, 12, 25 + dayOffset, 10),
          endAt: DateTime(2026, 12, 25 + dayOffset, 11),
        );
    final past = event('过去日程', -1);
    final today = event('今日日程', 0);
    final future = event('将来日程', 3);
    final undated = ScheduleItem.create(
      kind: ItemKind.task, title: '未排期任务', calendarId: 'tasks_work');
    // 仅内容日时间线只渲染有内容的日期；补充前后若干天以便验证上下滚动
    final fillers = <ScheduleItem>[
      for (var i = 1; i <= 6; i++) event('过去安排 $i', -i - 1),
      for (var i = 1; i <= 6; i++) event('未来安排 $i', i + 4),
    ];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build('clear_sky', ThemeMode.light),
      home: Scaffold(
        body: TimelineView(
          anchor: anchor,
          items: [past, today, future, undated, ...fillers],
          onItemTap: (_) {},
          onToggleDone: (_) {},
          onScheduleTask: (_, __) {},
          colorOf: (_) => Colors.blue,
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('timeline-scroll')), findsOneWidget);
    expect(find.text('今日日程'), findsOneWidget);
    expect(find.text('未排期任务'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);

    final scroll = find.byKey(const Key('timeline-scroll'));
    Future<bool> scrollUntil(String text, double dy) async {
      for (var i = 0; i < 12; i++) {
        if (find.text(text).evaluate().isNotEmpty) return true;
        await tester.drag(scroll, Offset(0, dy));
        await tester.pumpAndSettle();
      }
      return find.text(text).evaluate().isNotEmpty;
    }

    // 向下滚动（手指上滑）查看将来
    await tester.drag(scroll, const Offset(0, -420));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('timeline-back-now')), findsOneWidget);
    expect(await scrollUntil('将来日程', -260), isTrue);
    // 远离今天后出现「回到现在」按钮，点击回到今天
    await tester.tap(find.byKey(const Key('timeline-back-now')));
    await tester.pumpAndSettle();
    expect(find.text('今日日程'), findsOneWidget);
    // 向上拖动查看过去
    expect(await scrollUntil('过去日程', 260), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('联系人：显示所属通讯录多标签，支持批量选择并同步到指定通讯录', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final contact = Contact.create(
      displayName: '张三',
      phones: const [ContactValue('13800138001', type: 'cell')],
    ).copyWith(bookIds: const ['local_default', 'card_team']);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        contactsProvider.overrideWith((ref) async => [contact]),
        syncAccountsProvider.overrideWith((ref) async => const []),
        addressBooksProvider.overrideWith((ref) async => [
              {
                'id': 'local_default',
                'name': '本地通讯录',
                'alias': null,
                'color_hex': '#2563EB',
                'kind': 'local',
                'enabled': 1,
              },
              {
                'id': 'card_team',
                'name': 'Team Contacts',
                'alias': '团队通讯录',
                'color_hex': '#7C3AED',
                'kind': 'carddav',
                'enabled': 1,
                'read_only': 0,
              },
            ]),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const Scaffold(body: ContactsView()),
      ),
    ));
    await tester.pump();
    // 列表和详情均展示通讯录标签（别名优先）
    expect(find.text('本地通讯录'), findsWidgets);
    expect(find.text('团队通讯录'), findsWidgets);
    expect(find.text('所属通讯录'), findsOneWidget);
    expect(find.text('同步到通讯录'), findsOneWidget);

    // 进入批量选择模式
    await tester.tap(find.byKey(const Key('contacts-batch-mode')));
    await tester.pump();
    expect(find.text('已选 0 人'), findsOneWidget);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    expect(find.text('已选 1 人'), findsOneWidget);
    await tester.tap(find.byKey(const Key('contacts-batch-sync')));
    await tester.pumpAndSettle();
    expect(find.text('批量同步到通讯录（1 位）'), findsOneWidget);
    expect(find.byKey(const Key('sync-books-confirm')), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('通讯录管理弹窗展示别名、原名称、类型与只读标记', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        contactsProvider.overrideWith((ref) async => const <Contact>[]),
        syncAccountsProvider.overrideWith((ref) async => const []),
        addressBooksProvider.overrideWith((ref) async => [
              {
                'id': 'local_default',
                'name': '本地通讯录',
                'alias': null,
                'color_hex': '#2563EB',
                'kind': 'local',
                'enabled': 1,
              },
              {
                'id': 'card_team',
                'name': 'Team Contacts',
                'alias': '团队通讯录',
                'color_hex': '#7C3AED',
                'kind': 'carddav',
                'enabled': 1,
                'read_only': 1,
                'last_synced_at': null,
              },
            ]),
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
    expect(find.text('团队通讯录'), findsWidgets);
    expect(find.text('原名：Team Contacts'), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);
  });
}
