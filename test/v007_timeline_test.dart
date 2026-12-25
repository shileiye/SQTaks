import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/features/timeline/timeline_view.dart';

void main() {
  final anchor = DateTime(2026, 12, 25, 12);

  ScheduleItem ev(String title, DateTime start, {DateTime? end, bool allDay = false, String? rrule}) =>
      ScheduleItem.create(
        kind: ItemKind.event,
        title: title,
        calendarId: 'local_work',
        startAt: start,
        endAt: end,
        allDay: allDay,
        rrule: rrule,
      );

  test('时间线仅包含有内容日期：空白日期被跳过并记录间隔天数', () {
    final data = buildTimelineData([
      ev('三天前', DateTime(2026, 12, 22, 10), end: DateTime(2026, 12, 22, 11)),
      ev('今天', DateTime(2026, 12, 25, 9), end: DateTime(2026, 12, 25, 10)),
      ev('两天后', DateTime(2026, 12, 27, 9), end: DateTime(2026, 12, 27, 10)),
      ev('五天后', DateTime(2026, 12, 30, 9), end: DateTime(2026, 12, 30, 10)),
    ], anchor);

    expect(data.past.map((d) => d.day).toList(), [DateTime(2026, 12, 22)]);
    expect(data.future.map((d) => d.day).toList(), [DateTime(2026, 12, 27), DateTime(2026, 12, 30)]);
    expect(data.today.items.map((i) => i.title), ['今天']);
    // 间隔：22 → 25 为 3 天；25 → 27 为 2 天；27 → 30 为 3 天
    expect(data.today.gapBefore, 3);
    expect(data.past.single.gapBefore, 0);
    expect(data.future[0].gapBefore, 2);
    expect(data.future[1].gapBefore, 3);
    expect(data.contentDayCount, 4);
    // 不包含任何空白日期（例如 12/23、12/24、12/26）
    final allDays = [for (final d in data.past) d.day, data.today.day, for (final d in data.future) d.day];
    expect(allDays.contains(DateTime(2026, 12, 24)), isFalse);
    expect(allDays.contains(DateTime(2026, 12, 26)), isFalse);
  });

  test('今天恒显示：无任何内容时也保留今天节点，未排期任务归入今天', () {
    final data = buildTimelineData([
      ScheduleItem.create(kind: ItemKind.task, title: '未排期任务', calendarId: 'tasks_work'),
    ], anchor);
    expect(data.past, isEmpty);
    expect(data.future, isEmpty);
    expect(data.today.day, DateTime(2026, 12, 25));
    expect(data.today.items.map((i) => i.title), ['未排期任务']);
    expect(data.today.gapBefore, 0);
    expect(data.hasOtherContent, isFalse);

    final empty = buildTimelineData(const [], anchor);
    expect(empty.today.items, isEmpty);
    expect(empty.contentDayCount, 0);
    expect(empty.past, isEmpty);
    expect(empty.future, isEmpty);
  });

  test('重复日程按有内容的日期展开；多日全天日程覆盖每一天', () {
    final data = buildTimelineData([
      // 每 3 天一次，从 12/19 开始：19、22、25、28...
      ev('定期复盘', DateTime(2026, 12, 19, 10), end: DateTime(2026, 12, 19, 11), rrule: 'FREQ=DAILY;INTERVAL=3;COUNT=4'),
      // 12/26 ~ 12/27 两天的全天日程
      ev('短途旅行', DateTime(2026, 12, 26), end: DateTime(2026, 12, 28), allDay: true),
    ], anchor);

    expect(data.past.map((d) => d.day).toList(), [DateTime(2026, 12, 19), DateTime(2026, 12, 22)]);
    expect(data.future.map((d) => d.day).toList(), [
      DateTime(2026, 12, 26),
      DateTime(2026, 12, 27),
      DateTime(2026, 12, 28),
    ]);
    expect(data.future[0].items.map((i) => i.title), contains('短途旅行'));
    expect(data.future[1].items.map((i) => i.title), contains('短途旅行'));
    expect(data.future[1].items.map((i) => i.title), isNot(contains('定期复盘')));
    expect(data.future[2].items.map((i) => i.title), contains('定期复盘'));
  });

  testWidgets('时间线界面：只渲染内容日期并显示间隔提示，今天为空时仍显示', (tester) async {
    tester.view.physicalSize = const Size(1100, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build('clear_sky', ThemeMode.light),
      home: Scaffold(
        body: TimelineView(
          anchor: anchor,
          items: [
            ev('两天后日程', DateTime(2026, 12, 27, 10), end: DateTime(2026, 12, 27, 11)),
          ],
          onItemTap: (_) {},
          onToggleDone: (_) {},
          onScheduleTask: (_, __) {},
          colorOf: (_) => Colors.blue,
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('今天还没有安排'), findsOneWidget);
    expect(find.text('⋯ 间隔 2 天'), findsOneWidget);
    expect(find.text('两天后日程'), findsOneWidget);
    // 无内容的 12/26 不会出现日期标题
    expect(find.text('12月26日'), findsNothing);
    expect(find.textContaining('间隔 1 天'), findsNothing);
  });
}
