import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../database/app_database.dart';
import '../models/contact.dart';
import '../models/contact_type_mapping.dart';
import '../models/schedule_item.dart';
import '../platform/system_account.dart';
import '../utils/date_utils.dart';
import 'dedupe.dart';
import 'sync_targets.dart';
import 'system_contact_cache.dart';

class SystemAccountSyncResult {
  final int contactsPulled;
  final int contactsUpdated;
  final int contactsPushed;
  final int contactsDeleted;
  final int eventsPulled;
  final int eventsUpdated;
  final int eventsPushed;
  final int eventsDeleted;
  final int imported;
  final int skipped;
  final String? error;

  const SystemAccountSyncResult({
    this.contactsPulled = 0,
    this.contactsUpdated = 0,
    this.contactsPushed = 0,
    this.contactsDeleted = 0,
    this.eventsPulled = 0,
    this.eventsUpdated = 0,
    this.eventsPushed = 0,
    this.eventsDeleted = 0,
    this.imported = 0,
    this.skipped = 0,
    this.error,
  });

  bool get ok => error == null;

  /// v0.2.0：本次系统账号同步是否让本地缓存发生变化（拉取/更新/删除/导入）。
  bool get localChanged =>
      contactsPulled > 0 ||
      contactsUpdated > 0 ||
      contactsDeleted > 0 ||
      eventsPulled > 0 ||
      eventsUpdated > 0 ||
      eventsDeleted > 0 ||
      imported > 0;

  @override
  String toString() {
    if (!ok) return '系统账号同步失败：$error';
    return '系统账号同步完成：联系人 拉取 $contactsPulled / 更新 $contactsUpdated / 推送 $contactsPushed / 删除 $contactsDeleted；'
        '日历 拉取 $eventsPulled / 更新 $eventsUpdated / 推送 $eventsPushed / 删除 $eventsDeleted；'
        '导入系统其他日历 $imported 项';
  }
}

/// v0.0.8：Android 系统账号（「神奇日程」）双向同步服务。
/// 参照 DAVx⁵ 的账号模型：
/// - 联系人：本应用全部可见联系人镜像到系统账号 RawContacts（SOURCE_ID=uid）；系统侧修改/删除按内容哈希 + updatedAt 三方合并；
/// - 日程：本应用事件镜像到系统账号日历「神奇日程」（SYNC_DATA1=uid）；系统侧事件按内容哈希合并，删除传播；
/// - 系统其他日历（非神奇日程账号）只读导入到内置日历 `native_other`，按指纹跳过本地已存在的事件。
/// 原生桥通过 [SystemAccountBridge] 注入，便于单元测试。
class SystemAccountSyncService {
  final SystemAccountBridge bridge;
  final AppDatabase db;

  SystemAccountSyncService({SystemAccountBridge? bridge, AppDatabase? db})
      : bridge = bridge ?? SystemAccountBridge.instance,
        db = db ?? AppDatabase.instance;

  /// 日历同步在 sync_state 中使用的虚拟 account_id。
  static const String calendarStateAccountId = 'system_account_calendar';

  Future<SystemAccountStatus> status() => bridge.status();

  /// 联系人 → 原生系统通讯录写入载荷（「神奇通讯录」镜像与系统其他账号写回共用）。
  static Map<String, Object?> contactPayload(Contact c) => {
        'uid': c.uid,
        'displayName': c.displayName,
        'givenName': c.givenName,
        'middleName': c.middleName,
        'familyName': c.familyName,
        'nickname': c.nickname,
        'phones': [
          for (final p in c.phones)
            {
              'value': p.value,
              'type': p.type,
              if (p.label != null && p.label!.isNotEmpty) 'label': p.label,
            },
        ],
        'emails': [
          for (final e in c.emails)
            {
              'value': e.value,
              'type': e.type,
              if (e.label != null && e.label!.isNotEmpty) 'label': e.label,
            },
        ],
        'company': c.company,
        'department': c.department,
        'title': c.title,
        'avatar': c.avatar,
        'extraFields': [
          for (final f in c.extraFields)
            {
              'key': f.key,
              'value': f.rawValue,
              if (f.components != null) 'components': f.components,
              if (f.type != null && f.type!.isNotEmpty) 'type': f.type,
              if (f.label != null && f.label!.isNotEmpty) 'label': f.label,
            },
        ],
        'note': c.note,
        'birthday': c.birthday?.toVCard4Date(),
      };

  /// 接入系统账号（幂等）：创建账号与系统日历，并完成首次镜像同步。
  Future<SystemAccountSyncResult> enable({
    bool contacts = true,
    bool calendar = true,
    bool importOther = true,
  }) async {
    if (!bridge.isSupported) {
      return const SystemAccountSyncResult(error: '仅 Android 支持系统账号同步');
    }
    try {
      await bridge.ensureAccount(accountName: kSystemAccountName);
    } catch (e) {
      return SystemAccountSyncResult(error: '创建系统账号失败：$e');
    }
    return sync(contacts: contacts, calendar: calendar, importOther: importOther);
  }

  Future<void> remove() async {
    if (!bridge.isSupported) return;
    await bridge.removeAccount();
    // 清理本地与系统日历的同步状态；本地联系人/日程数据保留
    final states = await db.getSyncStates(calendarStateAccountId);
    for (final s in states) {
      final uid = s['item_uid'] as String? ?? '';
      if (uid.isNotEmpty) await db.deleteSyncState(calendarStateAccountId, uid);
    }
  }

  Future<SystemAccountSyncResult> sync({
    bool contacts = true,
    bool calendar = true,
    bool importOther = true,
  }) async {
    if (!bridge.isSupported) {
      return const SystemAccountSyncResult(error: '仅 Android 支持系统账号同步');
    }
    final st = await bridge.status();
    // v0.3.1：原生通道不可用（后台无界面引擎插件未就绪、通道异常等）时 status() 会退化为
    // supported:false / contactsCount:0，绝不能据此判定「系统侧为空」而传播删除。
    if (!st.supported) {
      return const SystemAccountSyncResult(error: '系统账号通道不可用，已跳过本次系统同步（不会删除任何数据）');
    }
    // v0.3.1：联系人账号「神奇通讯录」本次是否缺失——缺失意味着系统侧镜像为空（新建/被清理），
    // 不能当作「用户在系统侧删除了联系人」而传播删除。
    final contactsAccountMissing = !st.contactsAccountExists;
    // v0.3.5：恢复 v0.3.1 的自愈条件——仅在账号缺失时修复账号，
    // 不因 Settings / 分组诊断值反复调用 ensureAccount（避免自写触发同步循环）。
    if (!st.accountExists || contactsAccountMissing) {
      try {
        await bridge.ensureAccount(accountName: kSystemAccountName);
      } catch (e) {
        return SystemAccountSyncResult(error: '系统账号不可用：$e');
      }
    }
    var c = const _Counter();
    var e = const _Counter();
    var imported = 0;
    try {
      if (contacts) {
        c = await _syncContacts(freshContactsAccount: contactsAccountMissing);
        // v0.3.3：系统通讯录其他账号分账号缓存刷新（只读系统 → 缓存，不推远程、不镜像神奇通讯录）
        await _syncSystemCache();
      }
      if (calendar) {
        e = await _syncCalendar();
        if (importOther) imported = await _importOtherCalendars();
      }
    } catch (err) {
      return SystemAccountSyncResult(
        contactsPulled: c.pulled,
        contactsUpdated: c.updated,
        contactsPushed: c.pushed,
        contactsDeleted: c.deleted,
        eventsPulled: e.pulled,
        eventsUpdated: e.updated,
        eventsPushed: e.pushed,
        eventsDeleted: e.deleted,
        imported: imported,
        error: '$err',
      );
    }
    final errs = <String>[
      if (c.error != null && c.error!.isNotEmpty) '联系人：${c.error}',
      if (e.error != null && e.error!.isNotEmpty) '日历：${e.error}',
    ];
    return SystemAccountSyncResult(
      contactsPulled: c.pulled,
      contactsUpdated: c.updated,
      contactsPushed: c.pushed,
      contactsDeleted: c.deleted,
      eventsPulled: e.pulled,
      eventsUpdated: e.updated,
      eventsPushed: e.pushed,
      eventsDeleted: e.deleted,
      imported: imported,
      error: errs.isEmpty ? null : errs.join('；'),
    );
  }

  /// v0.3.3：刷新系统通讯录中其他账号（小米账号 / 本机 / Google 等，排除「神奇通讯录」与旧「神奇日程」）
  /// 的分账号缓存：按系统账号名称建立系统类通讯录，仅写入缓存；不推送远程 CardDAV，
  /// 也不镜像到「神奇通讯录」账号（防止死循环）。返回本次新增的缓存联系人数量。
  Future<int> importOtherAccountContacts() => _syncSystemCache();

  Future<int> _syncSystemCache() async {
    final st = await bridge.status();
    if (!st.supported || !st.contactsPermission) return 0;
    final rows = await bridge.pullOtherContacts();
    // 读取失败或系统侧确无联系人时不删缓存，避免误清
    if (rows.isEmpty) return 0;
    final now = DateTime.now().toUtc();
    final locals = await db.getContacts();
    final byRaw = <String, Contact>{
      for (final c in locals.where((c) => c.isSystemCached)) c.nativeRawId!: c,
    };
    final seenRawIds = <String>{};
    var created = 0;
    for (final n in rows) {
      final rawId = n.rawContactId;
      if (rawId.isEmpty) continue;
      seenRawIds.add(rawId);
      final bookId = await SystemContactCacheBooks.ensureBook(
        db,
        accountType: n.accountType,
        accountName: n.accountName,
      );
      final hash = _payloadHash(n);
      final existing = byRaw[rawId];
      if (existing == null) {
        final contact = Contact.create(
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
          extraFields: n.extraFields,
          note: n.note,
          birthday: n.birthday,
          syncBirthday: false,
          syncEvents: false,
        ).copyWith(
          nativeRawId: rawId,
          nativeAccountName: n.accountName,
          nativeAccountType: n.accountType,
          nativeSyncHash: hash,
          updatedAt: now,
        );
        await db.saveContact(contact, bumpVersion: false);
        await db.addContactToBook(contact.uid, bookId);
        byRaw[rawId] = contact;
        created++;
        continue;
      }
      if (existing.nativeSyncHash != hash) {
        final merged = existing.copyWith(
          displayName: n.displayName.trim().isEmpty ? existing.displayName : n.displayName.trim(),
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
          extraFields: n.extraFields,
          note: n.note,
          birthday: n.birthday,
          clearBirthday: n.birthday == null,
          syncBirthday: false,
          syncEvents: false,
          nativeSyncHash: hash,
          updatedAt: now,
        );
        await db.saveContact(merged, bumpVersion: false);
        await db.updateContactSystemCacheMeta(
          existing.uid,
          rawContactId: rawId,
          accountName: n.accountName,
          accountType: n.accountType,
        );
        byRaw[rawId] = merged;
      }
      if (!existing.bookIds.contains(bookId)) {
        await db.addContactToBook(existing.uid, bookId);
      }
    }
    // 系统侧已删除的 raw contact → 硬删除缓存（不推远程）
    for (final entry in byRaw.entries) {
      if (seenRawIds.contains(entry.key)) continue;
      await db.deleteContact(entry.value.uid, hard: true);
    }
    return created;
  }

  // ---------------- 联系人 ----------------

  Future<_Counter> _syncContacts({bool freshContactsAccount = false}) async {
    final stBefore = await bridge.status();
    // v0.3.1：通道不可用 / 无通讯录权限时，pullContacts 无法区分「系统侧为空」与「读取失败」，
    // 必须整体跳过联系人同步（不拉取、不推送、不删除）。
    if (!stBefore.supported) {
      return const _Counter(error: '系统账号通道不可用，已跳过联系人同步');
    }
    if (!stBefore.contactsPermission) {
      return const _Counter(error: '未授予通讯录权限，已跳过联系人同步');
    }
    final rows = await bridge.pullContacts();
    if (rows == null) {
      return const _Counter(error: '读取系统通讯录失败，已跳过联系人同步');
    }
    // v0.3.6：系统侧标记删除（DELETED=1）的 SOURCE_ID，用于支持删光/批量删传播
    final deletedSourceIds = await bridge.pullDeletedContactSourceIds();
    // v0.3.6：与联系人页可见性一致——仅属于已禁用远程通讯录（无任何启用通讯录归属）的联系人
    // 不推送到「神奇通讯录」，从而小米分账号显示的数量不含已禁用远程通讯录的联系人。
    final books = await db.getAddressBooks();
    final knownBookIds = books.map((b) => b['id'] as String).toSet();
    final enabledBookIds = books
        .where((b) => (b['enabled'] as int? ?? 1) == 1)
        .map((b) => b['id'] as String)
        .toSet();
    bool isMirrorable(Contact c) =>
        !c.isSystemCached &&
        (c.bookIds.isEmpty ||
            c.bookIds.any((id) => enabledBookIds.contains(id) || !knownBookIds.contains(id)));

    // v0.3.3：系统其他账号缓存联系人不镜像到「神奇通讯录」，防止把系统联系人当成远程联系人同步
    final allLocalsSnapshot = await db.getContacts(includeDeleted: true);
    final deletedUids =
        allLocalsSnapshot.where((c) => c.deleted).map((c) => c.uid).toSet();
    final localsSnapshot = allLocalsSnapshot.where((c) => !c.deleted).toList();
    final locals = <Contact>[...localsSnapshot.where((c) => !c.isSystemCached)];
    final now = DateTime.now().toUtc();
    var pulled = 0, updated = 0, deleted = 0, pushed = 0, skipped = 0;
    final seen = <String>{};

    for (final n in rows) {
      // v0.3.6：远端删除后的本地墓碑仍在系统中残留时，不据此复活，由下方全量推送移除系统 raw contact
      if (n.sourceId.isNotEmpty && deletedUids.contains(n.sourceId)) continue;
      final nativeHash = _payloadHash(n);
      Contact? local;
      if (n.sourceId.isNotEmpty) {
        local = locals.where((c) => c.uid == n.sourceId).firstOrNull;
      }
      local ??= locals
          .where((c) => c.nativeId != null && c.nativeId == n.providerId)
          .firstOrNull;
      local ??= locals
          .where((c) =>
              c.nativeId == null &&
              !seen.contains(c.uid) &&
              contactMatches(c, _contactFromRow(n)))
          .firstOrNull;

      if (local == null) {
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
          extraFields: n.extraFields,
          note: n.note,
          birthday: n.birthday,
          syncBirthday: true,
          syncEvents: true,
        ).copyWith(nativeId: n.providerId, nativeSyncHash: nativeHash, updatedAt: now);
        await db.saveContact(created, bumpVersion: false);
        await db.updateContactNativeMeta(created.uid,
            nativeId: n.providerId, nativeSyncHash: nativeHash);
        // v0.3.4：不再归属遗留的「系统通讯录」占位项
        // v0.3.1：系统通讯录「神奇通讯录」中新建的联系人 → 落到默认写入的远程 CardDAV 通讯录，
        // 由 SyncEngine 推送到远端；无可用远程通讯录时仅保留系统与缓存。
        final targetBook = await _defaultRemoteContactBookId();
        if (targetBook != null) {
          await db.addContactToBook(created.uid, targetBook);
        }
        locals.add(created);
        seen.add(created.uid);
        pulled++;
        continue;
      }
      seen.add(local.uid);
      final localHash = _localHash(local);
      final lastHash = local.nativeSyncHash;
      final nativeNewer = n.updatedAt != null &&
          n.updatedAt! > local.updatedAt.millisecondsSinceEpoch;

      if (localHash == nativeHash) {
        if (local.nativeId != n.providerId || lastHash != nativeHash) {
          await db.updateContactNativeMeta(local.uid,
              nativeId: n.providerId, nativeSyncHash: nativeHash);
        }
        skipped++;
        continue;
      }

      final localChanged = lastHash != null && localHash != lastHash;
      final nativeChanged = lastHash == null || nativeHash != lastHash;
      bool applyNative;
      if (lastHash == null) {
        // 历史数据无同步快照：按更新时间取新
        applyNative = nativeNewer;
      } else if (localChanged && nativeChanged) {
        applyNative = nativeNewer;
      } else if (nativeChanged) {
        applyNative = true;
      } else {
        applyNative = false;
      }

      if (applyNative) {
        final merged = local.copyWith(
          displayName:
              n.displayName.trim().isEmpty ? local.displayName : n.displayName.trim(),
          // v0.3.6：系统侧允许清空姓名分段/字段，按系统侧值覆盖而不是保留旧值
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
          extraFields: n.extraFields,
          note: n.note,
          birthday: n.birthday,
          clearBirthday: n.birthday == null,
          updatedAt: DateTime.now().toUtc(),
        );
        await db.saveContact(merged);
        await db.updateContactNativeMeta(local.uid,
            nativeId: n.providerId, nativeSyncHash: nativeHash);
        updated++;
      }
      // 否则保持本地内容：在随后的推送阶段覆盖回系统账号
    }

    // 系统侧删除传播：曾在系统账号中（有同步快照）但本次拉取缺失的本地联系人 → 软删除本地
    final rowUids = rows
        .where((r) => r.sourceId.isNotEmpty)
        .map((r) => r.sourceId)
        .toSet();
    // v0.3.3：系统其他账号缓存联系人不镜像到「神奇通讯录」，防止把系统联系人当成远程联系人同步
    final mirrored =
        locals.where((c) => c.nativeSyncHash != null && isMirrorable(c)).toList();
    final missing = [
      for (final c in mirrored)
        if (!seen.contains(c.uid) && !rowUids.contains(c.uid)) c,
    ];
    // v0.3.1 误删熔断 + v0.3.6 显式删除标记：
    //  - 账号刚重建（freshContactsAccount）→ 不传播删除，重新推回系统；
    //  - 拉取为空 / 单次缺失超过一半（≥3 条）属于批量异常 → 仅当缺失项全部带有系统侧 DELETED=1
    //    标记时才认定为用户真实删光/批量删，否则熔断并重新推回系统；
    //  - 正常的单条 / 少量删除仍会三端同步删除。
    final explicitAllDeleted = missing.isNotEmpty &&
        missing.every((c) => deletedSourceIds.contains(c.uid));
    final batchSuspicious =
        rows.isEmpty || (mirrored.length >= 3 && missing.length * 2 > mirrored.length);
    final deleteFuse =
        freshContactsAccount || (batchSuspicious && !explicitAllDeleted);
    if (missing.isNotEmpty && !deleteFuse) {
      for (final c in missing) {
        await db.deleteContact(c.uid);
        deleted++;
      }
    }

    // 本地 → 系统：全量对账推送（仅启用通讯录中可见、非系统缓存联系人；已禁用远程通讯录专属联系人排除）
    final latest = await db.getContacts();
    final mirrorable = latest.where(isMirrorable).toList();
    // v0.3.6：不再镜像的联系人清除系统绑定元数据，避免重新启用通讯录后被误判为「系统侧删除」
    for (final c in latest.where((c) => !isMirrorable(c))) {
      if (c.nativeSyncHash != null || (c.nativeId ?? '').isNotEmpty) {
        await db.updateContactNativeMeta(c.uid,
            clearNativeId: true, clearNativeSyncHash: true);
      }
    }
    final payload = [
      for (final c in mirrorable)
        {...contactPayload(c), 'providerId': c.nativeId ?? ''},
    ];
    final idMap = await bridge.pushContacts(payload);
    for (final c in mirrorable) {
      final pid = idMap[c.uid];
      final hash = _localHash(c);
      if (c.nativeSyncHash != hash || (pid != null && pid.isNotEmpty && c.nativeId != pid)) {
        await db.updateContactNativeMeta(
          c.uid,
          nativeId: (pid != null && pid.isNotEmpty) ? pid : null,
          nativeSyncHash: hash,
        );
        pushed++;
      }
    }
    await bridge.ackContacts();
    return _Counter(
      pulled: pulled,
      updated: updated,
      pushed: pushed,
      deleted: deleted,
      skipped: skipped,
    );
  }

  /// v0.3.1：系统侧新建联系人默认写入的远程 CardDAV 通讯录（设置项 → 首个启用且可写）。
  Future<String?> _defaultRemoteContactBookId() async {
    final settings = await db.allSettings();
    final books = await db.getAddressBooks();
    return SyncTargets.defaultRemoteBook(settings, books);
  }

  Contact _contactFromRow(SystemContactRow n) => Contact(
        uid: 'sysacc_probe_${n.providerId}',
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
        extraFields: n.extraFields,
        note: n.note,
        birthday: n.birthday,
        createdAt: DateTime.now().toUtc(),
        updatedAt: DateTime.now().toUtc(),
      );

  String _localHash(Contact c) => _hashContactFields(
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

  String _payloadHash(SystemContactRow n) => _hashContactFields(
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

  String _hashContactFields({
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
    final extra = extraFields.map(_extraFieldFingerprint).toList()..sort();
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

  /// v0.3.7：社交字段参与系统侧内容哈希时做协议/键名归一：
  /// vCard 的 X-QQ / X-SKYPE 与 Android 读回的 IMPP+协议名视为同一字段，
  /// 协议大小写/别名（QQ / google_talk 等）以及 `qq:123` 这类 URI 前缀不影响比对，
  /// 避免仅因系统通讯录存储形态不同而误判「系统侧修改」造成三端漂移。
  String _extraFieldFingerprint(ContactField f) {
    if (!f.isSocial) return f.fingerprint;
    var proto = (f.type ?? '').trim();
    final tl = proto.toLowerCase();
    if (proto.isEmpty || tl == 'custom') {
      if (f.key.startsWith('X-')) {
        proto = f.key.substring(2);
      } else if ((f.label ?? '').trim().isNotEmpty) {
        proto = f.label!.trim();
      }
    }
    proto = ContactTypeMappings.canonicalProtocol(proto);
    if (proto.isEmpty) proto = 'other';
    var value = f.value.trim();
    final idx = value.lastIndexOf(':');
    if (idx >= 0 && idx < value.length - 1) value = value.substring(idx + 1).trim();
    return 'IMPP|$value|$proto';
  }

  // ---------------- 日程 ----------------

  /// v0.2.0：VTODO 任务映射到系统日历事件时使用确定性前缀 UID。
  static const String kTaskProjectionUidPrefix = 'sqtaks_task_';
  static const String kTaskProjectionMarker = '[SQTaks任务]';

  String _projectedUid(String uid) =>
      uid.startsWith(kTaskProjectionUidPrefix) ? uid : '$kTaskProjectionUidPrefix$uid';

  String _cacheUidFromProjected(String uid) => uid.startsWith(kTaskProjectionUidPrefix)
      ? uid.substring(kTaskProjectionUidPrefix.length)
      : uid;

  String _taskDescription(ScheduleItem i) =>
      '$kTaskProjectionMarker uid=${i.uid};status=${i.status.value};priority=${i.priority}\n${i.description}';

  String _stripTaskDescription(String desc) {
    final idx = desc.indexOf('\n');
    if (!desc.startsWith(kTaskProjectionMarker)) return desc;
    return idx < 0 ? '' : desc.substring(idx + 1);
  }

  bool _isLocalEventToMirror(ScheduleItem i, Set<String> disabledCalendarIds) {
    if (i.kind != ItemKind.event && i.kind != ItemKind.task) return false;
    if (i.deleted) return false;
    if (i.uid.startsWith(kNativeImportUidPrefix) || i.uid.startsWith(kTaskProjectionUidPrefix)) {
      return false;
    }
    if (i.calendarId == kNativeImportCalendarId) return false;
    // v0.3.0：已禁用同步的分类不镜像到系统日历（系统侧多余事件由全量对账推送移除）
    if (disabledCalendarIds.contains(i.calendarId)) return false;
    if (i.kind == ItemKind.task) {
      return (i.startAt ?? i.effectiveStart ?? i.dueAt) != null;
    }
    return (i.startAt ?? i.effectiveStart) != null;
  }

  Map<String, Object?> _eventPayload(ScheduleItem i) {
    final isTask = i.kind == ItemKind.task;
    final uid = isTask ? _projectedUid(i.uid) : i.uid;
    final title = isTask ? '【任务】${i.title}' : i.title;
    final description = isTask ? _taskDescription(i) : i.description;
    final allDay = i.allDay;
    final effectiveStart = isTask
        ? (i.startAt ?? i.effectiveStart ?? i.dueAt)
        : (i.startAt ?? i.effectiveStart);
    int? s;
    int? e;
    if (allDay) {
      final sd = DateUtilsX.allDayDate(effectiveStart!);
      s = DateTime.utc(sd.year, sd.month, sd.day).millisecondsSinceEpoch;
      final ed = DateUtilsX.allDayEndExclusive(i);
      e = DateTime.utc(ed.year, ed.month, ed.day).millisecondsSinceEpoch;
    } else {
      final st = effectiveStart!.toUtc();
      s = st.millisecondsSinceEpoch;
      final rawEnd = i.endAt?.toUtc().millisecondsSinceEpoch;
      e = (rawEnd == null || rawEnd <= s) ? s + 3600000 : rawEnd;
    }
    final rrule = i.rrule ?? '';
    return {
      'uid': uid,
      'title': title,
      'description': description,
      'location': i.location,
      'startMs': s,
      'endMs': e,
      'allDay': allDay,
      'rrule': rrule,
      'hash': _eventHash(
        uid: uid,
        title: title,
        description: description,
        location: i.location,
        startMs: s,
        endMs: e,
        allDay: allDay,
        rrule: rrule,
      ),
    };
  }

  String _itemHash(ScheduleItem i) {
    final p = _eventPayload(i);
    return p['hash'] as String;
  }

  String _eventRowHash(SystemEventRow r, String uid) => _eventHash(
        uid: uid,
        title: r.title,
        description: r.description,
        location: r.location,
        startMs: r.startMs ?? 0,
        endMs: r.endMs ?? 0,
        allDay: r.allDay,
        rrule: r.rrule,
      );

  /// 规范化 RRULE：顺序无关；派生生日事件按起始日期重建月日锚点，
  /// 避免 Android/ROM 改写 RRULE 或 all-day 时间戳导致的哈希抖动。
  String _canonicalRRule(String uid, String rrule, int startMs) {
    final normalized = rrule
        .trim()
        .toUpperCase()
        .split(';')
        .where((s) => s.isNotEmpty)
        .toList()
      ..sort();
    return normalized.join(';');
  }

  String _eventHash({
    required String uid,
    required String title,
    required String description,
    required String location,
    required int startMs,
    required int endMs,
    required bool allDay,
    required String rrule,
  }) {
    final raw = [
      normalizeTitle(title),
      description.trim(),
      location.trim(),
      startMs.toString(),
      endMs.toString(),
      allDay ? '1' : '0',
      _canonicalRRule(uid, rrule, startMs),
    ].join('|');
    return sha256.convert(utf8.encode(raw)).toString();
  }

  ScheduleItem _itemFromRow(SystemEventRow r,
      {required String uid, required String calendarId, ItemKind kind = ItemKind.event}) {
    final now = DateTime.now().toUtc();
    final startMs = r.startMs!;
    final endMs = r.endMs ?? startMs + 3600000;
    final isTask = kind == ItemKind.task;
    var title = r.title.trim().isEmpty ? '未命名日程' : r.title.trim();
    if (isTask && title.startsWith('【任务】')) title = title.substring(4).trim();
    return ScheduleItem(
      uid: uid,
      kind: kind,
      title: title,
      description: isTask ? _stripTaskDescription(r.description) : r.description,
      location: r.location,
      calendarId: calendarId,
      startAt: DateTime.fromMillisecondsSinceEpoch(startMs, isUtc: true),
      endAt: DateTime.fromMillisecondsSinceEpoch(endMs <= startMs ? startMs + 86400000 : endMs, isUtc: true),
      dueAt: isTask
          ? DateTime.fromMillisecondsSinceEpoch(
              endMs <= startMs ? startMs + 86400000 : endMs,
              isUtc: true)
          : null,
      allDay: r.allDay,
      rrule: r.rrule.trim().isEmpty ? null : r.rrule.trim(),
      createdAt: now,
      updatedAt: now,
      alarmMinutes: const [15],
    );
  }

  Future<_Counter> _syncCalendar() async {
    const accountId = calendarStateAccountId;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    var pulled = 0, updated = 0, pushed = 0, deleted = 0, skipped = 0;

    // 1) 拉取系统账号日历 → 合并到本地
    final rows = await bridge.pullEvents();
    final stBefore = await bridge.status();
    final pullUsable = rows.isNotEmpty || stBefore.eventsCount == 0;
    final states = await db.getSyncStates(accountId);
    final stateMap = {for (final s in states) s['item_uid'] as String: s};
    final seen = <String>{};

    for (final r in rows) {
      if (r.startMs == null) continue;
      final uid = r.uid.trim().isNotEmpty ? r.uid.trim() : 'sysacc_event_${r.providerId}';
      seen.add(uid);
      final cacheUid = _cacheUidFromProjected(uid);
      final nativeHash = _eventRowHash(r, uid);
      final local = await db.getItemByUid(cacheUid);
      final state = stateMap[uid];
      final lastHash = state?['local_hash'] as String?;

      if (local == null || local.deleted) {
        // 本地不存在：新建（系统侧新建，或本地删除后系统仍有 → 由本地删除优先，不复活）
        if (local != null && local.deleted) {
          skipped++;
          continue;
        }
        if (state != null || uid.startsWith(kTaskProjectionUidPrefix)) {
          // 曾经同步但本地已硬删除，或任务投影没有对应缓存任务：不复活
          skipped++;
          continue;
        }
        final created = _itemFromRow(r, uid: uid, calendarId: 'local_work');
        await db.saveItem(created, bumpVersion: false);
        await db.upsertSyncState({
          'account_id': accountId,
          'item_uid': uid,
          'remote_href': 'system',
          'local_hash': nativeHash,
          'last_synced_at': nowMs,
        });
        pulled++;
        continue;
      }

      final localHash = _itemHash(local);
      if (localHash == nativeHash) {
        if (lastHash != nativeHash) {
          await db.upsertSyncState({
            'account_id': accountId,
            'item_uid': uid,
            'remote_href': 'system',
            'local_hash': nativeHash,
            'last_synced_at': nowMs,
          });
        }
        skipped++;
        continue;
      }
      final localChanged = lastHash == null || localHash != lastHash;
      final nativeChanged = lastHash == null || nativeHash != lastHash;
      bool applyNative;
      if (lastHash == null) {
        // 未记录过同步快照（例如旧版本写入）：系统侧刚创建/变更的（dirty）以系统为准，否则保留本地
        applyNative = r.dirty;
      } else if (localChanged && nativeChanged) {
        // 双方都改：系统侧有过未同步的编辑（dirty）以系统为准，否则本地优先（推回系统）
        applyNative = r.dirty;
      } else if (nativeChanged) {
        applyNative = true;
      } else {
        applyNative = false;
      }
      if (applyNative) {
        final merged = _itemFromRow(
          r,
          uid: cacheUid,
          calendarId: local.calendarId,
          kind: local.kind,
        ).copyWith(
          status: local.status,
          priority: local.priority,
          createdAt: local.createdAt,
          alarmMinutes: local.alarmMinutes,
        );
        await db.saveItem(merged, bumpVersion: false);
        await db.upsertSyncState({
          'account_id': accountId,
          'item_uid': uid,
          'remote_href': 'system',
          'local_hash': nativeHash,
          'last_synced_at': nowMs,
        });
        updated++;
      }
    }

    // 2) 系统侧删除传播：曾同步过的事件在本次拉取中缺失 → 本地软删除（拉取异常时跳过）
    if (pullUsable) {
      final latestStates = await db.getSyncStates(accountId);
      final disabledCalIds = await db.getDisabledCalendarIds();
      for (final s in latestStates) {
        final uid = s['item_uid'] as String? ?? '';
        if (uid.isEmpty || seen.contains(uid)) continue;
        final cacheUid = _cacheUidFromProjected(uid);
        final local = await db.getItemByUid(cacheUid);
        if (local == null) {
          await db.deleteSyncState(accountId, uid);
          continue;
        }
        if (local.deleted) continue;
        if (!_isLocalEventToMirror(local, disabledCalIds)) continue;
        await db.deleteItem(cacheUid);
        await db.deleteSyncState(accountId, uid);
        deleted++;
      }
    }

    // 3) 本地 → 系统：全量对账推送
    final all = await db.getItems();
    final disabledCalIds = await db.getDisabledCalendarIds();
    final toMirror = all.where((i) => _isLocalEventToMirror(i, disabledCalIds)).toList();
    // v0.3.0：已禁用分类的条目清除系统账号同步快照，避免重新启用时被误判为「系统侧删除」
    final byUid = {for (final i in all) i.uid: i};
    for (final s in await db.getSyncStates(accountId)) {
      final uid = s['item_uid'] as String? ?? '';
      if (uid.isEmpty) continue;
      final item = byUid[_cacheUidFromProjected(uid)];
      if (item == null || item.deleted) continue;
      if (disabledCalIds.contains(item.calendarId)) {
        await db.deleteSyncState(accountId, uid);
      }
    }
    final payload = [for (final i in toMirror) _eventPayload(i)];
    await bridge.pushEvents(payload);
    final stateAfter = {
      for (final s in await db.getSyncStates(accountId)) s['item_uid'] as String: s,
    };
    for (final i in toMirror) {
      final h = _itemHash(i);
      final projectedUid = i.kind == ItemKind.task ? _projectedUid(i.uid) : i.uid;
      final prev = stateAfter[projectedUid];
      if (prev == null || prev['local_hash'] != h) {
        await db.upsertSyncState({
          'account_id': accountId,
          'item_uid': projectedUid,
          'remote_href': 'system',
          'local_hash': h,
          'last_synced_at': nowMs,
        });
        pushed++;
      }
    }
    await bridge.ackEvents();
    return _Counter(pulled: pulled, updated: updated, pushed: pushed, deleted: deleted, skipped: skipped);
  }

  // ---------------- 只读导入系统其他日历 ----------------

  Future<int> _importOtherCalendars() async {
    final now = DateTime.now();
    final from = now.subtract(const Duration(days: 30));
    final to = now.add(const Duration(days: 365));
    final rows = await bridge.pullOtherEvents(
      fromMs: from.millisecondsSinceEpoch,
      toMs: to.millisecondsSinceEpoch,
    );
    final calendar = await db.getCalendar(kNativeImportCalendarId);
    if (calendar == null) {
      await db.upsertCalendar({
        'id': kNativeImportCalendarId,
        'name': kNativeImportCalendarName,
        'color_hex': kNativeImportCalendarColor,
        'kind': 'event',
        'source_type': 'native_import',
        'visible': 1,
        'sync_enabled': 1,
        'sort_order': await db.nextCalendarSortOrder(),
      });
    }
    final existingImported = await db.getItems(calendarIds: [kNativeImportCalendarId]);
    final byUid = {for (final i in existingImported) i.uid: i};
    if (rows.isEmpty) {
      // 没有可导入数据（或读取失败）：不做删除，避免误清空
      return 0;
    }
    final all = await db.getItems();
    final otherFingerprints = {
      for (final i in all)
        if (i.calendarId != kNativeImportCalendarId && !i.uid.startsWith(kNativeImportUidPrefix))
          itemFingerprint(i),
    };
    final seen = <String>{};
    var changed = 0;
    for (final r in rows) {
      if (r.startMs == null) continue;
      final uid = '$kNativeImportUidPrefix${r.providerId}';
      seen.add(uid);
      final item = _itemFromRow(r, uid: uid, calendarId: kNativeImportCalendarId);
      if (otherFingerprints.contains(itemFingerprint(item))) continue;
      final existing = byUid[uid];
      if (existing == null) {
        await db.saveItem(item, bumpVersion: false);
        changed++;
      } else if (_itemHash(existing) != _itemHash(item)) {
        await db.saveItem(item.copyWith(createdAt: existing.createdAt), bumpVersion: false);
        changed++;
      }
    }
    for (final i in existingImported) {
      if (!seen.contains(i.uid)) {
        await db.deleteItem(i.uid, hard: true);
        changed++;
      }
    }
    return changed;
  }
}

class _Counter {
  final int pulled;
  final int updated;
  final int pushed;
  final int deleted;
  final int skipped;
  final String? error;
  const _Counter({
    this.pulled = 0,
    this.updated = 0,
    this.pushed = 0,
    this.deleted = 0,
    this.skipped = 0,
    this.error,
  });
}
