import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/platform/desktop_shell_service.dart';
import 'package:magic_schedule/core/sync/auto_sync_scheduler.dart';

void main() {
  group('DesktopShellService 关闭到托盘策略', () {
    test('close_to_tray=1：托盘已就绪时点击关闭隐藏到托盘，不退出', () async {
      var hides = 0, quits = 0, mins = 0;
      final s = DesktopShellService.forTest(
        trayReady: true,
        hideAction: () async => hides++,
        minimizeAction: () async => mins++,
        quitAction: () async => quits++,
        settingReader: (k, f) async => '1',
      );
      await s.handleCloseRequest();
      expect(hides, 1);
      expect(quits, 0);
      expect(mins, 0);
      expect(s.isHidden, isTrue);
    });

    test('close_to_tray=1 但托盘尚未就绪：延迟初始化托盘成功后隐藏到托盘', () async {
      var hides = 0, quits = 0, inits = 0;
      final s = DesktopShellService.forTest(
        trayInitializer: () async {
          inits++;
          return true;
        },
        hideAction: () async => hides++,
        quitAction: () async => quits++,
        settingReader: (k, f) async => '1',
      );
      await s.handleCloseRequest();
      expect(inits, 1);
      expect(hides, 1);
      expect(quits, 0);
      expect(s.isTrayReady, isTrue);
    });

    test('close_to_tray=1 且托盘初始化失败：最小化保活而不是直接退出', () async {
      var hides = 0, quits = 0, mins = 0;
      final s = DesktopShellService.forTest(
        trayInitializer: () async => false,
        hideAction: () async => hides++,
        minimizeAction: () async => mins++,
        quitAction: () async => quits++,
        settingReader: (k, f) async => '1',
      );
      await s.handleCloseRequest();
      expect(mins, 1, reason: '托盘不可用时应最小化到任务栏，避免应用被隐藏后无法找回');
      expect(hides, 0);
      expect(quits, 0);
    });

    test('close_to_tray=0：点击关闭退出软件', () async {
      var hides = 0, quits = 0, mins = 0;
      final s = DesktopShellService.forTest(
        trayReady: true,
        hideAction: () async => hides++,
        minimizeAction: () async => mins++,
        quitAction: () async => quits++,
        settingReader: (k, f) async => '0',
      );
      await s.handleCloseRequest();
      expect(quits, 1);
      expect(hides, 0);
      expect(mins, 0);
    });

    test('读取设置异常时默认仍关闭到托盘而非退出', () async {
      var hides = 0, quits = 0;
      final s = DesktopShellService.forTest(
        trayReady: true,
        hideAction: () async => hides++,
        quitAction: () async => quits++,
        settingReader: (k, f) async => throw StateError('db unavailable'),
      );
      await s.handleCloseRequest();
      expect(hides, 1);
      expect(quits, 0);
    });
  });

  group('AutoSyncScheduler 定时自动同步', () {
    testWidgets('启动后先执行一次同步，之后按配置间隔周期同步，可动态关闭/修改间隔', (tester) async {
      var ticks = 0;
      final scheduler = AutoSyncScheduler(
        loadSettings: () async => const {
          'auto_sync_enabled': '1',
          'sync_interval_minutes': '1',
        },
        sync: () async {
          ticks++;
        },
        startupDelay: const Duration(seconds: 3),
      );
      addTearDown(scheduler.dispose);
      await scheduler.start();
      expect(scheduler.isEnabled, isTrue);
      expect(scheduler.intervalMinutes, 1);
      expect(scheduler.hasActiveTimer, isTrue);

      await tester.pump(const Duration(seconds: 3));
      expect(ticks, 1, reason: '启动后应自动拉取一次远端变更');

      await tester.pump(const Duration(minutes: 1));
      expect(ticks, 2);

      // 关闭自动同步后不再触发
      scheduler.applySettings(const {'auto_sync_enabled': '0', 'sync_interval_minutes': '1'});
      expect(scheduler.hasActiveTimer, isFalse);
      await tester.pump(const Duration(minutes: 5));
      expect(ticks, 2);

      // 重新开启并改为 2 分钟间隔
      scheduler.applySettings(const {'auto_sync_enabled': '1', 'sync_interval_minutes': '2'});
      await tester.pump(const Duration(minutes: 1));
      expect(ticks, 2);
      await tester.pump(const Duration(minutes: 1));
      expect(ticks, 3);
    });

    testWidgets('同步执行中并发 tick 会被跳过，避免重叠请求', (tester) async {
      var started = 0;
      final gate = Completer<void>();
      final scheduler = AutoSyncScheduler(
        loadSettings: () async => const {'auto_sync_enabled': '1', 'sync_interval_minutes': '1'},
        sync: () async {
          started++;
          if (started == 1) await gate.future;
        },
        startupDelay: Duration.zero,
      );
      addTearDown(scheduler.dispose);
      await scheduler.start();
      await tester.pump(const Duration(milliseconds: 1));
      expect(started, 1);
      await tester.pump(const Duration(minutes: 1));
      // 第一次还在执行，1 分钟后的 tick 应被跳过
      expect(started, 1);
      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(minutes: 1));
      expect(started, 2);
    });
  });
}
