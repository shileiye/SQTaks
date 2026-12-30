import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/app_database.dart';
import '../models/contact.dart';
import '../models/schedule_item.dart';
import '../platform/system_account.dart';
import '../providers/data_providers.dart';
import 'system_account_sync.dart';

/// v0.3.4：缓存来源判定。
/// 应用本地 SQLite 只作为「系统账号 / 远程服务器」真实内容的缓存；
/// 未授权系统通讯录/日历且未添加任何远程服务器时，缓存来源为空，缓存应为空。
class CacheSources {
  final bool systemContacts;
  final bool systemCalendar;
  final Set<String> remoteAccountIds;

  const CacheSources({
    this.systemContacts = false,
    this.systemCalendar = false,
    this.remoteAccountIds = const <String>{},
  });

  bool get hasAny =>
      systemContacts || systemCalendar || remoteAccountIds.isNotEmpty;

  String describe() {
    final parts = <String>[];
    if (systemContacts) parts.add('系统通讯录');
    if (systemCalendar) parts.add('系统日历');
    if (remoteAccountIds.isNotEmpty) parts.add('${remoteAccountIds.length} 个远程账户');
    return parts.isEmpty ? '无可用来源' : parts.join(' · ');
  }
}

/// 缓存检索页只读快照：仅列有真实来源支撑的缓存，并统计待清理的孤儿条目。
class CacheBrowseSnapshot {
  final List<ScheduleItem> items;
  final List<Contact> contacts;
  final int orphanItems;
  final int orphanContacts;
  final CacheSources sources;

  const CacheBrowseSnapshot({
    this.items = const [],
    this.contacts = const [],
    this.orphanItems = 0,
    this.orphanContacts = 0,
    this.sources = const CacheSources(),
  });

  bool get hasOrphans => orphanItems > 0 || orphanContacts > 0;
}

/// 清理结果。
class CacheReconcileResult {
  final int contactsRemoved;
  final int itemsRemoved;
  final int orphanSyncStatesRemoved;

  const CacheReconcileResult({
    this.contactsRemoved = 0,
    this.itemsRemoved = 0,
    this.orphanSyncStatesRemoved = 0,
  });

  bool get hasChanges =>
      contactsRemoved > 0 || itemsRemoved > 0 || orphanSyncStatesRemoved > 0;

  @override
  String toString() =>
      '清理联系人 $contactsRemoved · 日程任务 $itemsRemoved · 残留同步状态 $orphanSyncStatesRemoved';
}

/// 缓存对账服务：只保留可由系统账号或远程同步账户解释的缓存条目。
///
/// 判定规则：
/// - 联系人：系统通道可用且具备 `native_raw_id`/`native_id`/`native_sync_hash`；
///   或 `contact_sync_state` 中存在指向有效远程账户的同步记录。
/// - 日程/任务：`sync_state` 中存在系统日历虚拟账户或有效远程账户的同步记录。
/// - 其余条目视为历史脏数据，连同其归属、同步状态、提醒与冲突队列一并硬删除。
class CacheReconcileService {
  final AppDatabase db;
  final SystemAccountBridge bridge;

  CacheReconcileService({AppDatabase? db, SystemAccountBridge? bridge})
      : db = db ?? AppDatabase.instance,
        bridge = bridge ?? SystemAccountBridge.instance;

  Future<CacheSources> detectSources() async {
    var systemContacts = false;
    var systemCalendar = false;
    if (bridge.isSupported) {
      try {
        final st = await bridge.status();
        systemContacts = st.supported &&
            st.contactsPermission &&
            (st.contactsAccountExists || st.accountExists);
        systemCalendar = st.supported &&
            st.accountExists &&
            st.calendarSyncable;
      } catch (_) {}
    }
    final accounts = await db.getSyncAccounts();
    return CacheSources(
      systemContacts: systemContacts,
      systemCalendar: systemCalendar,
      remoteAccountIds: accounts
          .map((a) => a['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet(),
    );
  }

  Future<CacheBrowseSnapshot> snapshot() async {
    final sources = await detectSources();
    final contacts = await db.getContacts(includeDeleted: true);
    final items = await db.getItems(includeDeleted: true);
    final contactStates = await db.getAllContactSyncStates();
    final itemStates = await db.getAllSyncStates();

    final remoteContactUids = contactStates
        .where((s) => sources.remoteAccountIds.contains(s['account_id']))
        .map((s) => s['contact_uid']?.toString() ?? '')
        .where((uid) => uid.isNotEmpty)
        .toSet();
    final validContactUids = <String>{};
    for (final c in contacts) {
      final backedBySystem = sources.systemContacts &&
          (c.isSystemCached ||
              c.nativeSyncHash != null ||
              (c.nativeId ?? '').isNotEmpty);
      if (backedBySystem || remoteContactUids.contains(c.uid)) {
        validContactUids.add(c.uid);
      }
    }

    final validItemUids = <String>{};
    for (final s in itemStates) {
      final acc = s['account_id']?.toString() ?? '';
      final uid = s['item_uid']?.toString() ?? '';
      if (uid.isEmpty) continue;
      if (acc == SystemAccountSyncService.calendarStateAccountId) {
        if (sources.systemCalendar) validItemUids.add(uid);
      } else if (sources.remoteAccountIds.contains(acc)) {
        validItemUids.add(uid);
      }
    }

    return CacheBrowseSnapshot(
      items: items
          .where((i) => !i.deleted && validItemUids.contains(i.uid))
          .toList(),
      contacts: contacts
          .where((c) => !c.deleted && validContactUids.contains(c.uid))
          .toList(),
      orphanContacts: contacts.length - validContactUids.length,
      orphanItems: items.length - validItemUids.length,
      sources: sources,
    );
  }

  Future<CacheReconcileResult> reconcile() async {
    final sources = await detectSources();
    final raw = await db.database;
    final contacts = await db.getContacts(includeDeleted: true);
    final items = await db.getItems(includeDeleted: true);
    final contactStates = await db.getAllContactSyncStates();
    final itemStates = await db.getAllSyncStates();

    final remoteContactUids = contactStates
        .where((s) => sources.remoteAccountIds.contains(s['account_id']))
        .map((s) => s['contact_uid']?.toString() ?? '')
        .where((uid) => uid.isNotEmpty)
        .toSet();
    final orphanContactUids = <String>{};
    for (final c in contacts) {
      final backedBySystem = sources.systemContacts &&
          (c.isSystemCached ||
              c.nativeSyncHash != null ||
              (c.nativeId ?? '').isNotEmpty);
      if (!backedBySystem && !remoteContactUids.contains(c.uid)) {
        orphanContactUids.add(c.uid);
      }
    }

    final validItemUids = <String>{};
    for (final s in itemStates) {
      final acc = s['account_id']?.toString() ?? '';
      final uid = s['item_uid']?.toString() ?? '';
      if (uid.isEmpty) continue;
      if (acc == SystemAccountSyncService.calendarStateAccountId) {
        if (sources.systemCalendar) validItemUids.add(uid);
      } else if (sources.remoteAccountIds.contains(acc)) {
        validItemUids.add(uid);
      }
    }
    final orphanItemUids = <String>{
      for (final i in items)
        if (!validItemUids.contains(i.uid)) i.uid,
    };

    var orphanStates = 0;
    await raw.transaction((txn) async {
      for (final uid in orphanContactUids) {
        await txn.delete('contacts', where: 'uid = ?', whereArgs: [uid]);
        await txn.delete('contact_books', where: 'contact_uid = ?', whereArgs: [uid]);
        await txn.delete('contact_sync_state', where: 'contact_uid = ?', whereArgs: [uid]);
        await txn.delete('conflict_reviews',
            where: "entity = 'contact' AND uid = ?", whereArgs: [uid]);
      }
      for (final uid in orphanItemUids) {
        await txn.delete('items', where: 'uid = ?', whereArgs: [uid]);
        await txn.delete('alarms', where: 'item_uid = ?', whereArgs: [uid]);
        await txn.delete('sync_state', where: 'item_uid = ?', whereArgs: [uid]);
        await txn.delete('conflict_reviews',
            where: "entity = 'item' AND uid = ?", whereArgs: [uid]);
      }
      // 清理指向已删除账户/条目的残留同步状态
      for (final s in contactStates) {
        final acc = s['account_id']?.toString() ?? '';
        final uid = s['contact_uid']?.toString() ?? '';
        if (!sources.remoteAccountIds.contains(acc) || orphanContactUids.contains(uid)) {
          await txn.delete('contact_sync_state',
              where: 'account_id = ? AND book_id = ? AND contact_uid = ?',
              whereArgs: [acc, s['book_id']?.toString() ?? '', uid]);
          orphanStates++;
        }
      }
      for (final s in itemStates) {
        final acc = s['account_id']?.toString() ?? '';
        final uid = s['item_uid']?.toString() ?? '';
        final valid = acc == SystemAccountSyncService.calendarStateAccountId
            ? sources.systemCalendar && !orphanItemUids.contains(uid)
            : sources.remoteAccountIds.contains(acc) && !orphanItemUids.contains(uid);
        if (!valid) {
          await txn.delete('sync_state',
              where: 'account_id = ? AND item_uid = ?', whereArgs: [acc, uid]);
          orphanStates++;
        }
      }
    });

    return CacheReconcileResult(
      contactsRemoved: orphanContactUids.length,
      itemsRemoved: orphanItemUids.length,
      orphanSyncStatesRemoved: orphanStates,
    );
  }
}

/// 启动/手动触发的缓存对账控制器（只执行一次启动清理，避免打断正在编辑的内容）。
final cacheReconcileProvider =
    Provider<CacheReconcileService>((ref) => CacheReconcileService());

final cacheBrowseSnapshotProvider =
    FutureProvider<CacheBrowseSnapshot>((ref) async {
  ref.watch(syncRevisionProvider);
  return ref.read(cacheReconcileProvider).snapshot();
});
