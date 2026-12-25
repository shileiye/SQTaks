import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/database/app_database.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/sync/sync_status.dart';
import 'package:magic_schedule/core/sync/sync_status_store.dart';
import 'package:magic_schedule/shared/widgets/sync_status.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('magic_v010_status_');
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

  group('统一同步状态模型与文案', () {
    test('JSON 往返无损，latestSuccessAt 取所有源的最新成功时间', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      final status = SyncStatus(
        state: SyncRunState.partial,
        phase: SyncPhase.idle,
        lastSuccessAt: now - 60000,
        revision: 7,
        completedSources: 1,
        totalSources: 2,
        sources: {
          'system': SourceSyncStatus(
            id: 'system',
            name: '系统账号',
            state: SourceSyncState.success,
            lastSuccessAt: now - 10000,
          ),
          'caldav': SourceSyncStatus(
            id: 'caldav',
            name: 'CalDAV',
            state: SourceSyncState.error,
            lastError: '401',
            lastSuccessAt: now - 30000,
          ),
        },
        updatedAt: now,
      );
      final restored = SyncStatus.fromJson(status.toJson());
      expect(restored.state, SyncRunState.partial);
      expect(restored.revision, 7);
      expect(restored.sources['caldav']?.lastError, '401');
      expect(restored.latestSuccessAt, now - 10000);
      expect(formatSyncStatus(restored), contains('部分同步'));
    });

    test('各阶段文案口径一致', () {
      expect(formatSyncStatus(const SyncStatus()), '本地模式');
      expect(
        formatSyncStatus(const SyncStatus(state: SyncRunState.running, phase: SyncPhase.remote)),
        contains('正在同步 · 远程服务'),
      );
      expect(
        formatSyncStatus(
          const SyncStatus(state: SyncRunState.running, phase: SyncPhase.reconcile),
          verbose: true,
        ),
        contains('收敛校验'),
      );
      final ok = SyncStatus(
        state: SyncRunState.success,
        lastSuccessAt: DateTime.now().millisecondsSinceEpoch,
      );
      expect(formatSyncStatus(ok), contains('已同步 今天'));
    });
  });

  group('SyncStatusStore：实时广播、失败保留成功时间与跨 isolate 持久化', () {
    test('阶段与逐源实时更新；失败保留上次成功时间；新 store 可恢复状态', () async {
      final store = SyncStatusStore(db: AppDatabase.instance);
      addTearDown(store.dispose);
      var notifications = 0;
      store.addListener(() => notifications++);

      store.begin(phase: SyncPhase.system, message: '正在同步…', totalSources: 2);
      expect(store.value.running, isTrue);
      expect(store.value.phase, SyncPhase.system);
      expect(store.value.progress, 0.0);

      store.setPhase(SyncPhase.remote, message: '正在同步远程服务');
      expect(store.value.phase, SyncPhase.remote);

      store.sourceRunning('system', name: '系统账号 · 神奇日程');
      store.sourceDone('system', name: '系统账号 · 神奇日程', pulled: 1, pushed: 0);
      expect(store.value.sources['system']?.state, SourceSyncState.success);
      expect(store.value.sources['system']?.lastSuccessAt, isNotNull);
      expect(store.value.completedSources, 1);
      expect(store.value.progress, 0.5);

      final prevSuccess = store.value.sources['system']!.lastSuccessAt;
      store.sourceRunning('caldav', name: 'CalDAV');
      store.sourceDone('caldav', name: 'CalDAV', error: '网络超时');
      expect(store.value.sources['caldav']?.state, SourceSyncState.error);
      expect(store.value.sources['caldav']?.lastError, '网络超时');
      expect(store.value.sources['caldav']?.lastSuccessAt, isNull);
      expect(store.value.lastSuccessAt, isNotNull);
      expect(store.value.sources['system']?.lastSuccessAt, prevSuccess);

      store.finish(message: '部分成功', error: '网络超时', errorIsPartial: true);
      expect(store.value.state, SyncRunState.partial);
      expect(store.value.phase, SyncPhase.idle);
      expect(store.value.activeSourceId, isNull);
      expect(notifications, greaterThan(5));

      // 等待防抖持久化完成，再用另一个 store 模拟后台 isolate / 重启恢复
      await Future<void>.delayed(const Duration(milliseconds: 450));
      final other = SyncStatusStore(db: AppDatabase.instance);
      addTearDown(other.dispose);
      final loaded = await other.load();
      expect(loaded.revision, store.value.revision);
      expect(loaded.state, SyncRunState.partial);
      expect(loaded.sources['system']?.state, SourceSyncState.success);
      expect(loaded.sources['caldav']?.lastError, '网络超时');

      // 后台写入更高 revision 后，前台通过 refreshFromDb 立即感知
      other.begin(phase: SyncPhase.system, message: '后台同步');
      other.finish(message: '后台同步完成');
      await Future<void>.delayed(const Duration(milliseconds: 450));
      await store.refreshFromDb();
      expect(store.value.state, SyncRunState.success);
      expect(store.value.message, '后台同步完成');
      expect(store.value.revision, other.value.revision);
    });
  });

  group('统一状态 UI 组件', () {
    testWidgets('SyncStatusPill 与 SyncStatusBanner 消费同一状态源', (tester) async {
      final store = SyncStatusStore(db: AppDatabase.instance);
      addTearDown(store.dispose);
      store.begin(phase: SyncPhase.reconcile, message: '正在收敛校验', totalSources: 1);
      store.sourceRunning('system', name: '系统账号');
      store.sourceDone('system', name: '系统账号');
      store.finish(message: '同步完成');

      await tester.pumpWidget(
        ProviderScope(
          overrides: [syncStatusStoreProvider.overrideWithValue(store)],
          child: const MaterialApp(
            home: Scaffold(
              body: Column(
                children: [SyncStatusPill(), SyncStatusBanner()],
              ),
            ),
          ),
        ),
      );
      expect(find.byType(SyncStatusPill), findsOneWidget);
      expect(find.byType(SyncStatusBanner), findsOneWidget);
      expect(find.textContaining('已同步'), findsWidgets);
      expect(find.text('系统账号'), findsOneWidget);
    });
  });
}
