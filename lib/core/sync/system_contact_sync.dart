import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../database/app_database.dart';
import '../models/address_book.dart';
import '../models/contact.dart';
import '../platform/native_contacts.dart';
import 'contact_schedule_sync.dart';
import 'dedupe.dart';

class SystemContactSyncResult {
  final int pulled;
  final int updated;
  final int pushed;
  final int matched;
  final int skipped;
  final String? error;
  const SystemContactSyncResult({
    this.pulled = 0,
    this.updated = 0,
    this.pushed = 0,
    this.matched = 0,
    this.skipped = 0,
    this.error,
  });
  bool get ok => error == null;
  @override
  String toString() => ok
      ? '系统通讯录同步完成：导入 $pulled 位、更新 $updated 位、写入系统 $pushed 位'
      : '系统通讯录同步失败：$error';
}

/// 系统通讯录（Android ContactsContract / iOS Contacts）与本地联系人双向同步：
/// - 系统 → 软件：新系统联系人在本地建档并记录 `native_id`，随后可经 CardDAV 同步到云端；
/// - 软件 → 系统：本地联系人写入系统通讯录并绑定 `native_id`，内容一致时跳过避免双向回声；
/// - 通过 `native_sync_hash` 做三方判断：仅一侧变化时同步该侧；两侧都变时按系统更新时间较新者优先，
///   无系统更新时间时本地优先（不丢本地编辑）；两侧一致则跳过；
/// - 任一端的删除都不会自动删除另一端（安全边界；系统已删除的联系人不会被自动重建）。
class SystemContactSyncService {
  final ContactsBridge bridge;
  final AppDatabase db;
  SystemContactSyncService({ContactsBridge? bridge, AppDatabase? db})
      : bridge = bridge ?? NativeContactsBridge.instance,
        db = db ?? AppDatabase.instance;

  Future<SystemContactSyncResult> sync() async {
    if (!bridge.isSupported) {
      return const SystemContactSyncResult(error: '仅 Android / iOS 支持同步系统通讯录');
    }
    final granted = await bridge.requestPermission();
    if (!granted) {
      return const SystemContactSyncResult(error: '未授予系统通讯录读写权限');
    }
    final nativeList = await bridge.fetchContacts();
    final nativeById = {for (final n in nativeList) n.id: n};
    var locals = await db.getContacts();
    var pulled = 0, updated = 0, pushed = 0, matched = 0, skipped = 0;
    final usedLocalUids = <String>{};
    final now = DateTime.now().toUtc();

    Future<void> pullNative(Contact local, NativeContactPayload n) async {
      final nativeHash = _payloadHash(n);
      final merged = local.copyWith(
        displayName: n.displayName.trim().isEmpty ? local.displayName : n.displayName.trim(),
        givenName: n.givenName.trim().isEmpty ? local.givenName : n.givenName.trim(),
        middleName: n.middleName.trim().isEmpty ? local.middleName : n.middleName.trim(),
        nickname: n.nickname,
        familyName: n.familyName.trim().isEmpty ? local.familyName : n.familyName.trim(),
        phones: n.phones,
        emails: n.emails,
        company: n.company,
        department: n.department,
        title: n.title,
        avatar: n.avatar,
        note: n.note,
        birthday: n.birthday,
        clearBirthday: n.birthday == null,
        extraFields: n.extraFields,
        updatedAt: DateTime.now().toUtc(),
      );
      await db.saveContact(merged);
      await db.updateContactNativeMeta(local.uid, nativeId: n.id, nativeSyncHash: nativeHash);
      await db.addContactToBook(local.uid, AddressBook.systemDefaultId);
      updated++;
    }

    Future<void> pushLocal(Contact local, {String? expectedNativeId}) async {
      final localHash = _localHash(local);
      final candidate = expectedNativeId != null && local.nativeId != expectedNativeId
          ? local.copyWith(nativeId: expectedNativeId)
          : local;
      final newId = await bridge.upsertContact(candidate);
      if (newId == null || newId.isEmpty) {
        skipped++;
        return;
      }
      await db.updateContactNativeMeta(local.uid, nativeId: newId, nativeSyncHash: localHash);
      await db.addContactToBook(local.uid, AddressBook.systemDefaultId);
      pushed++;
    }

    // 1) 系统 → 本地：导入新联系人 / 合并已匹配联系人
    for (final n in nativeList) {
      Contact? local;
      for (final c in locals) {
        if (c.nativeId == n.id) {
          local = c;
          break;
        }
      }
      local ??= locals
          .where((c) =>
              c.nativeId == null &&
              !usedLocalUids.contains(c.uid) &&
              contactMatches(c, n.toContact()))
          .firstOrNull;

      if (local == null) {
        final birthday = n.birthday;
        final created = Contact.create(
          displayName: n.displayName.trim().isEmpty ? '未命名联系人' : n.displayName.trim(),
          givenName: n.givenName,
          middleName: n.middleName,
          familyName: n.familyName,
          nickname: n.nickname,
          phones: n.phones,
          emails: n.emails,
          company: n.company,
          department: n.department,
          title: n.title,
          avatar: n.avatar,
          note: n.note,
          birthday: birthday,
          extraFields: n.extraFields,
          syncBirthday: true,
          syncEvents: true,
        ).copyWith(nativeId: n.id, nativeSyncHash: _payloadHash(n), updatedAt: now);
        await db.saveContact(created, bumpVersion: false);
        await db.updateContactNativeMeta(created.uid,
            nativeId: n.id, nativeSyncHash: _payloadHash(n));
        await db.addContactToBook(created.uid, AddressBook.systemDefaultId);
        locals.add(created);
        usedLocalUids.add(created.uid);
        pulled++;
        continue;
      }
      usedLocalUids.add(local.uid);
      final localHash = _localHash(local);
      final nativeHash = _payloadHash(n);
      final lastHash = local.nativeSyncHash;
      final nUpdated = n.updatedAt;
      final nativeNewer = nUpdated != null &&
          nUpdated > local.updatedAt.millisecondsSinceEpoch;

      if (local.nativeId != n.id) {
        // 通过综合特征匹配到的未绑定本地联系人：比较后决定方向并绑定 native_id
        if (localHash == nativeHash) {
          await db.updateContactNativeMeta(local.uid, nativeId: n.id, nativeSyncHash: nativeHash);
          matched++;
        } else if (nativeNewer) {
          await pullNative(local, n);
          matched++;
        } else {
          await pushLocal(local, expectedNativeId: n.id);
          matched++;
        }
        continue;
      }

      if (lastHash == null || localHash == nativeHash) {
        if (localHash == nativeHash) {
          await db.updateContactNativeMeta(local.uid, nativeId: n.id, nativeSyncHash: nativeHash);
          skipped++;
        } else {
          // 历史数据无同步快照：按更新时间取新
          if (nativeNewer) {
            await pullNative(local, n);
          } else {
            await pushLocal(local, expectedNativeId: n.id);
          }
        }
        continue;
      }

      final localChanged = localHash != lastHash;
      final nativeChanged = nativeHash != lastHash;
      if (localChanged && nativeChanged) {
        if (nativeNewer) {
          await pullNative(local, n);
        } else {
          await pushLocal(local, expectedNativeId: n.id);
        }
      } else if (nativeChanged) {
        await pullNative(local, n);
      } else if (localChanged) {
        await pushLocal(local, expectedNativeId: n.id);
      } else {
        skipped++;
      }
    }

    // 2) 本地 → 系统：本地新增联系人写入系统通讯录
    locals = await db.getContacts();
    for (final c in locals) {
      if (c.nativeId != null) {
        // 已在系统通讯录中（含系统侧已删除的：保持本地，不自动重建）
        if (!nativeById.containsKey(c.nativeId)) skipped++;
        continue;
      }
      if (ContactScheduleSync.isGeneratedUid(c.uid)) continue;
      await pushLocal(c);
    }

    await ContactScheduleSync.reconcile();
    return SystemContactSyncResult(
      pulled: pulled,
      updated: updated,
      pushed: pushed,
      matched: matched,
      skipped: skipped,
    );
  }

  String _localHash(Contact c) => _hashFields(
        displayName: c.displayName,
        givenName: c.givenName,
        middleName: c.middleName,
        familyName: c.familyName,
        nickname: c.nickname,
        phones: c.phones,
        emails: c.emails,
        company: c.company,
        department: c.department,
        title: c.title,
        avatar: c.avatar,
        note: c.note,
        birthday: c.birthday,
        extraFields: c.extraFields,
      );

  String _payloadHash(NativeContactPayload n) => _hashFields(
        displayName: n.displayName,
        givenName: n.givenName,
        middleName: n.middleName,
        familyName: n.familyName,
        nickname: n.nickname,
        phones: n.phones,
        emails: n.emails,
        company: n.company,
        department: n.department,
        title: n.title,
        avatar: n.avatar,
        note: n.note,
        birthday: n.birthday,
        extraFields: n.extraFields,
      );

  String _hashFields({
    required String displayName,
    required String givenName,
    required String middleName,
    required String familyName,
    required String nickname,
    required List<ContactValue> phones,
    required List<ContactValue> emails,
    required String company,
    required String department,
    required String title,
    required String avatar,
    required String note,
    required ContactDate? birthday,
    required List<ContactField> extraFields,
  }) {
    String norm(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ');
    final p = phones
        .where((e) => e.value.trim().isNotEmpty)
        .map((e) => '${e.type}:${e.label ?? ''}:${e.value.trim()}')
        .toList()
      ..sort();
    final em = emails
        .where((e) => e.value.trim().isNotEmpty)
        .map((e) => '${e.type}:${e.label ?? ''}:${e.value.trim().toLowerCase()}')
        .toList()
      ..sort();
    final extra = extraFields.map((f) => f.fingerprint).toList()..sort();
    final raw = [
      norm(displayName),
      norm(givenName),
      norm(middleName),
      norm(familyName),
      norm(nickname),
      norm(company),
      norm(department),
      norm(title),
      norm(avatar),
      norm(note),
      birthday?.toVCard4Date() ?? '',
      p.join(','),
      em.join(','),
      extra.join(';'),
    ].join('|');
    return sha256.convert(utf8.encode(raw)).toString();
  }
}
