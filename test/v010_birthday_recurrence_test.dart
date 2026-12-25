import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/sync/contact_schedule_sync.dart';
import 'package:magic_schedule/core/sync/recurrence_expander.dart';
import 'package:magic_schedule/core/utils/rrule.dart';
import 'package:magic_schedule/features/timeline/timeline_view.dart';

ScheduleItem _birthday(String uid, String title, DateTime day) => ScheduleItem(
      uid: uid,
      kind: ItemKind.event,
      title: title,
      calendarId: ContactScheduleSync.birthdayCalendarId,
      startAt: DateTime.utc(day.year, day.month, day.day),
      endAt: DateTime.utc(day.year, day.month, day.day + 1),
      allDay: true,
      rrule: 'FREQ=YEARLY',
      createdAt: DateTime.utc(2024),
      updatedAt: DateTime.utc(2024),
    );

void main() {
  group('v0.1.0 年度重复规则：无漂移、不无限展开', () {
    test('普通年度生日 5/20 连续 5 年锚定不漂移', () {
      final list = RRule.parse('FREQ=YEARLY').occurrences(
        DateTime(2024, 5, 20),
        DateTime(2024, 1, 1),
        DateTime(2028, 12, 31),
      );
      expect(list.length, 5);
      expect(list.map((d) => '${d.year}-${d.month}-${d.day}').toList(), [
        '2024-5-20',
        '2025-5-20',
        '2026-5-20',
        '2027-5-20',
        '2028-5-20',
      ]);
    });

    test('1/31 年度重复只钳制到当月天数，不滚到 3 月', () {
      final list = RRule.parse('FREQ=YEARLY').occurrences(
        DateTime(2024, 1, 31),
        DateTime(2024, 1, 1),
        DateTime(2027, 12, 31),
      );
      expect(list.length, 4);
      expect(list.every((d) => d.month == 1 && d.day == 31), isTrue);
    });

    test('显式 BYMONTH=2;BYMONTHDAY=29 仅闰年发生', () {
      final list = RRule.parse('FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=29').occurrences(
        DateTime(2024, 2, 29),
        DateTime(2024, 1, 1),
        DateTime(2028, 12, 31),
      );
      expect(list.map((d) => d.year).toList(), [2024, 2028]);
      expect(list.every((d) => d.month == 2 && d.day == 29), isTrue);
    });

    test('超过 max 上限时截断，不产生无限循环', () {
      final list = RRule.parse('FREQ=DAILY').occurrences(
        DateTime(2024, 1, 1),
        DateTime(2024, 1, 1),
        DateTime(2100, 1, 1),
        max: 25,
      );
      expect(list.length, 25);
    });
  });

  group('派生生日事件的系统镜像与导入去重', () {
    test('系统日历 RRULE 按年月锚定，闰日不额外堆叠 3/1', () {
      final rule = ContactScheduleSync.systemCalendarRRule(const ContactDate(month: 2, day: 29));
      expect(rule, 'FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=29');
      final list = RRule.parse(rule).occurrences(
        DateTime(2024, 2, 29),
        DateTime(2024, 1, 1),
        DateTime(2028, 12, 31),
      );
      expect(list.length, 2);
      expect(list.every((d) => d.month == 2 && d.day == 29), isTrue);
    });

    test('派生指纹忽略 DTSTART 年份，可识别重复生日导入', () {
      final a = ContactScheduleSync.derivedFingerprint(
        '张三的生日',
        DateTime.utc(2024, 5, 20),
        rrule: 'FREQ=YEARLY',
      );
      final b = ContactScheduleSync.derivedFingerprint(
        '张三的生日 ',
        DateTime.utc(2026, 5, 20),
        rrule: 'FREQ=YEARLY;BYMONTH=5;BYMONTHDAY=20',
      );
      expect(a, isNotNull);
      expect(a, b);
      expect(
        ContactScheduleSync.derivedFingerprint('张三的生日', DateTime.utc(2026, 5, 20), allDay: false),
        isNull,
      );
      expect(
        ContactScheduleSync.derivedFingerprint('张三的生日', DateTime.utc(2026, 5, 20), rrule: 'FREQ=MONTHLY'),
        isNull,
      );
    });

    test('派生事件固定锚点，重复对账不改写 startAt', () {
      final contact = Contact.create(
        displayName: '李四',
        birthday: const ContactDate(month: 8, day: 12),
      );
      final first = ContactScheduleSync.desiredItems(contact);
      final second = ContactScheduleSync.desiredItems(contact);
      expect(first.length, 1);
      expect(ContactScheduleSync.isGeneratedUid(first.first.uid), isTrue);
      expect(first.first.startAt, DateTime.utc(ContactScheduleSync.anchorYear, 8, 12));
      expect(second.first.startAt, first.first.startAt);
      expect(second.first.uid, first.first.uid);
    });
  });

  group('统一展开器与时间线：生日按年生成且不重复堆叠', () {
    test('3 个生日在 3 年窗口内各生成 3 次，无重复堆叠', () {
      final anchor = DateTime(2026, 1, 1);
      final items = [
        _birthday('contact_bday_a', 'A的生日', DateTime.utc(2024, 5, 20)),
        _birthday('contact_bday_b', 'B的生日', DateTime.utc(2024, 7, 8)),
        _birthday('contact_bday_c', 'C的生日', DateTime.utc(2024, 12, 25)),
      ];
      final data = buildTimelineData(items, anchor, pastDays: 0, futureDays: 1095);
      final allDays = [...data.past, data.today, ...data.future];
      final flattened = allDays.expand((d) => d.items).toList();
      expect(flattened.length, 9);
      for (final uid in ['contact_bday_a', 'contact_bday_b', 'contact_bday_c']) {
        expect(flattened.where((i) => i.uid == uid).length, 3);
      }
      // 每天同一 uid 只出现一次
      for (final day in allDays) {
        final uids = day.items.map((i) => i.uid).toList();
        expect(uids.length, uids.toSet().length);
      }
    });

    test('同一 UID 完全重复导入时，(uid, 日期) 去重生效', () {
      final anchor = DateTime(2026, 6, 1);
      final base = _birthday('contact_bday_dup', '重复生日', DateTime.utc(2024, 5, 20));
      final data = buildTimelineData([base, base], anchor, pastDays: 0, futureDays: 365);
      final flattened = [...data.past, data.today, ...data.future].expand((d) => d.items).toList();
      expect(flattened.length, 1);
    });

    test('RecurrenceExpander 纯日历日差展开，全天条目排他结束日平移正确', () {
      final item = _birthday('contact_bday_span', '多日生日', DateTime.utc(2024, 5, 20))
          .copyWith(endAt: DateTime.utc(2024, 5, 22));
      final expanded = RecurrenceExpander.expand(
        [item],
        DateTime(2025, 5, 1),
        DateTime(2025, 5, 31),
      );
      expect(expanded.length, 1);
      expect(expanded.first.startAt, DateTime.utc(2025, 5, 20));
      expect(expanded.first.endAt, DateTime.utc(2025, 5, 22));
    });

    test('60 个生日条目在 3 年窗口内快速展开且条数有界', () {
      final anchor = DateTime(2026, 1, 1);
      final items = List.generate(
        60,
        (i) => _birthday(
          'contact_bday_$i',
          '生日 $i',
          DateTime.utc(2024, 1 + (i % 12), 1 + (i % 28)),
        ),
      );
      final sw = Stopwatch()..start();
      final data = buildTimelineData(items, anchor, pastDays: 0, futureDays: 1095);
      sw.stop();
      final count = [...data.past, data.today, ...data.future]
          .expand((d) => d.items)
          .length;
      expect(count, lessThanOrEqualTo(60 * 3));
      expect(count, greaterThan(0));
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
  });
}
