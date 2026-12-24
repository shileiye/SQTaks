import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/models/contact.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/sync/dedupe.dart';

void main() {
  ScheduleItem item({
    String title = '周会',
    DateTime? start,
    DateTime? end,
    List<int> alarms = const [15],
  }) =>
      ScheduleItem(
        uid: 'uid-${title.hashCode}',
        kind: ItemKind.event,
        title: title,
        calendarId: 'local_work',
        startAt: start ?? DateTime.utc(2026, 12, 25, 2),
        endAt: end ?? DateTime.utc(2026, 12, 25, 3),
        alarmMinutes: alarms,
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: DateTime.utc(2026, 1, 1),
      );

  test('日程指纹：标题归一化/时间/提醒一致则相同，任一特征变化则不同', () {
    final a = item(title: '  周会   Product  ');
    final b = item(title: '周会 product');
    expect(itemFingerprint(a), itemFingerprint(b));
    expect(itemFingerprint(a), hasLength(64));

    expect(itemFingerprint(a), isNot(itemFingerprint(item(title: '周会 product', start: DateTime.utc(2026, 12, 25, 2, 1)))));
    expect(itemFingerprint(a), isNot(itemFingerprint(item(title: '周会 product', alarms: const [30]))));
    expect(itemFingerprint(a), isNot(itemFingerprint(item(title: '周会 product', alarms: const []))));
    expect(itemFingerprint(a), isNot(itemFingerprint(item(title: '周会 product', alarms: const [5, 15]))));
  });

  test('联系人综合特征匹配：电话/邮箱/同名无联系方式，不同特征不匹配', () {
    Contact c({
      required String uid,
      required String name,
      List<ContactValue> phones = const [],
      List<ContactValue> emails = const [],
    }) =>
        Contact(
          uid: uid,
          displayName: name,
          phones: phones,
          emails: emails,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        );

    final base = c(
      uid: 'a',
      name: '林 蔚',
      phones: const [ContactValue('138-0013-8000')],
      emails: const [ContactValue('LinWei@Example.com')],
    );
    expect(contactMatches(base, c(uid: 'b', name: '改名了', phones: const [ContactValue('+86 13800138000')])), isTrue);
    expect(contactMatches(base, c(uid: 'c', name: '林蔚', emails: const [ContactValue('linwei@example.com')])), isTrue);
    expect(contactMatches(c(uid: 'd', name: '张 三'), c(uid: 'e', name: '张三')), isTrue);
    expect(contactMatches(base, c(uid: 'f', name: '林蔚')), isFalse);
    expect(contactMatches(base, c(uid: 'g', name: '林蔚', phones: const [ContactValue('13900000000')])), isFalse);
  });
}
