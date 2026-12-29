import 'dart:convert';

import '../database/app_database.dart';
import '../models/contact.dart';
import '../models/schedule_item.dart';
import 'sync_engine.dart';

/// v0.2.0：差异审阅裁决结果。
/// - keepSystem：保留系统侧（已由系统账号对账进缓存）内容并推送远端；
/// - keepRemote：保留远端内容并更新系统与缓存；
/// - keepBoth：保留两份，远端内容以冲突副本写入缓存与系统。
enum ConflictChoice { keepSystem, keepRemote, keepBoth }

extension ConflictChoiceX on ConflictChoice {
  String get value => switch (this) {
        ConflictChoice.keepSystem => 'keep_system',
        ConflictChoice.keepRemote => 'keep_remote',
        ConflictChoice.keepBoth => 'keep_both',
      };

  static ConflictChoice from(String? value) => switch (value) {
        'keep_remote' => ConflictChoice.keepRemote,
        'keep_both' => ConflictChoice.keepBoth,
        _ => ConflictChoice.keepSystem,
      };
}

class ConflictResolutionResult {
  final int applied;
  final List<String> errors;
  const ConflictResolutionResult({this.applied = 0, this.errors = const []});
  bool get ok => errors.isEmpty;
}

/// 对 `conflict_reviews` 中的待裁决条目执行用户选择，并同步更新远端 / 缓存。
/// 裁决完成后应触发一次 SyncHub.run，把缓存变化写回系统账号。
class ConflictResolver {
  ConflictResolver({SyncEngine? engine, AppDatabase? db})
      : engine = engine ?? SyncEngine(),
        db = db ?? AppDatabase.instance;

  final SyncEngine engine;
  final AppDatabase db;

  Future<ConflictResolutionResult> applyAll(ConflictChoice choice) async {
    final pending = await db.getPendingConflicts();
    final errors = <String>[];
    var applied = 0;
    for (final row in pending) {
      final id = row['id'] as int;
      try {
        await applyRow(row, choice);
        applied++;
      } catch (e) {
        errors.add('$id: $e');
      }
    }
    return ConflictResolutionResult(applied: applied, errors: errors);
  }

  Future<void> apply(int id, ConflictChoice choice) async {
    final pending = await db.getPendingConflicts();
    final row = pending.firstWhere((r) => (r['id'] as int) == id,
        orElse: () => throw StateError('未找到待裁决差异 #$id'));
    await applyRow(row, choice);
  }

  Future<void> applyRow(Map<String, Object?> row, ConflictChoice choice) async {
    final id = row['id'] as int;
    final uid = row['uid'] as String;
    final entity = row['entity'] as String;
    final accountId = row['account_id'] as String;
    final href = row['remote_href'] as String? ?? '';
    final localMap = Map<String, Object?>.from(jsonDecode(row['local_json'] as String) as Map);
    final remoteMap = Map<String, Object?>.from(jsonDecode(row['remote_json'] as String) as Map);
    final account = (await db.getSyncAccounts()).firstWhere(
          (a) => a['id'] == accountId,
          orElse: () => throw StateError('远程账户不存在：$accountId'),
        );
    final bookId = entity == 'contact'
        ? (await db.getContactSyncStates(accountId)).firstWhere(
              (s) => s['contact_uid'] == uid,
              orElse: () => <String, Object?>{},
            )['book_id'] as String? ?? 'local_contacts'
        : '';

    switch (choice) {
      case ConflictChoice.keepSystem:
        if (href.isEmpty) throw StateError('缺少远端资源地址');
        if (entity == 'contact') {
          final local = Contact.fromMap(localMap);
          await engine.pushContactToHref(account, local, href, bookId);
        } else {
          await engine.pushItemToHref(account, ScheduleItem.fromMap(localMap), href);
        }
      case ConflictChoice.keepRemote:
        if (entity == 'contact') {
          final remote = Contact.fromMap(remoteMap);
          final local = await db.getContactByUid(uid);
          await db.saveContact(
            remote.copyWith(
              id: local?.id,
              syncBirthday: local?.syncBirthday ?? false,
              syncEvents: local?.syncEvents ?? false,
              version: (local?.version ?? 0) + 1,
              createdAt: local?.createdAt ?? DateTime.now().toUtc(),
              updatedAt: DateTime.now().toUtc(),
            ),
            bumpVersion: false,
          );
          await db.upsertContactSyncState({
            'account_id': accountId,
            'book_id': bookId,
            'contact_uid': uid,
            'remote_etag': row['remote_etag'],
            'remote_href': href,
            'last_synced_at': DateTime.now().millisecondsSinceEpoch,
          });
        } else {
          final remote = ScheduleItem.fromMap(remoteMap);
          final local = await db.getItemByUid(uid);
          await db.saveItem(
            remote.copyWith(
              id: local?.id,
              calendarId: local?.calendarId ?? remote.calendarId,
              version: (local?.version ?? 0) + 1,
              createdAt: local?.createdAt ?? DateTime.now().toUtc(),
              updatedAt: DateTime.now().toUtc(),
            ),
            bumpVersion: false,
          );
          await db.upsertSyncState({
            'account_id': accountId,
            'item_uid': uid,
            'remote_etag': row['remote_etag'],
            'remote_href': href,
            'last_synced_at': DateTime.now().millisecondsSinceEpoch,
          });
        }
      case ConflictChoice.keepBoth:
        final now = DateTime.now().toUtc();
        final suffix = '-conflict-${now.millisecondsSinceEpoch}';
        if (entity == 'contact') {
          final remote = Contact.fromMap(remoteMap);
          await db.saveContact(
            remote.copyWith(
              uid: '$uid$suffix',
              displayName: '[冲突副本] ${remote.displayName}',
              version: 1,
              createdAt: now,
              updatedAt: now,
            ),
            bumpVersion: false,
          );
          await db.upsertContactSyncState({
            'account_id': accountId,
            'book_id': bookId,
            'contact_uid': uid,
            'remote_etag': row['remote_etag'],
            'remote_href': href,
            'last_synced_at': DateTime.now().millisecondsSinceEpoch,
            'conflict_payload': row['remote_etag'],
          });
        } else {
          final remote = ScheduleItem.fromMap(remoteMap);
          await db.saveItem(
            remote.copyWith(
              uid: '$uid$suffix',
              title: '[冲突副本] ${remote.title}',
              version: 1,
              createdAt: now,
              updatedAt: now,
            ),
            bumpVersion: false,
          );
          await db.upsertSyncState({
            'account_id': accountId,
            'item_uid': uid,
            'remote_etag': row['remote_etag'],
            'remote_href': href,
            'last_synced_at': DateTime.now().millisecondsSinceEpoch,
            'conflict_payload': row['remote_etag'],
          });
        }
    }
    await db.resolveConflict(id, choice.value);
  }
}
