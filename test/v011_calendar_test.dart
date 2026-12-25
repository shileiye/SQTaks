import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/features/calendar/calendar_view.dart';

ScheduleItem _event(String title, DateTime start, DateTime end) => ScheduleItem.create(
      kind: ItemKind.event,
      title: title,
      calendarId: 'local_work',
      startAt: start,
      endAt: end,
      alarmMinutes: const [],
    );

Widget _host(Widget child) => MaterialApp(
      theme: AppTheme.build('clear_sky', ThemeMode.light),
      home: Scaffold(body: child),
    );

void _setSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  group('v0.1.1 周视图 24 小时与跨天续接', () {
    testWidgets('显示 00:00-23:00 完整 24 小时，跨天事件按日切片首尾显示', (tester) async {
      _setSize(tester, const Size(1000, 900));
      final cross = _event('跨天发布', DateTime(2026, 6, 17, 23), DateTime(2026, 6, 18, 1));
      await tester.pumpWidget(_host(CalendarView(
        anchor: DateTime(2026, 6, 15),
        mode: 1,
        items: [cross],
        weekStart: 1,
        compact: false,
        onDayTap: (_) {},
        onItemTap: (_) {},
        onToggleDone: (_) {},
        colorOf: (_) => Colors.blue,
      )));
      await tester.pump();
      expect(tester.takeException(), isNull);
      // 24 小时时间刻度全部存在
      expect(find.text('00:00'), findsOneWidget);
      expect(find.text('08:00'), findsOneWidget);
      expect(find.text('23:00'), findsOneWidget);
      // 跨天事件在当天与次日各渲染一段
      expect(find.text('跨天发布'), findsNWidgets(2));
      expect(find.text('23:00 - 24:00'), findsOneWidget);
      expect(find.text('00:00 - 01:00'), findsOneWidget);
    });

    testWidgets('滚动到顶部继续下拉：切换到上一周（-7 天）', (tester) async {
      _setSize(tester, const Size(600, 600));
      final changes = <DateTime>[];
      await tester.pumpWidget(_host(CalendarView(
        anchor: DateTime(2026, 6, 15),
        mode: 1,
        items: const [],
        weekStart: 1,
        compact: true,
        onDayTap: (_) {},
        onItemTap: (_) {},
        onToggleDone: (_) {},
        colorOf: (_) => Colors.blue,
        onAnchorChanged: changes.add,
      )));
      await tester.pump();
      // 初始定位 08:00；先拖到顶部，再继续下拉越界
      await tester.drag(find.byKey(const Key('week-scroll')), const Offset(0, 520));
      await tester.pump();
      await tester.drag(find.byKey(const Key('week-scroll')), const Offset(0, 260));
      await tester.pumpAndSettle();
      expect(changes, isNotEmpty);
      expect(changes.last, DateTime(2026, 6, 8));
    });

    testWidgets('滚动到底部继续上滑：切换到下一周（+7 天）', (tester) async {
      _setSize(tester, const Size(600, 600));
      final changes = <DateTime>[];
      await tester.pumpWidget(_host(CalendarView(
        anchor: DateTime(2026, 6, 15),
        mode: 1,
        items: const [],
        weekStart: 1,
        compact: true,
        onDayTap: (_) {},
        onItemTap: (_) {},
        onToggleDone: (_) {},
        colorOf: (_) => Colors.blue,
        onAnchorChanged: changes.add,
      )));
      await tester.pump();
      await tester.drag(find.byKey(const Key('week-scroll')), const Offset(0, -1500));
      await tester.pump();
      await tester.drag(find.byKey(const Key('week-scroll')), const Offset(0, -260));
      await tester.pumpAndSettle();
      expect(changes, isNotEmpty);
      expect(changes.last, DateTime(2026, 6, 22));
    });
  });

  group('v0.1.1 月视图纵向无缝翻月', () {
    testWidgets('完整月份网格显示日程，上滑下月 / 下滑上月', (tester) async {
      _setSize(tester, const Size(420, 760));
      final changes = <DateTime>[];
      final event = _event('月度评审', DateTime(2026, 6, 10, 9), DateTime(2026, 6, 10, 10));
      await tester.pumpWidget(_host(CalendarView(
        anchor: DateTime(2026, 6, 15),
        mode: 2,
        items: [event],
        weekStart: 1,
        compact: false,
        onDayTap: (_) {},
        onItemTap: (_) {},
        onToggleDone: (_) {},
        colorOf: (_) => Colors.blue,
        onAnchorChanged: changes.add,
      )));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('月度评审'), findsWidgets);
      expect(find.text('一周'), findsNothing);
      expect(find.text('周一'), findsOneWidget);

      await tester.fling(
        find.byKey(const Key('month-pageview')),
        const Offset(0, -420),
        1200,
      );
      await tester.pumpAndSettle();
      expect(changes, isNotEmpty);
      expect(changes.last.year, 2026);
      expect(changes.last.month, 7);

      // 下滑回到上月
      await tester.fling(
        find.byKey(const Key('month-pageview')),
        const Offset(0, 420),
        1200,
      );
      await tester.pumpAndSettle();
      await tester.fling(
        find.byKey(const Key('month-pageview')),
        const Offset(0, 420),
        1200,
      );
      await tester.pumpAndSettle();
      expect(changes.last.month, 5);
    });

    testWidgets('360dp 窄屏月视图无溢出', (tester) async {
      _setSize(tester, const Size(360, 640));
      final items = [
        _event('早会', DateTime(2026, 6, 10, 9), DateTime(2026, 6, 10, 10)),
        _event('评审', DateTime(2026, 6, 10, 14), DateTime(2026, 6, 10, 15)),
        _event('复盘', DateTime(2026, 6, 10, 17), DateTime(2026, 6, 10, 18)),
        _event('全天团建', DateTime(2026, 6, 12), DateTime(2026, 6, 13)),
      ];
      await tester.pumpWidget(_host(CalendarView(
        anchor: DateTime(2026, 6, 15),
        mode: 2,
        items: items,
        weekStart: 1,
        compact: true,
        onDayTap: (_) {},
        onItemTap: (_) {},
        onToggleDone: (_) {},
        colorOf: (_) => Colors.blue,
      )));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('v0.1.1 年视图完整月份与上下切年', () {
    testWidgets('月份卡片完整展示 31 日，按周一至周日对齐且不裁切', (tester) async {
      _setSize(tester, const Size(360, 2200));
      final event = _event('年终总结', DateTime(2026, 12, 25, 9), DateTime(2026, 12, 25, 10));
      await tester.pumpWidget(_host(CalendarView(
        anchor: DateTime(2026, 12, 25),
        mode: 3,
        items: [event],
        weekStart: 7, // 年历固定按周一至周日排列，不受周起始日设置影响
        compact: true,
        onDayTap: (_) {},
        onItemTap: (_) {},
        onToggleDone: (_) {},
        colorOf: (_) => Colors.blue,
      )));
      await tester.pump();
      expect(tester.takeException(), isNull);
      // 12 月所有日期均渲染，31 日完整位于月份卡片内
      final card = tester.getRect(find.byKey(const ValueKey('year-month-card-12')));
      final day31 = tester.getRect(find.byKey(const ValueKey('year-day-12-31')));
      expect(card.contains(day31.center), isTrue);
      expect(day31.bottom, lessThanOrEqualTo(card.bottom + 0.1));
      expect(find.byKey(const ValueKey('year-day-12-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('year-day-2-28')), findsOneWidget);
      expect(find.byKey(const ValueKey('year-day-7-31')), findsOneWidget);

      // 2026-12-01 是周二：与 12-08 同列，且在 12-07（周一）右侧一列
      final dec1 = tester.getRect(find.byKey(const ValueKey('year-day-12-1')));
      final dec8 = tester.getRect(find.byKey(const ValueKey('year-day-12-8')));
      final dec7 = tester.getRect(find.byKey(const ValueKey('year-day-12-7')));
      expect(dec1.left, closeTo(dec8.left, 0.5));
      expect(dec1.left, greaterThan(dec7.left));
      // 星期表头存在
      expect(find.text('一'), findsWidgets);
      expect(find.text('日'), findsWidgets);
    });

    testWidgets('顶部继续下拉看去年、底部继续上滑看明年', (tester) async {
      _setSize(tester, const Size(360, 700));
      final changes = <DateTime>[];
      await tester.pumpWidget(_host(CalendarView(
        anchor: DateTime(2026, 12, 25),
        mode: 3,
        items: const [],
        weekStart: 1,
        compact: true,
        onDayTap: (_) {},
        onItemTap: (_) {},
        onToggleDone: (_) {},
        colorOf: (_) => Colors.blue,
        onAnchorChanged: changes.add,
      )));
      await tester.pump();
      // 顶部越界：去年
      await tester.drag(find.byKey(const Key('year-scroll')), const Offset(0, 260));
      await tester.pumpAndSettle();
      expect(changes, isNotEmpty);
      expect(changes.last.year, 2025);

      // 重新挂载，底部越界：明年
      final changes2 = <DateTime>[];
      await tester.pumpWidget(_host(CalendarView(
        key: const ValueKey('year2'),
        anchor: DateTime(2026, 12, 25),
        mode: 3,
        items: const [],
        weekStart: 1,
        compact: true,
        onDayTap: (_) {},
        onItemTap: (_) {},
        onToggleDone: (_) {},
        colorOf: (_) => Colors.blue,
        onAnchorChanged: changes2.add,
      )));
      await tester.pump();
      await tester.drag(find.byKey(const Key('year-scroll')), const Offset(0, -1600));
      await tester.pump();
      await tester.drag(find.byKey(const Key('year-scroll')), const Offset(0, -260));
      await tester.pumpAndSettle();
      expect(changes2, isNotEmpty);
      expect(changes2.last.year, 2027);
    });

    testWidgets('桌面宽屏年视图自动多列且无溢出', (tester) async {
      _setSize(tester, const Size(1280, 900));
      await tester.pumpWidget(_host(CalendarView(
        anchor: DateTime(2026, 12, 25),
        mode: 3,
        items: [
          _event('每日站会', DateTime.utc(2026, 1, 5, 1), DateTime.utc(2026, 1, 5, 1, 30)),
        ],
        weekStart: 1,
        compact: false,
        onDayTap: (_) {},
        onItemTap: (_) {},
        onToggleDone: (_) {},
        colorOf: (_) => Colors.blue,
      )));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('12 月'), findsOneWidget);
      final card = tester.getRect(find.byKey(const ValueKey('year-month-card-12')));
      final day31 = tester.getRect(find.byKey(const ValueKey('year-day-12-31')));
      expect(card.contains(day31.center), isTrue);
    });
  });
}
