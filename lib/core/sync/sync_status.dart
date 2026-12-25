import 'dart:convert';

/// v0.1.0 统一同步状态模型：所有同步入口、所有 UI 面、所有端共享同一套不可变状态。
///
/// 设计要点：
/// - 阶段（phase）明确区分「系统 / 本地 / 远端 / 收敛」，避免笼统的「同步中」；
/// - 逐源状态（sources）保留每个同步源的实时状态、进度、最近成功时间与错误；
/// - 失败时保留 lastSuccessAt，仅更新 lastError，保证「最近同步时间」口径一致；
/// - revision 单调递增，前台/后台 isolate/SyncAdapter 通过 SQLite 共享状态并可即时感知变化。

enum SyncPhase { idle, system, remote, reconcile }

enum SyncRunState { idle, running, success, partial, error }

enum SourceSyncState { idle, running, success, error }

extension SyncPhaseX on SyncPhase {
  String get value => switch (this) {
        SyncPhase.idle => 'idle',
        SyncPhase.system => 'system',
        SyncPhase.remote => 'remote',
        SyncPhase.reconcile => 'reconcile',
      };
  static SyncPhase from(String? v) => switch (v) {
        'system' => SyncPhase.system,
        'remote' => SyncPhase.remote,
        'reconcile' => SyncPhase.reconcile,
        _ => SyncPhase.idle,
      };
  String get label => switch (this) {
        SyncPhase.idle => '待机',
        SyncPhase.system => '系统账号',
        SyncPhase.remote => '远程服务',
        SyncPhase.reconcile => '收敛校验',
      };
}

extension SyncRunStateX on SyncRunState {
  String get value => switch (this) {
        SyncRunState.idle => 'idle',
        SyncRunState.running => 'running',
        SyncRunState.success => 'success',
        SyncRunState.partial => 'partial',
        SyncRunState.error => 'error',
      };
  static SyncRunState from(String? v) => switch (v) {
        'running' => SyncRunState.running,
        'success' => SyncRunState.success,
        'partial' => SyncRunState.partial,
        'error' => SyncRunState.error,
        _ => SyncRunState.idle,
      };
  String get label => switch (this) {
        SyncRunState.idle => '本地模式',
        SyncRunState.running => '同步中',
        SyncRunState.success => '已同步',
        SyncRunState.partial => '部分成功',
        SyncRunState.error => '同步失败',
      };
}

extension SourceSyncStateX on SourceSyncState {
  String get value => switch (this) {
        SourceSyncState.idle => 'idle',
        SourceSyncState.running => 'running',
        SourceSyncState.success => 'success',
        SourceSyncState.error => 'error',
      };
  static SourceSyncState from(String? v) => switch (v) {
        'running' => SourceSyncState.running,
        'success' => SourceSyncState.success,
        'error' => SourceSyncState.error,
        _ => SourceSyncState.idle,
      };
}

class SourceSyncStatus {
  final String id;
  final String name;
  final SourceSyncState state;
  final String? message;
  final int? lastSuccessAt;
  final String? lastError;
  final int pulled;
  final int pushed;

  const SourceSyncStatus({
    required this.id,
    required this.name,
    this.state = SourceSyncState.idle,
    this.message,
    this.lastSuccessAt,
    this.lastError,
    this.pulled = 0,
    this.pushed = 0,
  });

  SourceSyncStatus copyWith({
    String? name,
    SourceSyncState? state,
    bool clearMessage = false,
    String? message,
    bool clearLastSuccessAt = false,
    int? lastSuccessAt,
    bool clearLastError = false,
    String? lastError,
    int? pulled,
    int? pushed,
  }) =>
      SourceSyncStatus(
        id: id,
        name: name ?? this.name,
        state: state ?? this.state,
        message: clearMessage ? null : (message ?? this.message),
        lastSuccessAt: clearLastSuccessAt ? null : (lastSuccessAt ?? this.lastSuccessAt),
        lastError: clearLastError ? null : (lastError ?? this.lastError),
        pulled: pulled ?? this.pulled,
        pushed: pushed ?? this.pushed,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'state': state.value,
        'message': message,
        'lastSuccessAt': lastSuccessAt,
        'lastError': lastError,
        'pulled': pulled,
        'pushed': pushed,
      };

  factory SourceSyncStatus.fromMap(Map<String, dynamic> m) => SourceSyncStatus(
        id: m['id'] as String,
        name: m['name'] as String? ?? '',
        state: SourceSyncStateX.from(m['state'] as String?),
        message: m['message'] as String?,
        lastSuccessAt: (m['lastSuccessAt'] as num?)?.toInt(),
        lastError: m['lastError'] as String?,
        pulled: (m['pulled'] as num?)?.toInt() ?? 0,
        pushed: (m['pushed'] as num?)?.toInt() ?? 0,
      );
}

class SyncStatus {
  final SyncRunState state;
  final SyncPhase phase;
  final String? message;
  final String? activeSourceId;
  final double? progress;
  final int? lastSuccessAt;
  final String? lastError;
  final int revision;
  final int completedSources;
  final int totalSources;
  final Map<String, SourceSyncStatus> sources;
  final int updatedAt;

  const SyncStatus({
    this.state = SyncRunState.idle,
    this.phase = SyncPhase.idle,
    this.message,
    this.activeSourceId,
    this.progress,
    this.lastSuccessAt,
    this.lastError,
    this.revision = 0,
    this.completedSources = 0,
    this.totalSources = 0,
    this.sources = const {},
    this.updatedAt = 0,
  });

  bool get running => state == SyncRunState.running;
  bool get hasError => state == SyncRunState.error || state == SyncRunState.partial;
  int? get latestSuccessAt {
    int? latest = lastSuccessAt;
    for (final s in sources.values) {
      final t = s.lastSuccessAt;
      if (t != null && (latest == null || t > latest)) latest = t;
    }
    return latest;
  }

  SyncStatus copyWith({
    SyncRunState? state,
    SyncPhase? phase,
    bool clearMessage = false,
    String? message,
    bool clearActiveSourceId = false,
    String? activeSourceId,
    bool clearProgress = false,
    double? progress,
    bool clearLastSuccessAt = false,
    int? lastSuccessAt,
    bool clearLastError = false,
    String? lastError,
    int? revision,
    int? completedSources,
    int? totalSources,
    Map<String, SourceSyncStatus>? sources,
    int? updatedAt,
  }) =>
      SyncStatus(
        state: state ?? this.state,
        phase: phase ?? this.phase,
        message: clearMessage ? null : (message ?? this.message),
        activeSourceId: clearActiveSourceId ? null : (activeSourceId ?? this.activeSourceId),
        progress: clearProgress ? null : (progress ?? this.progress),
        lastSuccessAt: clearLastSuccessAt ? null : (lastSuccessAt ?? this.lastSuccessAt),
        lastError: clearLastError ? null : (lastError ?? this.lastError),
        revision: revision ?? this.revision,
        completedSources: completedSources ?? this.completedSources,
        totalSources: totalSources ?? this.totalSources,
        sources: sources ?? this.sources,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, Object?> toMap() => {
        'state': state.value,
        'phase': phase.value,
        'message': message,
        'activeSourceId': activeSourceId,
        'progress': progress,
        'lastSuccessAt': lastSuccessAt,
        'lastError': lastError,
        'revision': revision,
        'completedSources': completedSources,
        'totalSources': totalSources,
        'sources': {for (final e in sources.entries) e.key: e.value.toMap()},
        'updatedAt': updatedAt,
      };

  String toJson() => jsonEncode(toMap());

  factory SyncStatus.fromMap(Map<String, dynamic> m) => SyncStatus(
        state: SyncRunStateX.from(m['state'] as String?),
        phase: SyncPhaseX.from(m['phase'] as String?),
        message: m['message'] as String?,
        activeSourceId: m['activeSourceId'] as String?,
        progress: (m['progress'] as num?)?.toDouble(),
        lastSuccessAt: (m['lastSuccessAt'] as num?)?.toInt(),
        lastError: m['lastError'] as String?,
        revision: (m['revision'] as num?)?.toInt() ?? 0,
        completedSources: (m['completedSources'] as num?)?.toInt() ?? 0,
        totalSources: (m['totalSources'] as num?)?.toInt() ?? 0,
        sources: {
          for (final e in (m['sources'] as Map<String, dynamic>? ?? const {}).entries)
            e.key: SourceSyncStatus.fromMap(Map<String, dynamic>.from(e.value as Map)),
        },
        updatedAt: (m['updatedAt'] as num?)?.toInt() ?? 0,
      );

  factory SyncStatus.fromJson(String raw) => SyncStatus.fromMap(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );

  @override
  String toString() => 'SyncStatus(${state.value}/${phase.value}, '
      'completed=$completedSources/$totalSources, message=$message, error=$lastError)';
}

/// 统一状态文案格式化（顶栏、同步中心、联系人页、日历清单共用，纯 Dart 无 Flutter 依赖）。
String formatSyncStatus(SyncStatus status, {bool verbose = false}) {
  if (status.running) {
    final phase = status.phase == SyncPhase.idle ? '正在同步' : '正在同步 · ${status.phase.label}';
    if (!verbose) return '$phase…';
    final detail = status.message?.trim();
    final step = status.totalSources > 0
        ? ' (${status.completedSources}/${status.totalSources})'
        : '';
    return detail == null || detail.isEmpty ? '$phase$step…' : '$phase$step · $detail';
  }
  final t = status.latestSuccessAt;
  if (t == null) return '本地模式';
  final time = _formatSyncTime(t);
  if (status.hasError) return '部分同步 · $time';
  return '已同步 $time';
}

String _formatSyncTime(int ms) {
  if (ms <= 0) return '尚未成功同步';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final sameDay = d.year == now.year && d.month == now.month && d.day == now.day;
  final time = '${two(d.hour)}:${two(d.minute)}';
  return sameDay ? '今天 $time' : '${d.year}-${two(d.month)}-${two(d.day)} $time';
}
