import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/utils/date_utils.dart';
import 'package:magic_schedule/core/utils/ical_codec.dart';

void main() {
  test('ScheduleItem.create 全天条目规范化为 UTC 日期 + 排他次日结束', () {
    final item = ScheduleItem.create(
      kind: ItemKind.event,
      title: '全天规范',
      calendarId: 'local_work',
      startAt: DateTime(2026, 12, 25, 15, 30),
      endAt: DateTime(2026, 12, 25, 16, 30),
      allDay: true,
    );
    expect(item.startAt, DateTime.utc(2026, 12, 25));
    expect(item.endAt, DateTime.utc(2026, 12, 26));
    expect(DateUtilsX.allDayDate(item.startAt!), DateTime(2026, 12, 25));
    expect(DateUtilsX.allDayEndExclusive(item), DateTime(2026, 12, 26));
  });

  test('iCal 全天日程解析与编码保持排他结束日期，多次往返不膨胀', () {
    const ics = 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:reading\r\n'
        'DTSTART;VALUE=DATE:20261226\r\nDTEND;VALUE=DATE:20261228\r\n'
        'SUMMARY:阅读日\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
    final first = ICalCodec.decodeCalendar(ics, fallbackCalendar: 'caldav_home');
    expect(first.length, 1);
    expect(first.single.allDay, isTrue);
    expect(first.single.startAt, DateTime.utc(2026, 12, 26));
    expect(first.single.endAt, DateTime.utc(2026, 12, 28));

    final encoded = ICalCodec.encodeCalendar(first);
    expect(encoded, contains('DTSTART;VALUE=DATE:20261226'));
    expect(encoded, contains('DTEND;VALUE=DATE:20261228'));
    final second = ICalCodec.decodeCalendar(encoded, fallbackCalendar: 'caldav_home');
    expect(second.single.endAt, DateTime.utc(2026, 12, 28));
    final third = ICalCodec.decodeCalendar(ICalCodec.encodeCalendar(second),
        fallbackCalendar: 'caldav_home');
    expect(third.single.startAt, DateTime.utc(2026, 12, 26));
    expect(third.single.endAt, DateTime.utc(2026, 12, 28));
  });

  test('群晖 TZID 本地时间解析为正确 UTC 时刻（18:00 Asia/Shanghai = 10:00Z）', () {
    const ics = 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:tz-event\r\n'
        'DTSTART;TZID=Asia/Shanghai:20261218T180000\r\n'
        'DTEND;TZID=Asia/Shanghai:20261218T190000\r\n'
        'SUMMARY:无标题\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
    final item = ICalCodec.decodeCalendar(ics, fallbackCalendar: 'caldav_home').single;
    expect(item.startAt, DateTime.utc(2026, 12, 18, 10));
    expect(item.endAt, DateTime.utc(2026, 12, 18, 11));
  });
}
