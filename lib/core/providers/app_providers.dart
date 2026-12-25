import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../database/app_database.dart';
import '../models/address_book.dart';
import '../models/contact.dart';
import '../models/schedule_item.dart';
import '../notifications/notification_service.dart';
import '../sync/auto_sync_scheduler.dart';
import '../sync/contact_schedule_sync.dart';
import '../sync/sync_engine.dart';
import '../sync/sync_hub.dart';
import '../sync/system_contact_sync.dart';
import '../sync/system_account_sync.dart';
import '../platform/system_account.dart';

final dbProvider = Provider<AppDatabase>((ref) => AppDatabase.instance);
final syncEngineProvider = Provider<SyncEngine>((ref) => SyncEngine());
/// v0.0.9：三方同步总线（系统 ↔ 本地 ↔ 远端）；复用注入的 SyncEngine 与系统账号服务便于测试。
final syncHubProvider = Provider<SyncHub>((ref) => SyncHub(
      engine: ref.read(syncEngineProvider),
      systemService: ref.read(systemAccountSyncProvider),
    ));
final systemContactSyncProvider =
    Provider<SystemContactSyncService>((ref) => SystemContactSyncService());
final systemAccountSyncProvider =
    Provider<SystemAccountSyncService>((ref) => SystemAccountSyncService());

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

/// 同步版本号：每次同步/本地变更后递增，驱动所有数据 Provider 刷新。
final syncRevisionProvider = StateProvider<int>((ref) => 0);

final settingsProvider = AsyncNotifierProvider<SettingsNotifier, Map<String, String>>(SettingsNotifier.new);

class SettingsNotifier extends AsyncNotifier<Map<String, String>> {
  @override
  Future<Map<String, String>> build() => AppDatabase.instance.allSettings();
}

final themeIdProvider = FutureProvider<String>((ref) async =>
    AppDatabase.instance.getSetting('theme_id', 'clear_sky'));

final themeModeProvider = FutureProvider<String>((ref) async =>
    AppDatabase.instance.getSetting('brightness', 'system'));

final weekStartProvider = FutureProvider<int>((ref) async =>
    int.tryParse(await AppDatabase.instance.getSetting('week_start', '1')) ?? 1);

final calendarsProvider = FutureProvider<List<Map<String, Object?>>>((ref) async {
  return AppDatabase.instance.getCalendars();
});

/// 数据刷新桥接：内容 revision 变化时通过 invalidate（refresh 语义）刷新数据 Provider，
/// 保留旧值直到新数据返回，避免整页回退到骨架屏打断用户操作。
final dataRefreshBridgeProvider = Provider<void>((ref) {
  ref.listen<int>(syncRevisionProvider, (prev, next) {
    if (prev == next) return;
    ref.invalidate(calendarsProvider);
    ref.invalidate(itemsProvider);
    ref.invalidate(contactsProvider);
    ref.invalidate(addressBooksProvider);
    ref.invalidate(syncAccountsProvider);
  });
});

final visibleCalendarIdsProvider = Provider<List<String>>((ref) {
  final cals = ref.watch(calendarsProvider).value ?? [];
  return cals.where((c) => (c['visible'] as int? ?? 1) == 1).map((c) => c['id'] as String).toList();
});

final itemsProvider = FutureProvider<List<ScheduleItem>>((ref) async {
  return AppDatabase.instance.getItems();
});

final contactsProvider = FutureProvider<List<Contact>>((ref) async {
  return AppDatabase.instance.getContacts();
});

/// 通讯录（本地 / 系统 / CardDAV 地址簿）列表，含别名、只读标记与启用状态。
final addressBooksProvider = FutureProvider<List<Map<String, Object?>>>((ref) async {
  return AppDatabase.instance.getAddressBooks();
});

/// 可见通讯录：已禁用的远程通讯录不同步、不显示（仅在同步中心管理开关）。
final visibleAddressBooksProvider = Provider<List<Map<String, Object?>>>((ref) {
  final books = ref.watch(addressBooksProvider).value ?? const <Map<String, Object?>>[];
  return books.where((b) => (b['enabled'] as int? ?? 1) == 1).toList();
});

/// 可见联系人：仅属于已禁用通讯录的联系人不显示；仍属于任一启用通讯录（或无归属）的正常显示。
final visibleContactsProvider = Provider<List<Contact>>((ref) {
  final contacts = ref.watch(contactsProvider).value ?? const <Contact>[];
  final books = ref.watch(addressBooksProvider).value;
  if (books == null) return contacts;
  final enabled = books
      .where((b) => (b['enabled'] as int? ?? 1) == 1)
      .map((b) => b['id'] as String)
      .toSet();
  return contacts.where((c) => c.bookIds.isEmpty || c.bookIds.any(enabled.contains)).toList();
});

final syncAccountsProvider = FutureProvider<List<Map<String, Object?>>>((ref) async {
  return AppDatabase.instance.getSyncAccounts();
});

/// 同步源管理动作（当前仅重命名显示名，不改地址与密钥）。
final syncAccountActionsProvider = Provider<SyncAccountActions>((ref) => SyncAccountActions(ref));

class SyncAccountActions {
  final Ref ref;
  SyncAccountActions(this.ref);

  Future<bool> rename(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    final value = trimmed.length > 40 ? trimmed.substring(0, 40) : trimmed;
    await AppDatabase.instance.updateSyncAccountName(id, value);
    ref.read(syncRevisionProvider.notifier).state++;
    return true;
  }
}

/// 同步操作控制器：串行执行、实时防抖同步并刷新相关 Provider。
final syncControllerProvider = NotifierProvider<SyncController, SyncState>(SyncController.new);

class SyncState {
  final bool running;
  final String? message;
  final DateTime? lastRun;
  const SyncState({this.running = false, this.message, this.lastRun});
}

class SyncController extends Notifier<SyncState> {
  Timer? _timer;
  final List<Future<void> Function()> _preTasks = [];
  bool _realtimeBusy = false;
  bool _realtimeAgain = false;
  bool _syncing = false;
  Timer? _sysDebounce;
  bool _sysAgain = false;

  @override
  SyncState build() {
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

  Future<void> _runRealtime() async {
    if (_realtimeBusy) {
      _realtimeAgain = true;
      return;
    }
    _realtimeBusy = true;
    _syncing = true;
    state = SyncState(running: true, message: '正在实时同步…', lastRun: state.lastRun);
    final messages = <String>[];
    var localChanged = false;
    try {
      await _drainPreTasks(messages);
      // v0.0.9：统一走三方同步总线（本地修改 → 系统账号 + 远端，顺序固定）
      final report = await ref.read(syncHubProvider).run(
            includeSystem: true,
            includeRemote: true,
            importOther: false,
            onProgress: (m) {
              state = SyncState(running: true, message: m, lastRun: state.lastRun);
            },
          );
      localChanged = report.localChanged;
      messages.addAll(report.messages);
      if (report.messages.isEmpty) messages.add('没有已启用的同步源');
    } catch (e) {
      messages.add('$e');
    } finally {
      _syncing = false;
      _realtimeBusy = false;
      state = SyncState(
        running: _realtimeAgain,
        message: messages.isEmpty ? null : messages.join('\n'),
        lastRun: DateTime.now(),
      );
      _refreshAfterSync(localChanged);
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
      if (_realtimeAgain) {
        _realtimeAgain = false;
        unawaited(_runRealtime());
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
    state = SyncState(running: true, message: '正在同步…', lastRun: state.lastRun);
    final messages = <String>[];
    var localChanged = false;
    try {
      await _drainPreTasks(messages);
      // v0.0.9：全量同步 = 三方同步总线（系统 → 远端 → 系统回写 → 收敛）
      final report = await ref.read(syncHubProvider).run(
            includeSystem: true,
            includeRemote: true,
            importOther: true,
            onProgress: (m) {
              state = SyncState(running: true, message: m, lastRun: state.lastRun);
            },
          );
      localChanged = report.localChanged;
      messages.addAll(report.messages);
      if (report.messages.isEmpty) messages.add('没有已启用的同步源');
      state = SyncState(running: false, message: messages.join('\n'), lastRun: DateTime.now());
    } catch (e) {
      messages.add('$e');
      state = SyncState(running: false, message: messages.join('\n'), lastRun: DateTime.now());
    } finally {
      _syncing = false;
      _refreshAfterSync(localChanged);
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    }
  }

  /// 同步手机系统通讯录：系统 ↔ 软件（随后触发 CardDAV 实时同步，使系统联系人进入云端）。
  Future<SystemContactSyncResult> syncSystemContacts() async {
    final result = await ref.read(systemContactSyncProvider).sync();
    if (result.ok) {
      ref.read(syncRevisionProvider.notifier).state++;
      triggerRealtime();
    }
    return result;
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
    } catch (_) {}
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
  void onSystemDataChanged(String area) {
    _sysDebounce?.cancel();
    _sysDebounce = Timer(const Duration(milliseconds: 300), () {
      unawaited(_runSystemAccountSync());
    });
  }

  /// 仅同步系统账号（native 协议账户）：拉取合并系统侧变更 → 刷新 → 推送到 CalDAV/CardDAV。
  Future<void> _runSystemAccountSync() async {
    final accounts = (await AppDatabase.instance.getSyncAccounts())
        .where((a) => a['protocol'] == 'native' && (a['enabled'] as int? ?? 1) == 1)
        .toList();
    if (accounts.isEmpty) return;
    if (_syncing) {
      _sysAgain = true;
      return;
    }
    _syncing = true;
    var localChanged = false;
    final messages = <String>[];
    try {
      var mode = 'realtime';
      try {
        mode = await AppDatabase.instance.getSetting('sync_mode', 'realtime');
      } catch (_) {}
      // v0.0.9：系统侧变更 → 本地 → 远端（实时模式下同一次总线完成；定时模式等待下个周期）
      final report = await ref.read(syncHubProvider).run(
            includeSystem: true,
            includeRemote: mode != 'scheduled',
            importOther: false,
            onProgress: (m) {
              state = SyncState(running: true, message: m, lastRun: state.lastRun);
            },
          );
      localChanged = report.localChanged;
      messages.addAll(report.messages);
    } catch (e) {
      messages.add('$e');
    } finally {
      _syncing = false;
      state = SyncState(
        running: false,
        message: messages.isEmpty ? state.message : messages.join('\n'),
        lastRun: DateTime.now(),
      );
      _refreshAfterSync(localChanged);
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
      if (_sysAgain) {
        _sysAgain = false;
        unawaited(_runSystemAccountSync());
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
        await SystemAccountBridge.instance.updatePeriodicSync(await _syncIntervalMinutes());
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
    // v0.0.9：手动同步系统账号同时执行三方总线，保证远端与系统一致
    final report = await ref.read(syncHubProvider).run(
          includeSystem: true,
          includeRemote: true,
          importOther: (settings['system_account_import_other'] ?? '1') != '0',
        );
    ref.invalidate(syncAccountsProvider);
    ref.invalidate(calendarsProvider);
    ref.read(syncRevisionProvider.notifier).state++;
    unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    return report.system ?? const SystemAccountSyncResult(error: '系统账号同步未执行');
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

  /// 显式导入系统通讯录中其他账号的联系人（写入神奇日程账号，随后推送到 CardDAV）。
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

  Future<void> syncOne(Map<String, Object?> account) async {
    if (_syncing) return;
    _syncing = true;
    state = SyncState(
        running: true, message: '正在同步 ${account['display_name']}…', lastRun: state.lastRun);
    var localChanged = false;
    try {
      final result = await ref.read(syncEngineProvider).syncAccount(account);
      localChanged = _hasLocalChanges(result);
      state = SyncState(running: false, message: result.toString(), lastRun: DateTime.now());
    } finally {
      _syncing = false;
      _refreshAfterSync(localChanged);
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    }
  }
}

final itemActionsProvider = Provider<ItemActions>((ref) => ItemActions(ref));

class ItemActions {
  final Ref ref;
  ItemActions(this.ref);

  Future<void> save(ScheduleItem item) async {
    await AppDatabase.instance.saveItem(item);
    ref.read(syncRevisionProvider.notifier).state++;
    // 通知重排在后台合并执行，不阻塞保存交互
    unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    // 本地修改立即生效；随后实时推送到 CalDAV / WebDAV 等远端，保证多端一致
    ref.read(syncControllerProvider.notifier).triggerRealtime();
  }

  Future<void> toggleDone(ScheduleItem item) async {
    await AppDatabase.instance.toggleDone(item);
    ref.read(syncRevisionProvider.notifier).state++;
    ref.read(syncControllerProvider.notifier).triggerRealtime();
  }

  Future<void> delete(String uid) async {
    await AppDatabase.instance.deleteItem(uid);
    ref.read(syncRevisionProvider.notifier).state++;
    unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    ref.read(syncControllerProvider.notifier).triggerRealtime();
  }

  Future<void> updateSetting(String key, String value) async {
    await AppDatabase.instance.setSetting(key, value);
    ref.invalidate(settingsProvider);
    ref.invalidate(themeIdProvider);
    ref.invalidate(themeModeProvider);
    ref.invalidate(weekStartProvider);
    if (key == 'notifications_enabled' && value == '1') {
      await NotificationService.instance.scheduleUpcomingAlarms();
    }
    // v0.0.9：同步间隔 / 自动同步开关变化后，同步重排后台周期任务与系统账号周期
    if (key == 'sync_interval_minutes' || key == 'auto_sync_enabled') {
      try {
        final settings = await AppDatabase.instance.allSettings();
        final minutes = (int.tryParse(settings['sync_interval_minutes'] ?? '15') ?? 15).clamp(15, 1440);
        final enabled = (settings['auto_sync_enabled'] ?? '1') != '0';
        unawaited(NotificationService.instance
            .updateBackgroundSync(minutes: minutes, enabled: enabled));
        if (SystemAccountBridge.instance.isSupported) {
          unawaited(SystemAccountBridge.instance.updatePeriodicSync(minutes));
        }
      } catch (_) {}
    }
  }
}

final calendarActionsProvider = Provider<CalendarActions>((ref) => CalendarActions(ref));

/// 日历清单（清单=日历图层）完整增删改：
/// 本地 SQLite 立即生效并刷新界面；远端 CalDAV 集合的元数据操作排入实时同步队列。
class CalendarActions {
  final Ref ref;
  CalendarActions(this.ref);
  static const _uuid = Uuid();

  void _refresh() {
    ref.read(syncRevisionProvider.notifier).state++;
  }

  Future<void> toggleVisible(String id, bool visible) async {
    await AppDatabase.instance.setCalendarVisible(id, visible);
    _refresh();
  }

  Future<String> create({
    required String name,
    String colorHex = '#2563EB',
    String kind = 'event',
    Map<String, Object?>? syncAccount,
  }) async {
    final id = syncAccount != null ? 'caldav_${_uuid.v4()}' : 'local_${_uuid.v4()}';
    final now = DateTime.now().millisecondsSinceEpoch;
    await AppDatabase.instance.upsertCalendar({
      'id': id,
      'name': name,
      'color_hex': colorHex,
      'kind': kind,
      'source_type': syncAccount != null ? 'caldav' : 'local',
      'source_account': syncAccount?['id'],
      'external_url': null,
      'visible': 1,
      'sync_enabled': 1,
      'last_synced_at': syncAccount == null ? now : null,
      'sort_order': await AppDatabase.instance.nextCalendarSortOrder(),
    });
    _refresh();
    if (syncAccount != null) {
      final account = Map<String, Object?>.from(syncAccount);
      ref.read(syncControllerProvider.notifier).triggerRealtime(beforeSync: () async {
        final engine = ref.read(syncEngineProvider);
        try {
          final url = await engine.createRemoteCalendar(account, id, name, colorHex, kind: kind);
          if (url != null) {
            await AppDatabase.instance.updateCalendarFields(id, {
              'external_url': url,
              'last_synced_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
        } catch (_) {
          // 远端创建失败时降级为本地清单，避免留下无法同步的悬挂记录
          await AppDatabase.instance.updateCalendarFields(id, {
            'source_type': 'local',
            'source_account': null,
          });
          rethrow;
        } finally {
          ref.read(syncRevisionProvider.notifier).state++;
        }
      });
    }
    return id;
  }

  Future<void> rename(String id, String name, String oldName) async {
    await AppDatabase.instance.updateCalendarFields(id, {'name': name});
    _refresh();
    final cal = await AppDatabase.instance.getCalendar(id);
    await _propagateMeta(cal, oldName: oldName);
  }

  Future<void> recolor(String id, String colorHex) async {
    await AppDatabase.instance.updateCalendarFields(id, {'color_hex': colorHex});
    _refresh();
    final cal = await AppDatabase.instance.getCalendar(id);
    await _propagateMeta(cal);
  }

  /// 长按拖动排序：按传入顺序持久化日历清单 sort_order（仅影响本机展示顺序）。
  Future<void> reorder(List<String> orderedIds) async {
    await AppDatabase.instance.reorderCalendars(orderedIds);
    _refresh();
  }

  /// 设置本地别名（仅影响本机展示，不改动远端 displayname）；传空清除别名。
  Future<void> setAlias(String id, String alias) async {
    final trimmed = alias.trim();
    await AppDatabase.instance
        .updateCalendarFields(id, {'alias': trimmed.isEmpty ? null : trimmed});
    _refresh();
  }

  Future<void> _propagateMeta(Map<String, Object?>? cal, {String? oldName}) async {
    if (cal == null) return;
    final url = cal['external_url'] as String?;
    final accountId = cal['source_account'] as String?;
    if (cal['source_type'] != 'caldav' || accountId == null || url == null || url.isEmpty) return;
    final accounts = await AppDatabase.instance.getSyncAccounts();
    final account = accounts.where((a) => a['id'] == accountId).firstOrNull;
    if (account == null) return;
    final name = cal['name'] as String?;
    final color = cal['color_hex'] as String?;
    ref.read(syncControllerProvider.notifier).triggerRealtime(beforeSync: () async {
      final engine = ref.read(syncEngineProvider);
      await engine.updateRemoteCalendar(
        account,
        url,
        name: name ?? oldName,
        colorHex: color,
      );
    });
  }

  Future<void> delete(String id) async {
    final cal = await AppDatabase.instance.getCalendar(id);
    if (cal == null) return;
    if (id == ContactScheduleSync.birthdayCalendarId) {
      throw StateError('「生日与纪念日」为联系人同步专用日历，不能删除');
    }
    await AppDatabase.instance.deleteCalendar(id);
    _refresh();
    final url = cal['external_url'] as String?;
    final accountId = cal['source_account'] as String?;
    if (cal['source_type'] == 'caldav' && accountId != null && url != null && url.isNotEmpty) {
      final accounts = await AppDatabase.instance.getSyncAccounts();
      final account = accounts.where((a) => a['id'] == accountId).firstOrNull;
      if (account != null) {
        ref.read(syncControllerProvider.notifier).triggerRealtime(beforeSync: () async {
          await ref.read(syncEngineProvider).deleteRemoteCalendar(account, url);
        });
      }
    }
  }
}

final contactActionsProvider = Provider<ContactActions>((ref) => ContactActions(ref));

/// 联系人操作：本地立即生效并按开关对账生成/移除「生日与纪念日」日程事件，
/// 随后通过 CardDAV 实时同步到服务端。
class ContactActions {
  final Ref ref;
  ContactActions(this.ref);

  void _refresh() {
    ref.read(syncRevisionProvider.notifier).state++;
  }

  /// 保存联系人。[bookIds] 非空时同时精确设置其所属通讯录（编辑/新建弹窗使用）：
  /// - 仅接受启用中的可写通讯录（本地新建通讯录与可写 CardDAV）；系统通讯录、只读或已禁用的远程通讯录保持原归属不被移除；
  /// - 目标集合为空时回落到本地通讯录；取消勾选的远程通讯录会从远端删除该 vCard。
  Future<void> save(Contact contact, {Set<String>? bookIds}) async {
    final existing = await AppDatabase.instance.getContactByUid(contact.uid);
    final isNew = existing == null;
    final toSave = isNew
        ? contact
        : contact.copyWith(updatedAt: DateTime.now().toUtc());
    await AppDatabase.instance.saveContact(toSave);
    final uid = toSave.uid;
    var membershipsChanged = false;
    final removedBooks = <String>{};
    if (isNew || bookIds != null) {
      final current = isNew
          ? <String>{}
          : (await AppDatabase.instance.getContactBookIds(uid)).toSet();
      if (bookIds == null) {
        // 新建联系人默认归属「本地通讯录」，可再同步到其它本地/远程通讯录
        await AppDatabase.instance.addContactToBook(uid, AddressBook.localDefaultId);
        membershipsChanged = true;
      } else {
        final books = await AppDatabase.instance.getAddressBooks();
        final target = <String>{};
        for (final b in books) {
          final id = b['id'] as String;
          final isRemote = b['kind'] == 'carddav';
          final readOnly = isRemote && (b['read_only'] as int? ?? 0) == 1;
          final enabled = (b['enabled'] as int? ?? 1) == 1;
          final isSystem = b['kind'] == 'system';
          if (bookIds.contains(id) && enabled && !readOnly && !isSystem) {
            target.add(id);
          } else if (current.contains(id) && (isSystem || readOnly || (isRemote && !enabled))) {
            // 不可在此处调整的归属：沿用原状态，避免误移除
            target.add(id);
          }
        }
        if (target.isEmpty) target.add(AddressBook.localDefaultId);
        final removed = current.difference(target);
        final added = target.difference(current);
        if (removed.isNotEmpty || added.isNotEmpty) {
          await AppDatabase.instance.setContactBooks(uid, target);
          membershipsChanged = true;
          removedBooks.addAll(removed);
        }
      }
    }
    await ContactScheduleSync.reconcile();
    _refresh();
    unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    if (removedBooks.isNotEmpty) {
      unawaited(_removeFromRemoteBooks(uid, removedBooks));
    }
    if (membershipsChanged) {
      await _triggerMembershipSync();
    } else {
      ref.read(syncControllerProvider.notifier).triggerRealtime();
    }
  }

  /// 单个联系人：将所属通讯录替换为目标集合（增删归属，远程通讯录自动推送/删除）。
  Future<void> setBooks(Contact contact, Set<String> targetBookIds) async {
    final current = (await AppDatabase.instance.getContactBookIds(contact.uid)).toSet();
    final books = await AppDatabase.instance.getAddressBooks();
    final writable = <String>{};
    for (final b in books) {
      final id = b['id'] as String;
      if (!targetBookIds.contains(id)) continue;
      if (b['kind'] == 'carddav' && (b['read_only'] as int? ?? 0) == 1) continue;
      writable.add(id);
    }
    final removed = current.difference(writable);
    final added = writable.difference(current);
    await AppDatabase.instance.setContactBooks(contact.uid, writable);
    if (removed.isEmpty && added.isEmpty) return;
    _refresh();
    unawaited(_removeFromRemoteBooks(contact.uid, removed));
    await _triggerMembershipSync();
  }

  /// 显式同步到通讯录：实时模式走 300ms 防抖推送；定时模式下也立即触发一次同步，
  /// 保证「同步到通讯录」的用户操作立即生效。
  Future<void> _triggerMembershipSync() async {
    var mode = 'realtime';
    try {
      mode = await AppDatabase.instance.getSetting('sync_mode', 'realtime');
    } catch (_) {}
    ref.read(syncControllerProvider.notifier).triggerRealtime();
    if (mode == 'scheduled') {
      unawaited(ref.read(syncControllerProvider.notifier).syncAll());
    }
  }

  /// 批量联系人：添加到指定通讯录（保留原有归属），随后同步推送到目标远程通讯录。
  Future<int> addToBooks(List<Contact> contacts, Set<String> bookIds) async {
    if (contacts.isEmpty || bookIds.isEmpty) return 0;
    final books = await AppDatabase.instance.getAddressBooks();
    final writable = <String>{};
    for (final b in books) {
      final id = b['id'] as String;
      if (!bookIds.contains(id)) continue;
      if (b['kind'] == 'carddav' && (b['read_only'] as int? ?? 0) == 1) continue;
      writable.add(id);
    }
    if (writable.isEmpty) return 0;
    var changed = 0;
    for (final c in contacts) {
      final current = (await AppDatabase.instance.getContactBookIds(c.uid)).toSet();
      final missing = writable.difference(current);
      if (missing.isEmpty) continue;
      await AppDatabase.instance.addContactsToBooks([c.uid], missing);
      changed++;
    }
    if (changed > 0) {
      _refresh();
      await _triggerMembershipSync();
    }
    return changed;
  }

  Future<void> _removeFromRemoteBooks(String uid, Set<String> bookIds) async {
    if (bookIds.isEmpty) return;
    final books = await AppDatabase.instance.getAddressBooks();
    final accounts = await AppDatabase.instance.getSyncAccounts();
    final engine = ref.read(syncEngineProvider);
    for (final bookId in bookIds) {
      final book = books.where((b) => b['id'] == bookId).firstOrNull;
      if (book == null || book['kind'] != 'carddav') continue;
      final account = accounts.where((a) => a['id'] == book['account_id']).firstOrNull;
      if (account == null) continue;
      try {
        await engine.removeContactFromRemoteBook(account, bookId, uid);
      } catch (_) {}
    }
  }

  Future<void> setSyncBirthday(Contact contact, bool enabled) async {
    final latest = await AppDatabase.instance.getContactByUid(contact.uid) ?? contact;
    await AppDatabase.instance.saveContact(latest.copyWith(
      syncBirthday: enabled,
      updatedAt: DateTime.now().toUtc(),
    ));
    await ContactScheduleSync.reconcile();
    _refresh();
    ref.read(syncControllerProvider.notifier).triggerRealtime();
  }

  Future<void> setSyncEvents(Contact contact, bool enabled) async {
    final latest = await AppDatabase.instance.getContactByUid(contact.uid) ?? contact;
    await AppDatabase.instance.saveContact(latest.copyWith(
      syncEvents: enabled,
      updatedAt: DateTime.now().toUtc(),
    ));
    await ContactScheduleSync.reconcile();
    _refresh();
    ref.read(syncControllerProvider.notifier).triggerRealtime();
  }

  Future<void> delete(Contact contact) async {
    await AppDatabase.instance.deleteContact(contact.uid);
    await ContactScheduleSync.reconcile();
    _refresh();
    unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    ref.read(syncControllerProvider.notifier).triggerRealtime();
  }

  /// 批量删除联系人：软删除本地记录并清理生日/纪念日生成日程；
  /// 所属 CardDAV 资源由随后的同步从远端删除；不主动删除手机系统通讯录中的联系人。
  Future<int> deleteMany(List<Contact> contacts) async {
    var removed = 0;
    for (final c in contacts) {
      final existing = await AppDatabase.instance.getContactByUid(c.uid);
      if (existing == null || existing.deleted) continue;
      await AppDatabase.instance.deleteContact(c.uid);
      removed++;
    }
    if (removed == 0) return 0;
    await ContactScheduleSync.reconcile();
    _refresh();
    unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    ref.read(syncControllerProvider.notifier).triggerRealtime();
    return removed;
  }
}

final addressBookActionsProvider = Provider<AddressBookActions>((ref) => AddressBookActions(ref));

/// 通讯录（地址簿）管理：设置别名、修改颜色等本地元数据。
class AddressBookActions {
  final Ref ref;
  AddressBookActions(this.ref);
  static const _uuid = Uuid();

  void _refresh() => ref.read(syncRevisionProvider.notifier).state++;

  Future<void> setAlias(String id, String alias) async {
    await AppDatabase.instance.setAddressBookAlias(id, alias);
    _refresh();
  }

  /// 新建本地通讯录（清单），排在现有通讯录末尾。
  Future<String> createLocal({
    required String name,
    String colorHex = '#2563EB',
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw ArgumentError('通讯录名称不能为空');
    final id = 'local_${_uuid.v4()}';
    final now = DateTime.now().millisecondsSinceEpoch;
    await AppDatabase.instance.upsertAddressBook({
      'id': id,
      'name': trimmed,
      'alias': null,
      'color_hex': colorHex,
      'kind': 'local',
      'account_id': null,
      'url': null,
      'read_only': 0,
      'enabled': 1,
      'last_synced_at': null,
      'created_at': now,
      'sort_order': await AppDatabase.instance.nextAddressBookSortOrder(),
    });
    _refresh();
    return id;
  }

  Future<void> renameLocal(String id, String name) async {
    if (await AppDatabase.instance.renameLocalAddressBook(id, name)) _refresh();
  }

  Future<void> recolor(String id, String colorHex) async {
    if (await AppDatabase.instance.recolorAddressBook(id, colorHex)) _refresh();
  }

  /// 删除本地通讯录：仅解除归属，失去全部归属的联系人回归本地通讯录。
  Future<bool> delete(String id) async {
    final ok = await AppDatabase.instance.deleteAddressBook(id);
    if (ok) _refresh();
    return ok;
  }

  /// 启用/禁用远程通讯录（仅本地同步设置；禁用后不同步且不显示）。
  Future<void> setEnabled(String id, bool enabled) async {
    await AppDatabase.instance.setAddressBookEnabled(id, enabled);
    _refresh();
  }

  /// 长按拖动排序：持久化通讯录展示顺序。
  Future<void> reorder(List<String> orderedIds) async {
    await AppDatabase.instance.reorderAddressBooks(orderedIds);
    _refresh();
  }
}
