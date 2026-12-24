import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/sync/contact_schedule_sync.dart';
import 'package:magic_schedule/core/utils/rrule.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = Directory.systemTemp.createTempSync('magic_contact_sync_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    await AppDatabase.instance.database;
    await AppDatabase.instance.clearAllItems();
    await AppDatabase.instance.clearAllContacts();
  });

  test('生日与事件按开关生成每年全天事件，关闭/删除联系人后移除', () async {
    final now = DateTime.now();
    final contact = Contact.create(
      displayName: '林蔚',
      birthday: ContactDate(year: 1992, month: 10, day: 12),
      events: const [
        ContactEvent(label: '相识纪念日', date: ContactDate(year: 2018, month: 9, day: 1)),
      ],
    );
    await AppDatabase.instance.saveContact(contact, bumpVersion: false);
    await ContactScheduleSync.reconcile();

    var generated = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((i) => ContactScheduleSync.isGeneratedUid(i.uid))
        .toList();
    expect(generated.length, 2);
    final bday = generated.firstWhere((i) => i.uid == '${ContactScheduleSync.bdayPrefix}${contact.uid}');
    expect(bday.title, '林蔚的生日');
    expect(bday.calendarId, ContactScheduleSync.birthdayCalendarId);
    expect(bday.allDay, isTrue);
    expect(bday.rrule, 'FREQ=YEARLY');
    expect(bday.startAt!.month, 10);
    expect(bday.startAt!.day, 12);
    final evt = generated.firstWhere((i) => i.uid.startsWith('${ContactScheduleSync.eventPrefix}${contact.uid}'));
    expect(evt.title, '林蔚 · 相识纪念日');
    expect(evt.startAt!.month, 9);
    expect(evt.startAt!.day, 1);

    // 幂等：再次对账不产生新事件
    final again = await ContactScheduleSync.reconcile();
    expect(again, 0);

    // 关闭生日开关：仅移除生日事件，保留事件
    await AppDatabase.instance.saveContact(contact.copyWith(syncBirthday: false));
    await ContactScheduleSync.reconcile();
    generated = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((i) => ContactScheduleSync.isGeneratedUid(i.uid))
        .toList();
    expect(generated.length, 1);
    expect(generated.single.uid, startsWith(ContactScheduleSync.eventPrefix));

    // 关闭事件开关：事件也被移除
    final current = (await AppDatabase.instance.getContactByUid(contact.uid))!;
    await AppDatabase.instance.saveContact(current.copyWith(syncEvents: false));
    await ContactScheduleSync.reconcile();
    generated = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((i) => ContactScheduleSync.isGeneratedUid(i.uid))
        .toList();
    expect(generated, isEmpty);

    // 重新打开后恢复
    final cur2 = (await AppDatabase.instance.getContactByUid(contact.uid))!;
    await AppDatabase.instance.saveContact(cur2.copyWith(syncBirthday: true, syncEvents: true));
    await ContactScheduleSync.reconcile();
    generated = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((i) => ContactScheduleSync.isGeneratedUid(i.uid))
        .toList();
    expect(generated.length, 2);

    // 删除联系人：生成事件全部移除
    await AppDatabase.instance.deleteContact(contact.uid);
    await ContactScheduleSync.reconcile();
    generated = (await AppDatabase.instance.getItems(kind: ItemKind.event))
        .where((i) => ContactScheduleSync.isGeneratedUid(i.uid))
        .toList();
    expect(generated, isEmpty);
    expect(now.year, greaterThanOrEqualTo(2026));
  });

  test('无年份生日与闰日：2 月 29 日平年落到 3 月 1 日并持续每年重复', () {
    const feb29 = ContactDate(month: 2, day: 29);
    expect(feb29.nextOccurrence(DateTime(2026, 3, 2)), DateTime(2027, 3, 1));
    expect(feb29.nextOccurrence(DateTime(2027, 3, 2)), DateTime(2028, 2, 29));
    expect(const ContactDate(month: 12, day: 26).nextOccurrence(DateTime(2026, 12, 1)),
        DateTime(2026, 12, 26));

    final occurrences = RRule.parse('FREQ=YEARLY')
        .occurrences(DateTime(2024, 2, 29), DateTime(2024, 1, 1), DateTime(2029, 12, 31));
    final labels = occurrences.map((d) => '${d.year}-${d.month}-${d.day}').toList();
    expect(labels, contains('2025-3-1'));
    expect(labels, contains('2026-3-1'));
    expect(labels, contains('2027-3-1'));
    expect(labels, contains('2028-2-29'));
  });
}
