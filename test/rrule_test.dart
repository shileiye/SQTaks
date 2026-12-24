import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/utils/rrule.dart';

void main() {
  test('DAILY + COUNT 展开指定次数', () {
    final r = RRule.parse('FREQ=DAILY;INTERVAL=1;COUNT=4');
    final list = r.occurrences(
      DateTime(2026, 12, 20), DateTime(2026, 12, 19), DateTime(2026, 12, 31));
    expect(list.length, 4);
    expect(list.first.day, 20);
    expect(list.last.day, 23);
  });

  test('WEEKLY + BYDAY 按指定星期展开', () {
    final r = RRule.parse('FREQ=WEEKLY;BYDAY=MO,WE');
    final list = r.occurrences(
      DateTime(2026, 12, 21), DateTime(2026, 12, 21), DateTime(2026, 12, 31));
    expect(list.map((d) => d.weekday).toList(), [1, 3, 1, 3]);
  });

  test('MONTHLY + UNTIL 截止到指定日期', () {
    final r = RRule.parse('FREQ=MONTHLY;UNTIL=20260415');
    final list = r.occurrences(
      DateTime(2026, 1, 15), DateTime(2026, 1, 1), DateTime(2026, 12, 31));
    expect(list.length, 4);
    expect(list.last.month, 4);
  });
}
