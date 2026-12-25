import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/timezone.dart' as tz;

import 'package:magic_schedule/core/notifications/notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('后台 isolate 轻量初始化后 tz.local 可用，zonedSchedule 不再抛 LateInitializationError', () async {
    // 真机回归：Workmanager callbackDispatcher 运行在独立 isolate，
    // 未初始化时区数据库时 tz.local 会抛 LateInitializationError: _local。
    await NotificationService.instance.initForBackground();
    expect(() => tz.local, returnsNormally);
    final at = tz.TZDateTime.from(DateTime.now().add(const Duration(minutes: 5)), tz.local);
    expect(at.isAfter(tz.TZDateTime.now(tz.local)), isTrue);
    // 幂等：后台任务每次执行都会再次调用
    await NotificationService.instance.initForBackground();
    expect(() => tz.local, returnsNormally);
  });
}
