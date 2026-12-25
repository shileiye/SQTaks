import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/models/schedule_item.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/sync/sync_engine.dart';
import 'package:magic_schedule/core/sync/sync_hub.dart';
import 'package:magic_schedule/core/sync/sync_status.dart';
import 'package:magic_schedule/features/timeline/timeline_view.dart';

class _StubHub extends SyncHub {
  int calls = 0;
  final List<String> events = [];
  final SyncHubReport report;

  _StubHub(this.report) : super();

  @override
  Future<SyncHubReport> run({
    bool includeSystem = true,
    bool includeRemote = true,
    bool importOther = true,
    bool lock = true,
    void Function(String message)? onProgress,
    void Function(SyncPhase phase, String message)? onPhase,
    void Function(String sourceId, String name)? onSourceStart,
    void Function(String sourceId, String name, String? error, int pulled, int pushed)?
        onSourceDone,
  }) async {
    calls++;
    events.add('run');
    onPhase?.call(SyncPhase.system, '系统账号');
    events.add('phase:system');
    onSourceStart?.call('system', '系统账号 · 神奇日程');
    events.add('source:start');
    onSourceDone?.call('system', '系统账号 · 神奇日程', null, 1, 0);
    events.add('source:done');
    onPhase?.call(SyncPhase.remote, '远程服务');
    events.add('phase:remote');
    return report;
  }
}

class _ThrowingEngine extends SyncEngine {
  @override
  Future<SyncResult> syncAccount(Map<String, Object?> account) async {
    throw StateError('模拟远端异常');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v010_perf_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    await AppDatabase.instance.database;
  });

  tearDownAll(() {
    try {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {
      // Windows 下 SQLite 文件可能仍被测试进程占用，忽略临时目录清理失败
    }
  });

  group('时间线有限窗口性能', () {
    test('百年历史每日重复不会物化 ±100 年内容日', () {
      final anchor = DateTime(2026, 6, 15);
      final items = [
        ScheduleItem.create(
          kind: ItemKind.event,
          title: '陈年每日重复',
          calendarId: 'local_work',
          startAt: DateTime.utc(1926, 1, 1),
          endAt: DateTime.utc(1926, 1, 2),
          allDay: true,
          rrule: 'FREQ=DAILY',
        ),
      ];
      final sw = Stopwatch()..start();
      final data = buildTimelineData(items, anchor, pastDays: 365, futureDays: 730);
      sw.stop();
      final days = [...data.past, data.today, ...data.future];
      expect(days.length, 365 + 1 + 730);
      expect(days.first.day, isNot(1926));
      expect(data.today.items.length, 1);
      expect(sw.elapsedMilliseconds, lessThan(1500));
    });
  });

  group('同步状态实时反馈与异常不卡死', () {
    test('syncAll 实时广播阶段与逐源状态，并完成收敛', () async {
      final container = ProviderContainer(overrides: [
        syncHubProvider.overrideWithValue(
          _StubHub(const SyncHubReport(messages: ['完成'])),
        ),
      ]);
      addTearDown(container.dispose);

      await container.read(syncControllerProvider.notifier).syncAll();
      final status = container.read(syncStatusProvider);
      expect(status.state, SyncRunState.success);
      expect(status.phase, SyncPhase.idle);
      expect(status.sources['system']?.state, SourceSyncState.success);
      expect(status.lastSuccessAt, isNotNull);
      expect(container.read(syncControllerProvider).running, isFalse);
    });

    test('刚完成同步后的系统通知被抑制，不触发自激循环', () async {
      final hub = _StubHub(const SyncHubReport(messages: ['完成']));
      final container = ProviderContainer(overrides: [syncHubProvider.overrideWithValue(hub)]);
      addTearDown(container.dispose);

      await container.read(syncControllerProvider.notifier).syncAll();
      final callsAfterSync = hub.calls;
      container.read(syncControllerProvider.notifier).onSystemDataChanged('calendar');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(hub.calls, callsAfterSync);
    });

    test('syncOne 异常时状态与控制器均不卡在运行中', () async {
      final container = ProviderContainer(overrides: [
        syncEngineProvider.overrideWithValue(_ThrowingEngine()),
      ]);
      addTearDown(container.dispose);

      await container.read(syncControllerProvider.notifier).syncOne({
        'id': 'test_account',
        'display_name': '异常同步源',
      });
      final status = container.read(syncStatusProvider);
      expect(status.state, SyncRunState.error);
      expect(status.running, isFalse);
      expect(status.lastError, contains('模拟远端异常'));
      expect(container.read(syncControllerProvider).running, isFalse);
    });
  });
}
