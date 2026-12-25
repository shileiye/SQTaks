import 'dart:async';

import 'package:flutter/foundation.dart';

import '../database/app_database.dart';
import 'sync_status.dart';

/// v0.1.0 同步状态单一真相源。
///
/// - 进程内：任何状态更新立即 notifyListeners，所有 UI 同步刷新；
/// - 跨进程/跨 isolate：通过 SQLite `sync_status` 表持久化 revision 与快照，
///   前台调用 [refreshFromDb] 即可秒级感知后台 SyncAdapter / WorkManager 的结果；
/// - 原生端：可选的 [onBroadcast] 把状态推送到 Android 原生（通知/小组件/系统 UI）。
class SyncStatusStore extends ChangeNotifier {
  SyncStatusStore({
    AppDatabase? db,
    Future<void> Function(Map<String, Object?>)? onBroadcast,
  })  : _db = db ?? AppDatabase.instance,
        _onBroadcast = onBroadcast;

  final AppDatabase _db;
  final Future<void> Function(Map<String, Object?>)? _onBroadcast;

  SyncStatus _status = const SyncStatus();
  SyncStatus get value => _status;

  bool _loaded = false;
  int _lastPersistMs = 0;
  bool _persistPending = false;
  Future<void>? _persisting;

  /// 从数据库恢复最近一次同步状态（应用启动/回到前台时调用）。
  Future<SyncStatus> load() async {
    if (_loaded) return _status;
    await refreshFromDb();
    _loaded = true;
    return _status;
  }

  /// 后台 isolate / 系统 SyncAdapter 更新了数据库时，拉取最新状态（幂等）。
  Future<SyncStatus> refreshFromDb() async {
    try {
      final row = await _db.getSyncStatusRow();
      if (row == null) return _status;
      final payload = row['payload'] as String?;
      if (payload == null || payload.isEmpty) return _status;
      final incoming = SyncStatus.fromJson(payload);
      final dbRevision = (row['revision'] as int?) ?? 0;
      if (dbRevision <= _status.revision) return _status;
      _status = incoming.copyWith(
        revision: dbRevision,
        updatedAt: (row['updated_at'] as int?) ?? incoming.updatedAt,
      );
      notifyListeners();
      return _status;
    } catch (_) {
      return _status;
    }
  }

  /// 开始一轮同步：立即广播「运行中」与阶段，不等待远端响应。
  void begin({
    SyncPhase phase = SyncPhase.system,
    String? message,
    int totalSources = 0,
    Map<String, SourceSyncStatus>? sources,
  }) {
    _update(_status.copyWith(
      state: SyncRunState.running,
      phase: phase,
      message: message,
      clearLastError: true,
      progress: totalSources > 0 ? 0.0 : null,
      clearProgress: totalSources == 0,
      completedSources: 0,
      totalSources: totalSources,
      sources: sources ?? _status.sources,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  /// 阶段切换（系统 → 远端 → 收敛）：阶段与进度实时反馈。
  void setPhase(
    SyncPhase phase, {
    String? message,
    String? activeSourceId,
    double? progress,
  }) {
    _update(_status.copyWith(
      state: SyncRunState.running,
      phase: phase,
      message: message,
      activeSourceId: activeSourceId,
      progress: progress,
    ));
  }

  /// 标记某个同步源开始运行。
  void sourceRunning(String id, {String? name, String? message}) {
    final prev = _status.sources[id];
    final source = (prev ?? SourceSyncStatus(id: id, name: name ?? id)).copyWith(
      name: name,
      state: SourceSyncState.running,
      message: message,
      clearLastError: true,
    );
    final sources = Map<String, SourceSyncStatus>.from(_status.sources)
      ..[id] = source;
    _update(_status.copyWith(
      sources: sources,
      activeSourceId: id,
      phase: id == 'system' ? SyncPhase.system : SyncPhase.remote,
      message: message,
    ));
  }

  /// 标记某个同步源完成（成功或失败）。失败时保留该源的上次成功时间。
  void sourceDone(
    String id, {
    String? name,
    String? error,
    String? message,
    int? pulled,
    int? pushed,
    int? lastSuccessAt,
  }) {
    final prev = _status.sources[id];
    final now = DateTime.now().millisecondsSinceEpoch;
    final ok = error == null || error.isEmpty;
    final source = (prev ?? SourceSyncStatus(id: id, name: name ?? id)).copyWith(
      name: name,
      state: ok ? SourceSyncState.success : SourceSyncState.error,
      message: message,
      lastError: ok ? null : error,
      lastSuccessAt: ok ? (lastSuccessAt ?? now) : prev?.lastSuccessAt,
      pulled: pulled,
      pushed: pushed,
    );
    final sources = Map<String, SourceSyncStatus>.from(_status.sources)
      ..[id] = source;
    final completed = _status.completedSources + 1;
    final progress = _status.totalSources > 0
        ? (completed / _status.totalSources).clamp(0.0, 1.0)
        : null;
    _update(_status.copyWith(
      sources: sources,
      completedSources: completed,
      progress: progress,
      message: message,
      lastSuccessAt: ok ? (lastSuccessAt ?? now) : _status.lastSuccessAt,
      lastError: ok ? null : error,
    ));
  }

  /// 结束一轮同步：统一落成功/部分成功/失败状态并持久化。
  void finish({
    String? message,
    String? error,
    bool errorIsPartial = false,
    int? lastSuccessAt,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final hasError = error != null && error.isNotEmpty;
    final state = !hasError
        ? SyncRunState.success
        : errorIsPartial
            ? SyncRunState.partial
            : SyncRunState.error;
    _update(_status.copyWith(
      state: state,
      phase: SyncPhase.idle,
      clearActiveSourceId: true,
      clearProgress: true,
      completedSources: _status.totalSources,
      message: message,
      lastError: hasError ? error : null,
      lastSuccessAt: hasError ? _status.lastSuccessAt : (lastSuccessAt ?? now),
      updatedAt: now,
    ), forcePersist: true);
  }

  /// 仅更新文案（例如实时同步的防抖等待提示），不改变运行状态。
  void note(String message) {
    _update(_status.copyWith(message: message));
  }

  void _update(SyncStatus next, {bool forcePersist = false}) {
    _status = next.copyWith(revision: _status.revision + 1);
    notifyListeners();
    unawaited(_persist(force: forcePersist));
    final broadcast = _onBroadcast;
    if (broadcast != null) {
      unawaited(broadcast(_status.toMap()).catchError((_) async {}));
    }
  }

  Future<void> _persist({bool force = false}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final snapshot = _status;
    if (!force && now - _lastPersistMs < 300) {
      _persistPending = true;
      return;
    }
    if (_persisting != null) {
      _persistPending = true;
      return;
    }
    _lastPersistMs = now;
    _persistPending = false;
    _persisting = _db
        .saveSyncStatusRow(snapshot.revision, snapshot.toJson())
        .catchError((_) {})
        .whenComplete(() {
          _persisting = null;
          if (_persistPending) {
            _persistPending = false;
            unawaited(_persist(force: true));
          }
        });
  }
}
