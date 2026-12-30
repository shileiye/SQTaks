import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:path_provider/path_provider.dart';

import '../database/app_database.dart';
import '../platform/system_account.dart';
import 'sync_engine.dart';
import 'sync_status.dart';
import 'system_account_sync.dart';

/// v0.0.9：一次「三方同步总线」运行的结果汇总。
///
/// 同步总线按固定阶段串行执行（不依赖账户插入顺序）：
/// A. 系统账号 ↔ 本地 SQLite 对账（拉取系统侧修改/删除并合并到本地，同时把本地变更写入系统账号）；
/// B. 每个远程同步源（CalDAV / CardDAV / WebDAV）↔ 本地增量同步；
/// C. 若 B 阶段产生了本地变化，再次执行 A，把远端变更写回系统账号；
/// D. 若 C 阶段系统侧仍有本地变化，再执行一次 B（最多 1 轮，避免无限循环）。
class SyncHubReport {
  final List<SyncResult> results;
  final List<String> messages;
  final List<String> errors;
  final SystemAccountSyncResult? system;
  final int systemRuns;
  final int pulled;
  final int pushed;
  final int conflicts;
  final int merged;

  /// 本次运行期间本地数据是否发生了变化（用于驱动界面 Provider 刷新）。
  final bool localChanged;

  const SyncHubReport({
    this.results = const [],
    this.messages = const [],
    this.errors = const [],
    this.system,
    this.systemRuns = 0,
    this.pulled = 0,
    this.pushed = 0,
    this.conflicts = 0,
    this.merged = 0,
    this.localChanged = false,
  });

  bool get ok => errors.isEmpty;

  @override
  String toString() => messages.isEmpty ? '无同步源' : messages.join('\n');
}

class SyncHub {
  SyncHub({
    SyncEngine? engine,
    AppDatabase? db,
    SystemAccountBridge? bridge,
    SystemAccountSyncService? systemService,
  })  : engine = engine ?? SyncEngine(),
        db = db ?? AppDatabase.instance,
        bridge = bridge ?? SystemAccountBridge.instance,
        systemService = systemService ??
            SystemAccountSyncService(
              bridge: bridge ?? SystemAccountBridge.instance,
              db: db ?? AppDatabase.instance,
            );

  final SyncEngine engine;
  final AppDatabase db;
  final SystemAccountBridge bridge;
  final SystemAccountSyncService systemService;

  /// 运行三方同步总线。[lock] 为 true 时使用应用支持目录下的文件锁串行化
  /// 跨 isolate / 跨引擎（前台、WorkManager、SyncAdapter 无界面引擎）的同步，避免并发写库。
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
  }) {
    Future<SyncHubReport> body() => _run(
          includeSystem: includeSystem,
          includeRemote: includeRemote,
          importOther: importOther,
          onProgress: onProgress,
          onPhase: onPhase,
          onSourceStart: onSourceStart,
          onSourceDone: onSourceDone,
        );
    if (!lock || kIsWeb) return body();
    return _withLock(body);
  }

  Future<SyncHubReport> _withLock(Future<SyncHubReport> Function() body) async {
    File? lockFile;
    try {
      final dir = await getApplicationSupportDirectory();
      final candidate = File('${dir.path}/sqtaks_sync.lock');
      final deadline = DateTime.now().add(const Duration(seconds: 180));
      var acquired = false;
      while (!acquired) {
        try {
          // O_CREAT|O_EXCL 原子创建锁文件：跨 isolate / 跨进程均有效（fcntl 文件锁在同进程内不互斥）
          await candidate.create(exclusive: true);
          acquired = true;
          lockFile = candidate;
        } on FileSystemException {
          // 崩溃遗留的陈旧锁：超过 3 分钟自动清理
          try {
            final stat = await candidate.stat();
            if (DateTime.now().difference(stat.modified) > const Duration(minutes: 3)) {
              await candidate.delete();
              continue;
            }
          } catch (_) {
            continue;
          }
          if (DateTime.now().isAfter(deadline)) {
            debugPrint('SyncHub lock wait timeout, running unlocked');
            lockFile = null;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
      }
    } catch (e) {
      // 锁不可用（测试环境无 path_provider、文件系统异常等）时降级为直接执行
      lockFile = null;
      debugPrint('SyncHub lock unavailable, running unlocked: $e');
    }
    final lock = lockFile;
    try {
      return await body();
    } finally {
      if (lock != null) {
        try {
          await lock.delete();
        } catch (_) {}
      }
    }
  }

  Future<SyncHubReport> _run({
    required bool includeSystem,
    required bool includeRemote,
    required bool importOther,
    void Function(String message)? onProgress,
    void Function(SyncPhase phase, String message)? onPhase,
    void Function(String sourceId, String name)? onSourceStart,
    void Function(String sourceId, String name, String? error, int pulled, int pushed)?
        onSourceDone,
  }) async {
    final settings = await db.allSettings();
    final accounts = await db.getSyncAccounts();
    final enabled = accounts
        .where((a) => (a['enabled'] as int? ?? 1) == 1)
        .toList();
    final nativeAcc = enabled.where((a) => a['protocol'] == 'native').firstOrNull;
    final remoteAccs = includeRemote
        ? enabled.where((a) => a['protocol'] != 'native').toList()
        : const <Map<String, Object?>>[];
    final systemOn = includeSystem && bridge.isSupported && nativeAcc != null;
    final contactsOn = (settings['system_account_contacts_enabled'] ?? '1') != '0';
    final calendarOn = (settings['system_account_calendar_enabled'] ?? '1') != '0';

    final results = <SyncResult>[];
    final messages = <String>[];
    final errors = <String>[];
    var systemResult = const SystemAccountSyncResult();
    var systemRuns = 0;
    var localChanged = false;
    var pulled = 0, pushed = 0, conflicts = 0, merged = 0;
    var remoteLocalChanged = false;

    Future<SystemAccountSyncResult> runSystem({required bool imp}) async {
      final msg = systemRuns == 0 ? '正在同步系统联系人与日历…' : '正在把远端变更写回系统账号…';
      final phase = systemRuns == 0 ? SyncPhase.system : SyncPhase.reconcile;
      onPhase?.call(phase, msg);
      onProgress?.call(msg);
      systemRuns++;
      final id = nativeAcc!['id'] as String;
      const sourceName = '系统账号 · 神奇日程';
      onSourceStart?.call('system', sourceName);
      SystemAccountSyncResult r;
      try {
        r = await systemService.sync(
          contacts: contactsOn,
          calendar: calendarOn,
          importOther: imp,
        );
      } catch (e) {
        r = SystemAccountSyncResult(error: '$e');
      }
      try {
        if (r.ok) {
          await db.markSyncAccountSuccess(id, at: DateTime.now().millisecondsSinceEpoch);
        } else {
          await db.setSyncAccountError(id, r.error);
        }
      } catch (e) {
        debugPrint('SyncHub mark native account failed: $e');
      }
      onSourceDone?.call('system', sourceName, r.error,
          r.contactsPulled + r.eventsPulled + r.imported,
          r.contactsPushed + r.eventsPushed);
      systemResult = r;
      if (r.localChanged) localChanged = true;
      messages.add(r.toString());
      if (!r.ok) errors.add('系统账号：${r.error}');
      return r;
    }

    Future<SyncResult> runRemote(Map<String, Object?> acc) async {
      final name = acc['display_name']?.toString() ?? '远程同步源';
      final sourceId = acc['id']?.toString() ?? name;
      onPhase?.call(SyncPhase.remote, '正在同步 $name…');
      onProgress?.call('正在同步 $name…');
      onSourceStart?.call(sourceId, name);
      SyncResult r;
      try {
        r = await engine.syncAccount(acc);
      } catch (e) {
        r = SyncResult(name, error: '$e');
      }
      onSourceDone?.call(sourceId, name, r.error, r.pulled, r.pushed);
      results.add(r);
      pulled += r.pulled;
      pushed += r.pushed;
      conflicts += r.conflicts;
      merged += r.merged;
      if (r.pulled > 0 || r.conflicts > 0 || r.merged > 0) {
        remoteLocalChanged = true;
        localChanged = true;
      }
      messages.add(r.toString());
      if (!r.ok) errors.add('${r.accountName}：${r.error}');
      return r;
    }

    // A. 系统 ↔ 本地
    if (systemOn) {
      await runSystem(imp: importOther);
    }

    // B. 远端 ↔ 本地
    for (final acc in remoteAccs) {
      await runRemote(acc);
    }

    // C. 远端导致本地变化 → 推回系统账号
    if (systemOn && remoteLocalChanged) {
      final s2 = await runSystem(imp: false);
      // D. 系统侧在本轮又有变化 → 最多再做一次远端同步，保证收敛
      if (s2.localChanged && remoteAccs.isNotEmpty) {
        for (final acc in remoteAccs) {
          await runRemote(acc);
        }
      }
    }

    // v0.3.8：系统与远端两侧删除都已完成传播后，清理本地墓碑，避免残留已删条目。
    try {
      await db.purgeDeletedItems();
    } catch (e) {
      debugPrint('SyncHub purge deleted items failed: $e');
    }

    return SyncHubReport(
      results: results,
      messages: messages,
      errors: errors,
      system: systemRuns > 0 ? systemResult : null,
      systemRuns: systemRuns,
      pulled: pulled,
      pushed: pushed,
      conflicts: conflicts,
      merged: merged,
      localChanged: localChanged,
    );
  }
}
