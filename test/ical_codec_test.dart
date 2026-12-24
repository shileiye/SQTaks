import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/utils/ical_codec.dart';

void main() {
  test('VEVENT/VTODO 往返序列化保留标题、时间、地点、提醒与重复规则', () {
    final start = DateTime.utc(2026, 12, 24, 7, 0);
    final end = DateTime.utc(2026, 12, 24, 8, 30);
    final items = [
      ScheduleItem.create(
        kind: ItemKind.event,
        title: 'Synology 同步评审, Part 1; 测试',
        description: '第一行\n第二行',
        location: '会议室 B',
        calendarId: 'local_work',
        startAt: start,
        endAt: end,
        rrule: 'FREQ=WEEKLY;INTERVAL=1;BYDAY=TH',
        alarmMinutes: const [15, 60],
      ),
      ScheduleItem.create(
        kind: ItemKind.task,
        title: '整理同步冲突日志',
        calendarId: 'tasks_work',
        startAt: start,
        dueAt: end,
        priority: 3,
        alarmMinutes: const [30],
      ),
    ];
    final ics = ICalCodec.encodeCalendar(items);
    expect(ics, contains('BEGIN:VCALENDAR'));
    expect(ics, contains('BEGIN:VEVENT'));
    expect(ics, contains('BEGIN:VTODO'));
    expect(ics, contains('DTSTART:20261224T070000Z'));
    expect(ics, contains('TRIGGER:-PT15M'));
    expect(ics, contains('RRULE:FREQ=WEEKLY;INTERVAL=1;BYDAY=TH'));

    final decoded = ICalCodec.decodeCalendar(ics);
    expect(decoded.length, 2);
    final ev = decoded.firstWhere((i) => i.kind == ItemKind.event);
    expect(ev.title, items[0].title);
    expect(ev.description, '第一行\n第二行');
    expect(ev.location, '会议室 B');
    expect(ev.startAt, start);
    expect(ev.endAt, end);
    expect(ev.alarmMinutes, [15, 60]);
    expect(ev.rrule, 'FREQ=WEEKLY;INTERVAL=1;BYDAY=TH');

    final task = decoded.firstWhere((i) => i.kind == ItemKind.task);
    expect(task.title, '整理同步冲突日志');
    expect(task.priority, 3);
    expect(task.dueAt, end);
  });

  test('支持 RFC5545 折行解析', () {
    const folded = 'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:fold-1\r\n'
        'SUMMARY:这是一个很长的日程标题\r\n 折行测试\r\n'
        'DTSTART:20261224T070000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
    final decoded = ICalCodec.decodeCalendar(folded);
    expect(decoded.length, 1);
    expect(decoded.first.title, contains('折行测试'));
  });

  test('全天事件使用 VALUE=DATE 编码', () {
    final item = ScheduleItem.create(
      kind: ItemKind.event,
      title: '阅读日',
      calendarId: 'local_reading',
      startAt: DateTime.utc(2026, 12, 27),
      endAt: DateTime.utc(2026, 12, 28),
      allDay: true,
      alarmMinutes: const [],
    );
    final ics = ICalCodec.encodeCalendar([item]);
    expect(ics, contains('DTSTART;VALUE=DATE:20261227'));
    expect(decodedAllDay(ics), isTrue);
  });
}

bool decodedAllDay(String ics) =>
    ICalCodec.decodeCalendar(ics).first.allDay;
