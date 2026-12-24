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
import '../sync/system_contact_sync.dart';

final dbProvider = Provider<AppDatabase>((ref) => AppDatabase.instance);
final syncEngineProvider = Provider<SyncEngine>((ref) => SyncEngine());
final systemContactSyncProvider =
    Provider<SystemContactSyncService>((ref) => SystemContactSyncService());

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
  ref.watch(syncRevisionProvider);
  return AppDatabase.instance.getCalendars();
});

final visibleCalendarIdsProvider = Provider<List<String>>((ref) {
  final cals = ref.watch(calendarsProvider).value ?? [];
  return cals.where((c) => (c['visible'] as int? ?? 1) == 1).map((c) => c['id'] as String).toList();
});

final itemsProvider = FutureProvider<List<ScheduleItem>>((ref) async {
  ref.watch(syncRevisionProvider);
  return AppDatabase.instance.getItems();
});

final contactsProvider = FutureProvider<List<Contact>>((ref) async {
  ref.watch(syncRevisionProvider);
  return AppDatabase.instance.getContacts();
});

/// 通讯录（本地 / 系统 / CardDAV 地址簿）列表，含别名与只读标记。
final addressBooksProvider = FutureProvider<List<Map<String, Object?>>>((ref) async {
  ref.watch(syncRevisionProvider);
  return AppDatabase.instance.getAddressBooks();
});

final syncAccountsProvider = FutureProvider<List<Map<String, Object?>>>((ref) async {
  ref.watch(syncRevisionProvider);
  return AppDatabase.instance.getSyncAccounts();
});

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

  @override
  SyncState build() {
    ref.onDispose(() => _timer?.cancel());
    return const SyncState();
  }

  void _invalidateAll() {
    ref.read(syncRevisionProvider.notifier).state++;
  }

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
    final engine = ref.read(syncEngineProvider);
    final messages = <String>[];
    try {
      await _drainPreTasks(messages);
      final accounts = await AppDatabase.instance.getSyncAccounts();
      final enabled = accounts.where((a) => (a['enabled'] as int? ?? 1) == 1).toList();
      for (final acc in enabled) {
        final protocol = acc['protocol'] as String? ?? '';
        if (protocol == 'native') continue;
        final r = await engine.syncAccount(acc);
        messages.add(r.toString());
      }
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
      _invalidateAll();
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
    try {
      await _drainPreTasks(messages);
      final result = await ref.read(syncEngineProvider).syncAll();
      messages.add(result.toString());
      state = SyncState(running: false, message: messages.join('\n'), lastRun: DateTime.now());
    } finally {
      _syncing = false;
      _invalidateAll();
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

  Future<void> syncOne(Map<String, Object?> account) async {
    if (_syncing) return;
    _syncing = true;
    state = SyncState(
        running: true, message: '正在同步 ${account['display_name']}…', lastRun: state.lastRun);
    try {
      final result = await ref.read(syncEngineProvider).syncAccount(account);
      state = SyncState(running: false, message: result.toString(), lastRun: DateTime.now());
    } finally {
      _syncing = false;
      _invalidateAll();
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
    await NotificationService.instance.scheduleUpcomingAlarms();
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
    await NotificationService.instance.scheduleUpcomingAlarms();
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

  Future<void> save(Contact contact) async {
    final isNew = contact.id == null;
    final toSave = isNew
        ? contact
        : contact.copyWith(updatedAt: DateTime.now().toUtc());
    await AppDatabase.instance.saveContact(toSave);
    if (isNew) {
      // 新建联系人默认归属「本地通讯录」，可再同步到其它本地/远程通讯录
      await AppDatabase.instance.addContactToBook(toSave.uid, AddressBook.localDefaultId);
    }
    await ContactScheduleSync.reconcile();
    _refresh();
    await NotificationService.instance.scheduleUpcomingAlarms();
    ref.read(syncControllerProvider.notifier).triggerRealtime();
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
    await NotificationService.instance.scheduleUpcomingAlarms();
    ref.read(syncControllerProvider.notifier).triggerRealtime();
  }
}

final addressBookActionsProvider = Provider<AddressBookActions>((ref) => AddressBookActions(ref));

/// 通讯录（地址簿）管理：设置别名、修改颜色等本地元数据。
class AddressBookActions {
  final Ref ref;
  AddressBookActions(this.ref);

  Future<void> setAlias(String id, String alias) async {
    await AppDatabase.instance.setAddressBookAlias(id, alias);
    ref.read(syncRevisionProvider.notifier).state++;
  }
}
