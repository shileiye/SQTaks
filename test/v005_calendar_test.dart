import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/utils/date_utils.dart';
import 'package:magic_schedule/core/utils/ical_codec.dart';
import 'package:magic_schedule/features/calendar/calendar_view.dart';

void main() {
  ScheduleItem synoAllDay(String uid, DateTime start, DateTime endExclusive) => ScheduleItem(
        uid: uid,
        kind: ItemKind.event,
        title: uid,
        calendarId: 'caldav_test',
        startAt: start,
        endAt: endExclusive,
        allDay: true,
        createdAt: start,
        updatedAt: start,
      );

  test('群晖多日全天日程只覆盖实际日期，不再铺满整个未来日历（回归）', () {
    // 群晖 CalDAV：DTSTART;VALUE=DATE:20261226 DTEND;VALUE=DATE:20261228（排他结束）
    final item = synoAllDay('reading-day', DateTime.utc(2026, 12, 26), DateTime.utc(2026, 12, 28));
    bool shown(int y, int m, int d) => itemsOnDay([item], DateTime(y, m, d)).isNotEmpty;

    expect(shown(2026, 12, 25), isFalse);
    expect(shown(2026, 12, 26), isTrue, reason: '开始日应显示');
    expect(shown(2026, 12, 27), isTrue, reason: '第二天应显示');
    expect(shown(2026, 12, 28), isFalse, reason: 'DTEND 为排他日期，不应显示');
    for (final day in [
      DateTime(2026, 12, 29),
      DateTime(2026, 12, 31),
      DateTime(2027, 1, 1),
      DateTime(2027, 3, 15),
      DateTime(2027, 12, 26),
    ]) {
      expect(itemsOnDay([item], day), isEmpty, reason: '结束后的未来日期 ${day.year}-${day.month}-${day.day} 不应显示');
    }
  });

  test('群晖单日全天日程只显示当天', () {
    final item = synoAllDay('single', DateTime.utc(2026, 12, 18), DateTime.utc(2026, 12, 19));
    expect(itemsOnDay([item], DateTime(2026, 12, 18)).length, 1);
    expect(itemsOnDay([item], DateTime(2026, 12, 19)), isEmpty);
    expect(itemsOnDay([item], DateTime(2027, 6, 1)), isEmpty);
  });

  test('历史本地全天条目（本地 00:00~23:59 转 UTC）仍只显示单日', () {
    final item = ScheduleItem(
      uid: 'legacy-local-all-day',
      kind: ItemKind.event,
      title: '阅读日',
      calendarId: 'local_reading',
      startAt: DateTime(2026, 12, 25, 0, 0).toUtc(),
      endAt: DateTime(2026, 12, 25, 23, 59).toUtc(),
      allDay: true,
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 1),
    );
    expect(itemsOnDay([item], DateTime(2026, 12, 25)).length, 1);
    expect(itemsOnDay([item], DateTime(2026, 12, 26)), isEmpty);
    expect(itemsOnDay([item], DateTime(2027, 2, 1)), isEmpty);
  });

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
    expect(itemsOnDay([item], DateTime(2026, 12, 25)).length, 1);
    expect(itemsOnDay([item], DateTime(2026, 12, 26)), isEmpty);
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
    expect(itemsOnDay(first, DateTime(2026, 12, 26)).length, 1);
    expect(itemsOnDay(first, DateTime(2026, 12, 27)).length, 1);
    expect(itemsOnDay(first, DateTime(2026, 12, 28)), isEmpty);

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
