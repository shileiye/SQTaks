import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/app_database.dart';
import '../sync/sync_status.dart';
import '../sync/sync_status_store.dart';

const String kSyncStatusChannel = 'com.magicschedule/sync_status';

/// 单元测试 / widget 测试环境禁用跨进程轮询，避免 FakeAsync 下残留后台定时器。
bool get _isFlutterTest => !kIsWeb && Platform.environment['FLUTTER_TEST'] == 'true';

final dbProvider = Provider<AppDatabase>((ref) => AppDatabase.instance);

/// 同步状态单一真相源：进程内即时广播 + SQLite 跨 isolate 共享 + Android 原生通道推送。
final syncStatusStoreProvider = Provider<SyncStatusStore>((ref) {
  final store = SyncStatusStore(
    db: ref.read(dbProvider),
    onBroadcast: kIsWeb
        ? null
        : (payload) async {
            // 原生端未实现该通道时静默跳过（桌面/测试环境）
            if (!identical(defaultTargetPlatform, TargetPlatform.android)) return;
            try {
              await const MethodChannel(kSyncStatusChannel)
                  .invokeMethod<void>('status', payload);
            } catch (_) {}
          },
  );
  ref.onDispose(store.dispose);
  return store;
});

/// UI 统一订阅的同步状态 Provider（顶栏、同步中心、联系人、日历清单共用）。
final syncStatusProvider =
    StateNotifierProvider<SyncStatusNotifier, SyncStatus>((ref) {
  final store = ref.read(syncStatusStoreProvider);
  return SyncStatusNotifier(store);
});

class SyncStatusNotifier extends StateNotifier<SyncStatus> {
  SyncStatusNotifier(this.store) : super(store.value) {
    store.addListener(_onStoreChanged);
    if (!_isFlutterTest) unawaited(store.load());
  }

  final SyncStatusStore store;

  void _onStoreChanged() {
    if (mounted) state = store.value;
  }

  @override
  void dispose() {
    store.removeListener(_onStoreChanged);
    super.dispose();
  }
}

/// 跨进程状态感知：周期性检查 SQLite 中的 sync_status.revision，
/// 后台 isolate / SyncAdapter / 原生周期任务写入后 1 秒内即可反映到前台 UI。
final syncStatusMonitorProvider = Provider<void>((ref) {
  if (_isFlutterTest) return;
  final store = ref.read(syncStatusStoreProvider);
  unawaited(store.load());
  final timer = Timer.periodic(const Duration(seconds: 1), (_) {
    unawaited(store.refreshFromDb());
  });
  ref.onDispose(timer.cancel);
});
