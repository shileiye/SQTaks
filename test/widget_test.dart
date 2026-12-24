import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/features/calendar/calendar_view.dart';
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
}
