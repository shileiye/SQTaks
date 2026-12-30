import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../database/app_database.dart';
import '../notifications/notification_service.dart';
import '../platform/desktop_integration.dart';
import '../platform/system_account.dart';
import '../sync/auto_sync_scheduler.dart';
import '../sync/sync_engine.dart';
import '../sync/sync_hub.dart';
import '../sync/sync_status.dart';
import '../sync/sync_status_store.dart';
import '../sync/system_account_sync.dart';
import '../sync/conflict_resolver.dart';
import 'data_providers.dart';
import 'sync_providers.dart';

/// v0.1.0：同步控制器（统一经 SyncHub 与 SyncStatusStore 编排与实时反馈）。
final syncEngineProvider = Provider<SyncEngine>((ref) => SyncEngine());
/// v0.0.9：三方同步总线（系统 ↔ 本地 ↔ 远端）；复用注入的 SyncEngine 与系统账号服务便于测试。
final syncHubProvider = Provider<SyncHub>((ref) => SyncHub(
      engine: ref.read(syncEngineProvider),
      systemService: ref.read(systemAccountSyncProvider),
    ));
final systemAccountSyncProvider =
    Provider<SystemAccountSyncService>((ref) => SystemAccountSyncService());
final conflictResolverProvider =
    Provider<ConflictResolver>((ref) => ConflictResolver());

/// 定时自动同步调度器：应用级单例，按配置周期拉取远端变更并同步本地。
final autoSyncSchedulerProvider = Provider<AutoSyncScheduler>((ref) {
  final scheduler = AutoSyncScheduler(
    loadSettings: () => AppDatabase.instance.allSettings(),
    sync: () async {
      await ref.read(syncControllerProvider.notifier).syncAll();
    },
  );
  ref.onDispose(scheduler.dispose);
  return scheduler;
});


final syncControllerProvider = NotifierProvider<SyncController, SyncState>(SyncController.new);

class SyncState {
  final bool running;
  final String? message;
  final DateTime? lastRun;
  const SyncState({this.running = false, this.message, this.lastRun});
}

class SyncController extends Notifier<SyncState> {
  Timer? _timer;
  bool _realtimeBusy = false;
  bool _realtimeAgain = false;
  bool _syncing = false;
  Timer? _sysDebounce;
  bool _sysAgain = false;
  int _sysAgainCount = 0;
  DateTime? _lastRun;
  final List<Future<void> Function()> _preTasks = [];

  SyncStatusStore get _status => ref.read(syncStatusStoreProvider);

  void _publish(SyncStatus status) {
    state = SyncState(running: status.running, message: status.message, lastRun: _lastRun);
  }

  void _onPhase(SyncPhase phase, String message) =>
      _status.setPhase(phase, message: message);

  void _onSourceStart(String id, String name) =>
      _status.sourceRunning(id, name: name);

  void _onSourceDone(String id, String name, String? error, int pulled, int pushed) =>
      _status.sourceDone(id, name: name, error: error, pulled: pulled, pushed: pushed);

  @override
  SyncState build() {
    ref.watch(syncStatusMonitorProvider);
    ref.onDispose(() {
      _timer?.cancel();
      _sysDebounce?.cancel();
    });
    return const SyncState();
  }

  /// 同步完成后的局部刷新：同步源时间/错误/日历与通讯录的最近同步时间静默刷新；
  /// 只有远端变更真正落到本地（拉取 / 合并 / 冲突副本）才递增内容 revision 刷新业务列表，
  /// 仅推送成功不触发列表重载，避免打断正在进行的操作。
  void _refreshAfterSync(bool localDataChanged) {
    ref.invalidate(syncAccountsProvider);
    ref.invalidate(calendarsProvider);
    ref.invalidate(addressBooksProvider);
    ref.invalidate(pendingConflictsProvider);
    ref.invalidate(cacheStatsProvider);
    if (localDataChanged) {
      ref.read(syncRevisionProvider.notifier).state++;
    }
  }

  bool _hasLocalChanges(SyncResult r) =>
      r.pulled > 0 || r.conflicts > 0 || r.merged > 0;

  /// 增删改实时同步：本地落库并刷新界面后排队。
  /// - 实时同步模式：防抖 300ms 推送全部远端同步源；
  /// - 定时同步模式：仅入队，等到下一个定时周期或手动同步时执行。
  /// [beforeSync] 用于远端元数据操作（如 MKCALENDAR / PROPPATCH / DELETE）。
  void triggerRealtime({Future<void> Function()? beforeSync}) {
    if (beforeSync != null) _preTasks.add(beforeSync);
    unawaited(_scheduleRealtimeIfAllowed());
  }

  Future<void> _drainPreTasks(List<String> messages) async {
    while (_preTasks.isNotEmpty) {
      final task = _preTasks.removeAt(0);
      try {
        await task();
      } catch (e) {
        messages.add('$e');
      }
    }
  }

  Future<void> _scheduleRealtimeIfAllowed() async {
    String mode = 'realtime';
    try {
      mode = await AppDatabase.instance.getSetting('sync_mode', 'realtime');
    } catch (_) {}
    if (mode == 'scheduled') return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 300), () {
      unawaited(_runRealtime());
    });
  }

  Future<void> _runRealtime() async {
    if (_realtimeBusy) {
      _realtimeAgain = true;
      return;
    }
    _realtimeBusy = true;
    _syncing = true;
    _status.begin(phase: SyncPhase.system, message: '正在实时同步…');
    final messages = <String>[];
    var localChanged = false;
    String? fatalError;
    try {
      await _drainPreTasks(messages);
      // v0.1.0：统一走三方同步总线，阶段与逐源状态实时广播
      final report = await ref.read(syncHubProvider).run(
            includeSystem: true,
            includeRemote: true,
            importOther: false,
            onProgress: (m) {
              state = SyncState(running: true, message: m, lastRun: _lastRun);
            },
            onPhase: _onPhase,
            onSourceStart: _onSourceStart,
            onSourceDone: _onSourceDone,
          );
      localChanged = report.localChanged;
      messages.addAll(report.messages);
      if (report.messages.isEmpty) messages.add('没有已启用的同步源');
      _status.finish(
        message: messages.join('\n'),
        error: report.errors.isEmpty ? null : report.errors.join('；'),
        errorIsPartial: report.results.isNotEmpty,
      );
    } catch (e) {
      fatalError = '$e';
      messages.add(fatalError);
      _status.finish(message: messages.join('\n'), error: fatalError);
    } finally {
      _lastRun = DateTime.now();
      _syncing = false;
      _realtimeBusy = false;
      state = SyncState(
        running: _realtimeAgain,
        message: messages.isEmpty ? null : messages.join('\n'),
        lastRun: _lastRun,
      );
      _refreshAfterSync(localChanged);
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
      if (_realtimeAgain) {
        _realtimeAgain = false;
        unawaited(_runRealtime());
      }
      // v0.3.8：同步期间收到的系统侧变更通知（仅限 1 次重入）在此消费，避免标志悬挂丢失
      if (_sysAgain) {
        _sysAgain = false;
        unawaited(_runSystemAccountSync());
      }
    }
  }

  /// 等待所有已排队的实时同步完成（测试与退出前使用）。
  Future<void> flushRealtime() async {
    _timer?.cancel();
    _timer = null;
    await _runRealtime();
    while (_realtimeAgain || _realtimeBusy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<void> syncAll() async {
    if (_syncing) return;
    _syncing = true;
    _status.begin(
      phase: SyncPhase.system,
      message: '正在同步…',
      totalSources: 1,
    );
    final messages = <String>[];
    var localChanged = false;
    try {
      // v0.1.0：全量同步 = 三方同步总线，阶段/逐源进度实时广播
      final report = await ref.read(syncHubProvider).run(
            includeSystem: true,
            includeRemote: true,
            importOther: true,
            onProgress: (m) {
              state = SyncState(running: true, message: m, lastRun: _lastRun);
            },
            onPhase: _onPhase,
            onSourceStart: _onSourceStart,
            onSourceDone: _onSourceDone,
          );
      localChanged = report.localChanged;
      messages.addAll(report.messages);
      if (report.messages.isEmpty) messages.add('没有已启用的同步源');
      _status.finish(
        message: messages.join('\n'),
        error: report.errors.isEmpty ? null : report.errors.join('；'),
        errorIsPartial: report.results.isNotEmpty,
      );
    } catch (e) {
      messages.add('$e');
      _status.finish(message: messages.join('\n'), error: '$e');
    } finally {
      _lastRun = DateTime.now();
      _syncing = false;
      _publish(_status.value);
      _refreshAfterSync(localChanged);
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
      if (_sysAgain) {
        _sysAgain = false;
        unawaited(_runSystemAccountSync());
      }
    }
  }

  // ---------------- Android 系统账号（v0.0.8） ----------------

  /// 启动系统账号监听：系统侧联系人/日历变化 → 去抖 300ms 拉取合并；并消费离线待同步标记。
  Future<void> startSystemAccountWatch() async {
    final bridge = SystemAccountBridge.instance;
    if (!bridge.isSupported) return;
    bridge.setOnSystemDataChanged(onSystemDataChanged);
    try {
      final st = await bridge.status();
      if (st.accountExists) {
        // v0.0.9：启动自愈（幂等）——刷新账号标签资源、修复日历显示名/可见性、按设置下发周期同步
        final minutes = await _syncIntervalMinutes();
        await bridge.ensureAccount(
          accountName: kSystemAccountName,
          periodSeconds: minutes * 60,
        );
      }
      final pending = await bridge.consumePending();
      if (pending) await _runSystemAccountSync();
      final settings = await AppDatabase.instance.allSettings();
      await setResidentBackgroundSyncEnabled(
        enabled: (settings['background_service_enabled'] ?? '1') != '0',
        minutes: await _syncIntervalMinutes(),
      );
    } catch (_) {}
  }

  /// v0.2.0：配置完成后不开应用也自动双向同步。
  /// Android 启用常驻前台服务 + ContentObserver + WorkManager 周期兜底；
  /// Windows 启用每 15 分钟的无界面计划任务。
  Future<void> setBackgroundServiceEnabled(bool enabled) async {
    await AppDatabase.instance.setSetting(
      'background_service_enabled', enabled ? '1' : '0');
    final minutes = await _syncIntervalMinutes();
    await setResidentBackgroundSyncEnabled(enabled: enabled, minutes: minutes);
    if (DesktopIntegration.isDesktop) {
      await DesktopIntegration.instance.setBackgroundService(enabled);
    }
  }

  Future<int> _syncIntervalMinutes() async {
    try {
      final raw = await AppDatabase.instance.getSetting('sync_interval_minutes', '15');
      return (int.tryParse(raw) ?? 15).clamp(15, 1440);
    } catch (_) {
      return 15;
    }
  }

  /// v0.0.9：手动修复系统账号（标签、日历名称/可见性、同步开关与周期），返回最新诊断状态。
  Future<SystemAccountStatus> repairSystemAccount() async {
    final bridge = SystemAccountBridge.instance;
    if (!bridge.isSupported) return const SystemAccountStatus(supported: false);
    // 先完成账号/日历修复并返回结果（不依赖数据库读取，避免慢 IO 阻塞修复反馈）
    final st = await bridge.ensureAccount(accountName: kSystemAccountName);
    // 再异步按当前设置下发周期同步（失败不影响修复结果）
    unawaited(_syncIntervalMinutes().then((minutes) => bridge.updatePeriodicSync(minutes)).catchError((_) {}));
    ref.invalidate(syncAccountsProvider);
    ref.read(syncRevisionProvider.notifier).state++;
    return st;
  }

  /// 系统侧数据变化回调（ContentObserver / SyncAdapter 通知，可能在任意 isolate 时刻触发）。
  /// v0.3.6：不再按「完成后 5 秒」丢弃通知（会把用户刚在系统通讯录做的增删改静默丢掉）；
  /// 自身写入回声已由原生 markSelfWrite/isSuppressed 拦截，这里仅对同步中的变更做有限重入，
  /// 既保证系统侧修改一定进入三方同步，也避免「同步 → 回声 → 再同步」无限链。
  void onSystemDataChanged(String area) {
    if (_syncing) {
      if (_sysAgainCount < 1) {
        _sysAgainCount++;
        _sysAgain = true;
      }
      return;
    }
    _sysDebounce?.cancel();
    _sysDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!_syncing) unawaited(_runSystemAccountSync());
    });
  }

  /// 仅同步系统账号（native 协议账户）：拉取合并系统侧变更 → 刷新 → 推送到 CalDAV/CardDAV。
  Future<void> _runSystemAccountSync() async {
    final accounts = (await AppDatabase.instance.getSyncAccounts())
        .where((a) => a['protocol'] == 'native' && (a['enabled'] as int? ?? 1) == 1)
        .toList();
    if (accounts.isEmpty) return;
    if (_syncing) {
      // v0.3.5：限制连续重入次数，防止异常回声导致首页一直处于同步中
      if (_sysAgainCount < 1) {
        _sysAgainCount++;
        _sysAgain = true;
      }
      return;
    }
    _syncing = true;
    _status.begin(phase: SyncPhase.system, message: '正在同步系统账号变更…');
    var localChanged = false;
    final messages = <String>[];
    try {
      var mode = 'realtime';
      try {
        mode = await AppDatabase.instance.getSetting('sync_mode', 'realtime');
      } catch (_) {}
      // v0.1.0：系统侧变更 → 本地 → 远端，实时广播阶段与逐源状态
      final report = await ref.read(syncHubProvider).run(
            includeSystem: true,
            includeRemote: mode != 'scheduled',
            importOther: false,
            onProgress: (m) {
              state = SyncState(running: true, message: m, lastRun: _lastRun);
            },
            onPhase: _onPhase,
            onSourceStart: _onSourceStart,
            onSourceDone: _onSourceDone,
          );
      localChanged = report.localChanged;
      messages.addAll(report.messages);
      _status.finish(
        message: messages.isEmpty ? null : messages.join('\n'),
        error: report.errors.isEmpty ? null : report.errors.join('；'),
        errorIsPartial: report.results.isNotEmpty,
      );
    } catch (e) {
      messages.add('$e');
      _status.finish(message: messages.join('\n'), error: '$e');
    } finally {
      _lastRun = DateTime.now();
      _syncing = false;
      _publish(_status.value);
      _refreshAfterSync(localChanged);
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
      if (_sysAgain) {
        _sysAgain = false;
        unawaited(_runSystemAccountSync());
      } else {
        _sysAgainCount = 0;
      }
    }
  }

  /// 接入系统账号（Android）：创建「神奇日程」系统账号与日历、写入本地 native 账户记录并完成首次同步。
  Future<SystemAccountSyncResult> enableSystemAccount({
    bool contacts = true,
    bool calendar = true,
    bool importOther = true,
  }) async {
    final db = AppDatabase.instance;
    final existing = (await db.getSyncAccounts())
        .where((a) => a['protocol'] == 'native' && a['provider'] == 'native')
        .toList();
    final id = existing.isNotEmpty ? existing.first['id'] as String : const Uuid().v4();
    await db.upsertSyncAccount({
      'id': id,
      'protocol': 'native',
      'provider': 'native',
      'display_name': existing.isNotEmpty
          ? (existing.first['display_name'] as String? ?? '系统账号 · 神奇日程')
          : '系统账号 · 神奇日程',
      'base_url': '',
      'username': '',
      'secret_ref': 'sync_secret_$id',
      'enabled': 1,
      'allow_self_signed': 1,
      'last_sync_at': existing.isNotEmpty ? existing.first['last_sync_at'] : null,
      'last_error': null,
    });
    final service = ref.read(systemAccountSyncProvider);
    final r = await service.enable(
      contacts: contacts,
      calendar: calendar,
      importOther: importOther,
    );
    if (r.ok) {
      await db.markSyncAccountSuccess(id, at: DateTime.now().millisecondsSinceEpoch);
      try {
        final minutes = await _syncIntervalMinutes();
        await SystemAccountBridge.instance.updatePeriodicSync(minutes);
        await setResidentBackgroundSyncEnabled(enabled: true, minutes: minutes);
      } catch (_) {}
    } else {
      await db.setSyncAccountError(id, r.error);
    }
    ref.read(syncRevisionProvider.notifier).state++;
    if (r.ok) {
      // 接入后立即把本地/系统数据推送到已配置的远端同步源
      unawaited(ref.read(syncHubProvider).run(
            includeSystem: false,
            includeRemote: true,
            importOther: false,
          ));
    }
    return r;
  }

  /// 手动触发一次系统账号同步（同步中心卡片「立即同步」/ 系统侧变更）。
  Future<SystemAccountSyncResult> syncSystemAccount() async {
    final db = AppDatabase.instance;
    final accounts = (await db.getSyncAccounts()).where((a) => a['protocol'] == 'native').toList();
    if (accounts.isEmpty) {
      return const SystemAccountSyncResult(error: '尚未接入系统账号');
    }
    final settings = await db.allSettings();
    _status.begin(phase: SyncPhase.system, message: '正在同步系统账号…', totalSources: 1);
    _status.sourceRunning('system', name: '系统账号 · 神奇日程');
    // v0.1.0：手动同步系统账号同时执行三方总线，保证远端与系统一致
    final report = await ref.read(syncHubProvider).run(
          includeSystem: true,
          includeRemote: true,
          importOther: (settings['system_account_import_other'] ?? '1') != '0',
          onPhase: _onPhase,
          onSourceStart: _onSourceStart,
          onSourceDone: _onSourceDone,
        );
    final result = report.system ?? const SystemAccountSyncResult(error: '系统账号同步未执行');
    _status.sourceDone('system', name: '系统账号 · 神奇日程', error: result.error);
    _status.finish(
      message: report.messages.isEmpty ? null : report.messages.join('\n'),
      error: report.errors.isEmpty ? result.error : report.errors.join('；'),
      errorIsPartial: report.results.isNotEmpty,
    );
    _lastRun = DateTime.now();
    ref.invalidate(syncAccountsProvider);
    ref.invalidate(calendarsProvider);
    ref.read(syncRevisionProvider.notifier).state++;
    unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    return result;
  }

  /// 移除系统账号（Android）：系统账号及其下联系人/日历数据被移除，本地数据保留。
  Future<void> removeSystemAccount() async {
    final db = AppDatabase.instance;
    final service = ref.read(systemAccountSyncProvider);
    await service.remove();
    final accounts = (await db.getSyncAccounts()).where((a) => a['protocol'] == 'native').toList();
    for (final a in accounts) {
      final id = a['id'] as String? ?? '';
      if (id.isNotEmpty) await db.deleteSyncAccount(id);
    }
    ref.read(syncRevisionProvider.notifier).state++;
  }

  /// v0.3.3：刷新系统通讯录其他账号的分账号缓存（排除「神奇通讯录」，仅写缓存，不推远程）。
  Future<int> importOtherAccountContacts() async {
    final service = ref.read(systemAccountSyncProvider);
    final n = await service.importOtherAccountContacts();
    if (n > 0) {
      ref.invalidate(syncAccountsProvider);
      ref.read(syncRevisionProvider.notifier).state++;
      triggerRealtime();
    }
    return n;
  }

  Future<void> openSystemAccountSettings() async {
    await SystemAccountBridge.instance.openAppSettings();
  }

  /// 应用差异审阅裁决，并把裁决结果同步到系统 ↔ 远端。
  Future<ConflictResolutionResult> resolveConflicts(ConflictChoice choice, {int? id}) async {
    final resolver = ref.read(conflictResolverProvider);
    final result = id == null
        ? await resolver.applyAll(choice)
        : await resolver.apply(id, choice).then((_) => const ConflictResolutionResult(applied: 1));
    ref.invalidate(pendingConflictsProvider);
    ref.invalidate(cacheStatsProvider);
    ref.read(syncRevisionProvider.notifier).state++;
    await syncAll();
    return result;
  }

  Future<void> syncOne(Map<String, Object?> account) async {
    if (_syncing) return;
    _syncing = true;
    final name = account['display_name']?.toString() ?? '远程同步源';
    final id = account['id']?.toString() ?? name;
    _status.begin(
      phase: SyncPhase.remote,
      message: '正在同步 $name…',
      totalSources: 1,
    );
    _status.sourceRunning(id, name: name, message: '正在同步 $name…');
    state = SyncState(running: true, message: '正在同步 $name…', lastRun: _lastRun);
    var localChanged = false;
    try {
      final result = await ref.read(syncEngineProvider).syncAccount(account);
      localChanged = _hasLocalChanges(result);
      // v0.3.8：单独同步某个远程源时，若拉取/合并使本地发生变化，必须再把变更回写到系统日历/通讯录，
      // 保证「远端改动 → 缓存 → 系统」的第三段不丢失。
      final protocol = account['protocol']?.toString() ?? '';
      if (protocol != 'native' && (result.pulled > 0 || result.merged > 0)) {
        try {
          final report = await ref.read(syncHubProvider).run(
                includeSystem: true,
                includeRemote: false,
                importOther: false,
                lock: false,
              );
          if (report.localChanged) localChanged = true;
        } catch (_) {}
      }
      _status.sourceDone(id, name: name, error: result.error,
          pulled: result.pulled, pushed: result.pushed);
      _status.finish(
        message: result.toString(),
        error: result.error,
        errorIsPartial: false,
      );
    } catch (e) {
      _status.sourceDone(id, name: name, error: '$e');
      _status.finish(message: '$name 同步失败：$e', error: '$e');
    } finally {
      _lastRun = DateTime.now();
      _syncing = false;
      _publish(_status.value);
      _refreshAfterSync(localChanged);
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    }
  }
}
