import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../database/app_database.dart';
import '../models/address_book.dart';
import '../models/contact.dart';
import '../models/schedule_item.dart';
import '../notifications/notification_service.dart';
import '../platform/system_account.dart';
import '../sync/contact_schedule_sync.dart';
import '../sync/sync_targets.dart';
import '../sync/system_account_sync.dart';
import '../sync/system_contact_cache.dart';
import 'data_providers.dart';
import 'sync_controller.dart';

/// 业务操作 Provider：本地立即落库并触发实时同步，所有动作统一刷新 syncRevisionProvider。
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
    if (key == 'contact_type_mappings') {
      ref.invalidate(contactTypeMappingsProvider);
    }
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

  /// v0.3.0：启用/禁用某个日程/任务分类的同步。
  /// 禁用后不拉取、不推送、不删除远端与缓存（缓存保留并隐藏），并触发一次同步把已镜像到
  /// 系统日历的该分类事件清除；重新启用后自动重建镜像并增量恢复同步。
  Future<void> setSyncEnabled(String id, bool enabled) async {
    await AppDatabase.instance.setCalendarSyncEnabled(id, enabled);
    _refresh();
    ref.read(syncControllerProvider.notifier).triggerRealtime();
  }

  /// v0.3.0：把「生日与纪念日」派生分类绑定到指定 CalDAV 账户（新建远程集合），
  /// 绑定后派生事件会随分类同步到系统日历与远端集合。
  Future<void> bindBirthdayRemote(Map<String, Object?> account) async {
    final cal = await AppDatabase.instance.getCalendar(ContactScheduleSync.birthdayCalendarId);
    if (cal == null) return;
    final url = await ref.read(syncEngineProvider).createRemoteCalendar(
          account,
          ContactScheduleSync.birthdayCalendarId,
          '生日与纪念日',
          cal['color_hex'] as String? ?? '#B45373',
          kind: 'event',
        );
    if (url == null) return;
    await AppDatabase.instance.updateCalendarFields(ContactScheduleSync.birthdayCalendarId, {
      'source_type': 'caldav',
      'source_account': account['id'],
      'external_url': url,
      'sync_enabled': 1,
      'visible': 1,
      'last_synced_at': DateTime.now().millisecondsSinceEpoch,
    });
    _refresh();
    ref.read(syncControllerProvider.notifier).triggerRealtime();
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

  /// 保存联系人。
  /// - [systemAccount] 非空（v0.3.3）：在指定系统账号新建系统联系人，仅写系统通讯录并落到该账号缓存通讯录，不推远程；
  /// - 编辑已有系统账号缓存联系人：`nativeRawId` 非空时写回系统对应 raw contact，不推远程；
  /// - 其余联系人：[bookIds] 非空时精确设置所属通讯录（仅接受启用中的可写本地/远程通讯录），随后同步。
  Future<void> save(
    Contact contact, {
    Set<String>? bookIds,
    Map<String, String>? systemAccount,
  }) async {
    final db = AppDatabase.instance;
    final existing = await db.getContactByUid(contact.uid);
    final isNew = existing == null;
    final toSave = isNew
        ? contact
        : contact.copyWith(updatedAt: DateTime.now().toUtc());
    final bridge = SystemAccountBridge.instance;
    // v0.3.3：新建系统通讯录联系人（仅系统 + 缓存，不推远程）
    if (systemAccount != null) {
      final created = await bridge.createSystemContact(
        SystemAccountSyncService.contactPayload(toSave),
        accountName: systemAccount['name'],
        accountType: systemAccount['type'],
      );
      final rawId = created?['rawContactId'] ?? '';
      if (created == null || rawId.isEmpty) {
        throw StateError('写入系统通讯录失败，请确认已授予通讯录权限');
      }
      final accName = created['accountName'] ?? '';
      final accType = created['accountType'] ?? '';
      final bookId = await SystemContactCacheBooks.ensureBook(
        db,
        accountType: accType,
        accountName: accName,
      );
      final sysContact = toSave.copyWith(
        syncBirthday: false,
        syncEvents: false,
        nativeRawId: rawId,
        nativeAccountName: accName,
        nativeAccountType: accType,
        updatedAt: DateTime.now().toUtc(),
      );
      await db.saveContact(sysContact);
      await db.addContactToBook(sysContact.uid, bookId);
      await ContactScheduleSync.reconcile();
      _refresh();
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
      return;
    }
    // v0.3.3：编辑系统账号缓存联系人 → 写回系统原账号 raw contact，不推远程
    if (existing != null && existing.isSystemCached) {
      final ok = await bridge.updateSystemContact(
        existing.nativeRawId!,
        SystemAccountSyncService.contactPayload(toSave.copyWith(
          syncBirthday: false,
          syncEvents: false,
        )),
      );
      if (!ok) {
        throw StateError('写回系统通讯录失败，请确认已授予通讯录权限');
      }
      final merged = toSave.copyWith(
        syncBirthday: false,
        syncEvents: false,
        nativeRawId: existing.nativeRawId,
        nativeAccountName: existing.nativeAccountName,
        nativeAccountType: existing.nativeAccountType,
        clearNativeSyncHash: true,
        updatedAt: DateTime.now().toUtc(),
      );
      await db.saveContact(merged);
      await ContactScheduleSync.reconcile();
      _refresh();
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
      return;
    }
    await db.saveContact(toSave);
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
        if (target.isEmpty) {
          // v0.3.0：未勾选任何远程通讯录时，Android 系统账号作为落点；无系统通道时回落到本地通讯录
          final accounts = await AppDatabase.instance.getSyncAccounts();
          target.add(SyncTargets.systemContactsAvailable(accounts)
              ? AddressBook.systemDefaultId
              : AddressBook.localDefaultId);
        }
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
    // v0.3.3：系统账号缓存联系人不能直接加入远程同步；请走「复制到远程通讯录」
    if (contact.isSystemCached) {
      throw StateError('系统通讯录缓存联系人请使用「复制到远程通讯录」，复制为独立联系人');
    }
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
    // v0.3.3：跳过系统账号缓存联系人，避免其被当成同步联系人推送远程
    contacts = contacts.where((c) => !c.isSystemCached).toList();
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

  /// v0.3.3：把联系人「复制」为独立新联系人写入目标远程 CardDAV 通讯录（复制而非同步）。
  /// 原联系人（尤其系统通讯录缓存联系人）保持不动，复制出的新联系人拥有独立 UID 与同步状态，
  /// 此后两边互不联动。
  Future<int> copyToRemoteBooks(
    List<Contact> contacts,
    String bookId, {
    bool triggerSync = true,
  }) async {
    final books = await AppDatabase.instance.getAddressBooks();
    final book = books.where((b) => b['id'] == bookId).firstOrNull;
    if (book == null || book['kind'] != 'carddav' || (book['read_only'] as int? ?? 0) == 1) {
      throw StateError('目标远程通讯录不存在或不可写');
    }
    var copied = 0;
    for (final source in contacts) {
      final copy = Contact.create(
        displayName: source.displayName,
        givenName: source.givenName,
        middleName: source.middleName,
        familyName: source.familyName,
        nickname: source.nickname,
        phones: source.phones,
        emails: source.emails,
        company: source.company,
        department: source.department,
        title: source.title,
        avatar: source.avatar,
        note: source.note,
        birthday: source.birthday,
        events: source.events,
        extraFields: source.extraFields,
        syncBirthday: false,
        syncEvents: false,
      );
      await AppDatabase.instance.saveContact(copy, bumpVersion: false);
      await AppDatabase.instance.addContactToBook(copy.uid, bookId);
      copied++;
    }
    if (copied == 0) return 0;
    await ContactScheduleSync.reconcile();
    _refresh();
    if (triggerSync) await _triggerMembershipSync();
    return copied;
  }

  Future<void> delete(Contact contact) async {
    final existing = await AppDatabase.instance.getContactByUid(contact.uid) ?? contact;
    // v0.3.3：系统账号缓存联系人删除时同步删掉系统对应账号的 raw contact
    if (existing.isSystemCached) {
      final ok = await SystemAccountBridge.instance.deleteSystemContact(existing.nativeRawId!);
      if (!ok) {
        throw StateError('从系统通讯录删除失败，请确认已授予通讯录权限');
      }
      await AppDatabase.instance.deleteContact(existing.uid, hard: true);
      await ContactScheduleSync.reconcile();
      _refresh();
      unawaited(NotificationService.instance.scheduleUpcomingAlarms());
      return;
    }
    await AppDatabase.instance.deleteContact(contact.uid);
    await ContactScheduleSync.reconcile();
    _refresh();
    unawaited(NotificationService.instance.scheduleUpcomingAlarms());
    ref.read(syncControllerProvider.notifier).triggerRealtime();
  }

  /// 批量删除联系人：系统账号缓存联系人同步删除系统对应账号 raw contact 并硬删缓存；
  /// 其余联系人软删除本地记录并清理生日/纪念日生成日程，所属 CardDAV 资源由随后的同步从远端删除。
  Future<int> deleteMany(List<Contact> contacts) async {
    var removed = 0;
    for (final c in contacts) {
      final existing = await AppDatabase.instance.getContactByUid(c.uid);
      if (existing == null || existing.deleted) continue;
      if (existing.isSystemCached) {
        final ok = await SystemAccountBridge.instance.deleteSystemContact(existing.nativeRawId!);
        if (!ok) {
          throw StateError('从系统通讯录删除「${existing.displayName}」失败，请确认已授予通讯录权限');
        }
        await AppDatabase.instance.deleteContact(c.uid, hard: true);
      } else {
        await AppDatabase.instance.deleteContact(c.uid);
      }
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
