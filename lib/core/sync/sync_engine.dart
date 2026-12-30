import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:xml/xml.dart';

import '../database/app_database.dart';
import '../models/address_book.dart';
import '../models/contact.dart';
import '../models/schedule_item.dart';
import '../platform/native_calendar.dart';
import '../platform/system_account.dart';
import '../utils/date_utils.dart';
import '../utils/ical_codec.dart';
import '../utils/vcard_codec.dart';
import 'calendar_relay.dart';
import 'dedupe.dart';
import 'sync_targets.dart';
import 'system_account_sync.dart';

enum SyncProtocol { webdav, caldav, carddav, native }
enum SyncDirection { twoWay, pullOnly, pushOnly }

const String _caldavNs = 'urn:ietf:params:xml:ns:caldav';
const String _carddavNs = 'urn:ietf:params:xml:ns:carddav';
const String _appleIcalNs = 'http://apple.com/ns/ical/';

/// v0.3.0：任务（VTODO）只有带日期时才能映射到系统日历/远端集合；
/// 无日期任务仅保留在缓存并标记「未同步」，不参与推送。
bool isItemSyncable(ScheduleItem item) {
  if (item.kind == ItemKind.task) {
    return (item.startAt ?? item.effectiveStart ?? item.dueAt) != null;
  }
  return (item.startAt ?? item.effectiveStart) != null;
}

class SyncResult {
  final String accountName;
  final int pulled;
  final int pushed;
  final int conflicts;
  final int merged;
  final String? error;
  const SyncResult(this.accountName,
      {this.pulled = 0, this.pushed = 0, this.conflicts = 0, this.merged = 0, this.error});
  bool get ok => error == null;
  @override
  String toString() =>
      '$accountName: 拉取 $pulled / 推送 $pushed / 冲突 $conflicts'
      '${merged > 0 ? ' / 去重合并 $merged' : ''}${error == null ? '' : ' · $error'}';
}

class _RemoteCalendar {
  final Uri url;
  final String name;
  final Set<String> components;
  const _RemoteCalendar(this.url, this.name, this.components);
}

class _RemoteAddressBook {
  final Uri url;
  final String name;
  final bool readOnly;
  const _RemoteAddressBook(this.url, this.name, this.readOnly);
}

class _BookStats {
  int pulled = 0;
  int pushed = 0;
  int conflicts = 0;
  int merged = 0;
  final List<String> errors = [];
}

class _RemoteResource {
  final String href;
  final String etag;
  final String ics;
  const _RemoteResource(this.href, this.etag, this.ics);
}

/// v0.2.0：系统 ↔ 远端中介的远端协议客户端，SQLite 仅作缓存与对账索引。
/// - CalDAV（Synology Calendar / DAViCal）：calendar-home-set 发现 →
///   PROPFIND 日历集合 → REPORT calendar-query → PUT/DELETE + ETag（只同步已存在集合）。
/// - CardDAV（Synology Contacts）：REPORT addressbook-query → vCard 3.0 双向推送。
/// - WebDAV：读写共享目录下的 calendar.ics / tasks.ics，基于 ETag 增量合并。
/// - Native：平台原生日历 MethodChannel 双向同步（含 VTODO 映射为系统日历事件）。
class SyncEngine {
  SyncEngine(
      {http.Client? client,
      FlutterSecureStorage? storage,
      this.allowSelfSigned = true,
      Future<String?> Function(String accountId)? secretReader})
      : _client = client,
        _storage = storage ?? const FlutterSecureStorage(),
        _secretReader = secretReader;

  final http.Client? _client;
  final FlutterSecureStorage _storage;
  final bool allowSelfSigned;
  final Future<String?> Function(String accountId)? _secretReader;

  static const synologyHelp = [
    'Synology Calendar 自 2.4.0 起不再由 WebDAV Server 提供 CalDAV 服务，请选择「CalDAV（群晖 Calendar）」。',
    'CalDAV 端口：HTTP 5000 / HTTPS 5001（2.5.0 起已关闭 38008 / 38443）；自定义反代端口可直接填写完整 URL。',
    '不支持 QuickConnect，请改用 DDNS、域名或内网 IP。',
    'macOS / iOS 要求受信任证书，建议 DDNS + Let\'s Encrypt；自签证书可勾选「忽略证书校验」。',
    'iOS 不支持非 ASCII 账号名，建议使用英文 DSM 账号。',
    'CalDAV URL 以「套件设置 → CalDAV 账号」复制值为准。',
    '不支持 Kerberos 认证。',
  ];

  static const synologyCardDavHelp = [
    '群晖 Contacts 仅支持 vCard 3.0；本应用写出 vCard 3.0，读取兼容 4.0。',
    'CardDAV 地址以「Synology Contacts → 设置 → CardDAV 账号」复制的地址簿 URL 为准。',
    '不支持 QuickConnect，请使用 DDNS、域名或内网 IP。',
    '生日写入 BDAY；纪念日/事件按 Apple/Synology 约定写入 X-ABDATE + X-ABLabel。',
    '同步后在联系人详情中开启「生日同步到日程 / 事件同步到日程」，即可生成每年全天事件。',
  ];

  /// 群晖常见 CalDAV 地址推断；若已输入完整 URL 则原样保留端口。
  static String guessSynologyCalDav(String host, String username) {
    var h = host.trim().replaceFirst(RegExp(r'^https?://'), '').replaceAll(RegExp(r'/+$'), '');
    if (h.contains('/caldav')) return h.startsWith('http') ? h : 'https://$h';
    final parts = h.split(':');
    final hostname = parts.first;
    final port = parts.length > 1 ? parts[1] : '5001';
    return 'https://$hostname:$port/caldav/$username/';
  }

  Future<void> saveSecret(String accountId, String secret) =>
      _storage.write(key: 'sync_secret_$accountId', value: secret);

  Future<void> deleteSecret(String accountId) async {
    try {
      await _storage.delete(key: 'sync_secret_$accountId');
    } catch (_) {}
  }

  Future<String?> readSecret(String accountId) async {
    if (_secretReader != null) return _secretReader(accountId);
    try {
      return await _storage.read(key: 'sync_secret_$accountId');
    } catch (_) {
      return null;
    }
  }

  Future<void> removeSecret(String accountId) =>
      _storage.delete(key: 'sync_secret_$accountId');

  http.Client _createClient({required bool allowSelfSigned}) {
    if (_client != null) return _client;
    if (!allowSelfSigned || kIsWeb) return http.Client();
    final native = HttpClient();
    native.badCertificateCallback = (X509Certificate cert, String host, int port) => true;
    final proxy = Platform.environment['HTTP_PROXY'] ?? Platform.environment['http_proxy'];
    if (proxy != null && proxy.isNotEmpty) {
      final endpoint = proxy.replaceFirst(RegExp(r'^https?://'), '').replaceAll(RegExp(r'/+$'), '');
      native.findProxy = (uri) => 'PROXY $endpoint';
    }
    return IOClient(native);
  }

  Future<SyncResult> syncAccount(Map<String, Object?> account) async {
    final id = account['id'] as String;
    final name = account['display_name'] as String? ?? id;
    final protocol = account['protocol'] as String? ?? 'caldav';
    final enabled = (account['enabled'] as int? ?? 1) == 1;
    if (!enabled) return SyncResult(name, error: '账户已禁用');
    final selfSigned = (account['allow_self_signed'] as int? ?? 1) == 1;
    final client = _createClient(allowSelfSigned: selfSigned && allowSelfSigned);
    final ownsClient = _client == null;
    SyncResult result;
    try {
      final secret = await readSecret(id);
      if (protocol != 'native') {
        // v0.3.8：把遗留「我的日程 / 我的任务」系统桶条目归入默认远程日历分类，保证应用内新建/系统新建的
        // 条目也能同步到远端（应用只做缓存中继，不保留只落系统或只落本地的孤岛）。
        try {
          await adoptSystemBucketItems();
        } catch (e) {
          debugPrint('SyncEngine adopt system buckets failed: $e');
        }
      }
      switch (protocol) {
        case 'native':
          result = await _syncNative(account, name);
        case 'webdav':
          result = await _syncWebDav(client, account, name, secret ?? '');
        case 'caldav':
          result = await _syncCalDav(client, account, name, secret ?? '');
        case 'carddav':
          result = await _syncCardDav(client, account, name, secret ?? '');
        default:
          result = SyncResult(name, error: '未知协议 $protocol');
      }
    } catch (e) {
      result = SyncResult(name, error: '$e');
    } finally {
      if (ownsClient) client.close();
    }
    if (result.ok) {
      final now = DateTime.now().millisecondsSinceEpoch;
      await AppDatabase.instance.markSyncAccountSuccess(id, at: now);
    } else {
      await AppDatabase.instance.setSyncAccountError(id, result.error);
    }
    return result;
  }

  Future<SyncResult> syncAll() async {
    final accounts = await AppDatabase.instance.getSyncAccounts();
    var pulled = 0, pushed = 0, conflicts = 0, merged = 0;
    final errors = <String>[];
    for (final acc in accounts) {
      final r = await syncAccount(acc);
      pulled += r.pulled;
      pushed += r.pushed;
      conflicts += r.conflicts;
      merged += r.merged;
      if (r.error != null) errors.add('${r.accountName}: ${r.error}');
    }
    return SyncResult('全部同步',
        pulled: pulled,
        pushed: pushed,
        conflicts: conflicts,
        merged: merged,
        error: errors.isEmpty ? null : errors.join('；'));
  }

  /// v0.3.8：把内置系统桶「我的日程 / 我的任务」中的条目归入默认远程日历分类。
  /// 与联系人「系统新建联系人落默认远程通讯录」一致：存在可用的远程 CalDAV 分类时，
  /// 系统桶不再作为孤岛，条目统一由该远程分类承载并镜像到系统日历。
  Future<int> adoptSystemBucketItems() async {
    final settings = await AppDatabase.instance.allSettings();
    final calendars = await AppDatabase.instance.getCalendars();
    final accounts = await AppDatabase.instance.getSyncAccounts();
    final disabled = await AppDatabase.instance.getDisabledCalendarIds();
    var moved = 0;
    for (final kind in ItemKind.values) {
      final remote = SyncTargets.defaultRemoteCalendar(settings, calendars, accounts, kind);
      if (remote == null) continue;
      final remoteId = remote['id'] as String;
      final bucketId = kind == ItemKind.event ? 'local_work' : 'tasks_work';
      if (remoteId == bucketId || disabled.contains(bucketId)) continue;
      final items = await AppDatabase.instance.getItems(calendarIds: [bucketId], kind: kind);
      for (final item in items) {
        await AppDatabase.instance.saveItem(
          item.copyWith(calendarId: remoteId, updatedAt: DateTime.now().toUtc()),
        );
        moved++;
      }
    }
    return moved;
  }

  // ---------- 原生日历 ----------
  Future<SyncResult> _syncNative(Map<String, Object?> account, String name) async {
    // v0.0.8：Android 走系统账号（账号 + SyncAdapter 模型，联系人/日历双向实时同步）；
    // 桌面端保持原生日历桥接。
    if (!kIsWeb && Platform.isAndroid) {
      final service = SystemAccountSyncService();
      final settings = await AppDatabase.instance.allSettings();
      final r = await service.sync(
        contacts: (settings['system_account_contacts_enabled'] ?? '1') != '0',
        calendar: (settings['system_account_calendar_enabled'] ?? '1') != '0',
        importOther: (settings['system_account_import_other'] ?? '1') != '0',
      );
      return SyncResult(
        name,
        pulled: r.contactsPulled + r.eventsPulled + r.imported,
        pushed: r.contactsPushed + r.eventsPushed,
        error: r.error,
      );
    }
    final bridge = NativeCalendarBridge.instance;
    final granted = await bridge.requestPermission();
    if (!granted) return SyncResult(name, error: '未获得系统日历权限');
    // v0.3.8：桌面原生日历同样按「系统 ↔ 缓存 ↔ 远端」中继模型做三方对账：
    // 以 sync_state(account_id) 记录 uid ↔ 系统 LocalId（win_*）映射与内容快照，
    // 仅在内容变化时 upsert / delete，避免旧版每次全量写入导致系统日历重复堆积与回声循环。
    final accountId = account['id'] as String? ?? 'native_desktop';
    final now = DateTime.now();
    final from = now.subtract(const Duration(days: 30));
    final to = now.add(const Duration(days: 365));
    final remote = await bridge.fetchEvents(from, to);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final settings = await AppDatabase.instance.allSettings();
    final calendars = await AppDatabase.instance.getCalendars();
    final accounts = await AppDatabase.instance.getSyncAccounts();
    final defaultEventCalId = SyncTargets.defaultRemoteCalendar(
          settings,
          calendars,
          accounts,
          ItemKind.event,
        )?['id'] as String? ??
        (calendars.any((c) => c['id'] == 'local_work')
            ? 'local_work'
            : calendars
                    .where((c) =>
                        c['kind'] == ItemKind.event.value &&
                        c['source_type'] != 'native_import')
                    .firstOrNull?['id'] as String? ??
                'local_work');
    final states = await AppDatabase.instance.getSyncStates(accountId);
    final stateMap = {for (final s in states) s['item_uid'] as String: s};
    final stateByHref = <String, String>{
      for (final s in states)
        if (((s['remote_href'] as String?) ?? '').isNotEmpty)
          s['remote_href'] as String: s['item_uid'] as String,
    };
    final disabledCals = await AppDatabase.instance.getDisabledCalendarIds();
    final seen = <String>{};
    var pulled = 0, pushed = 0;

    // 1) 系统日历 → 缓存
    // 桌面原生桥 fetchEvents 返回 List<ScheduleItem>（由 ICalCodec 解码），
    // 先转成 SystemEventRow 以复用 CalendarRelayCodec 的任务元数据还原。
    for (final row in remote) {
      if (row.startAt == null) continue;
      final rawUid = row.uid.trim();
      if (rawUid.isEmpty) continue;
      final uid = stateByHref[rawUid] ?? rawUid;
      seen.add(uid);
      final cacheUid = CalendarRelayCodec.cacheUid(uid);
      final nativeHash = CalendarRelayCodec.desktopItemHash(row);
      final desktopRow = _desktopSystemEventRow(row);
      final local = await AppDatabase.instance.getItemByUid(cacheUid);
      final state = stateMap[uid];
      final lastHash = state?['local_hash'] as String?;

      if (local == null || local.deleted) {
        if (local != null && local.deleted) continue;
        if (state != null || CalendarRelayCodec.isTaskProjectionUid(uid)) continue;
        final created = CalendarRelayCodec.itemFromRow(
          desktopRow,
          uid: uid,
          calendarId: defaultEventCalId,
        ).copyWith(allDay: false, clearRrule: true);
        await AppDatabase.instance.saveItem(created, bumpVersion: false);
        await AppDatabase.instance.upsertSyncState({
          'account_id': accountId,
          'item_uid': uid,
          'remote_href': rawUid,
          'local_hash': nativeHash,
          'last_synced_at': nowMs,
        });
        pulled++;
        continue;
      }

      final localHash = CalendarRelayCodec.desktopItemHash(local);
      if (localHash == nativeHash) {
        if (lastHash != nativeHash || state?['remote_href'] != rawUid) {
          await AppDatabase.instance.upsertSyncState({
            'account_id': accountId,
            'item_uid': uid,
            'remote_href': rawUid,
            'local_hash': nativeHash,
            'last_synced_at': nowMs,
          });
        }
        continue;
      }
      final localChanged = lastHash != null && localHash != lastHash;
      final nativeChanged = lastHash == null || nativeHash != lastHash;
      bool applyNative;
      if (lastHash == null) {
        applyNative = true;
      } else if (localChanged && nativeChanged) {
        applyNative = false; // 本地优先，随后推回系统
      } else if (nativeChanged) {
        applyNative = true;
      } else {
        applyNative = false;
      }
      if (applyNative) {
        final merged = CalendarRelayCodec.itemFromRow(
          desktopRow,
          uid: cacheUid,
          calendarId: local.calendarId,
          kind: local.kind,
          status: local.kind == ItemKind.task ? local.status : null,
          priority: local.kind == ItemKind.task ? local.priority : null,
          createdAt: local.createdAt,
          alarmMinutes: local.alarmMinutes,
        ).copyWith(
          allDay: local.allDay,
          rrule: local.rrule,
          updatedAt: DateTime.now().toUtc(),
        );
        await AppDatabase.instance.saveItem(merged, bumpVersion: false);
        await AppDatabase.instance.upsertSyncState({
          'account_id': accountId,
          'item_uid': uid,
          'remote_href': rawUid,
          'local_hash': nativeHash,
          'last_synced_at': nowMs,
        });
        pulled++;
      }
    }

    // 2) 系统侧删除传播（仅窗口内已同步条目；拉取为空视为异常/空日历，熔断不删）
    var mirroredInWindow = 0;
    final missing = <Map<String, Object?>>[];
    for (final s in states) {
      final uid = s['item_uid'] as String? ?? '';
      if (uid.isEmpty) continue;
      final cacheUid = CalendarRelayCodec.cacheUid(uid);
      final local = await AppDatabase.instance.getItemByUid(cacheUid);
      if (local == null) {
        await AppDatabase.instance.deleteSyncState(accountId, uid);
        continue;
      }
      if (local.deleted) continue;
      final start = local.effectiveStart;
      if (start == null || start.isBefore(from) || start.isAfter(to)) continue;
      if (!CalendarRelayCodec.isLocalEventToMirror(local, disabledCals)) continue;
      mirroredInWindow++;
      if (!seen.contains(uid)) missing.add(s);
    }
    final batchSuspicious =
        remote.isEmpty || (mirroredInWindow >= 3 && missing.length * 2 > mirroredInWindow);
    if (missing.isNotEmpty && !batchSuspicious) {
      for (final s in missing) {
        final uid = s['item_uid'] as String;
        await AppDatabase.instance.deleteItem(CalendarRelayCodec.cacheUid(uid));
        await AppDatabase.instance.deleteSyncState(accountId, uid);
        pulled++;
      }
    }

    // 3) 缓存 → 系统：仅推送新增 / 内容变化的条目
    final all = await AppDatabase.instance.getItems();
    final toMirror =
        all.where((i) => CalendarRelayCodec.isLocalEventToMirror(i, disabledCals)).toList();
    final freshStates = await AppDatabase.instance.getSyncStates(accountId);
    final freshMap = {for (final s in freshStates) s['item_uid'] as String: s};
    final mirrorUids = <String>{};
    for (final item in toMirror) {
      final projected = CalendarRelayCodec.mirroredUid(item);
      mirrorUids.add(projected);
      final h = CalendarRelayCodec.desktopItemHash(item);
      final st = freshMap[projected];
      if (st != null && st['local_hash'] == h) continue;
      ScheduleItem toPush;
      if (item.kind == ItemKind.task) {
        final start = item.startAt ?? item.effectiveStart ?? item.dueAt;
        if (start == null) continue;
        toPush = item.copyWith(
          uid: projected,
          kind: ItemKind.event,
          title: '【任务】${item.title}',
          description: CalendarRelayCodec.taskDescription(item),
          startAt: start,
          endAt: item.endAt ?? start.add(const Duration(hours: 1)),
          clearDueAt: true,
        );
      } else {
        toPush = item;
      }
      if (toPush.allDay) {
        // Windows WinRT 桥按时间戳解析 DTSTART，全天条目推送前转为 UTC 零点定时区间，
        // 内容哈希仍按全天投影计算，读回后不会误判为修改。
        final sd = DateUtilsX.allDayDate(toPush.effectiveStart!);
        final ed = DateUtilsX.allDayEndExclusive(toPush);
        toPush = toPush.copyWith(
          allDay: false,
          startAt: DateTime.utc(sd.year, sd.month, sd.day),
          endAt: DateTime.utc(ed.year, ed.month, ed.day),
        );
      }
      final newId = await bridge.upsertEvent(toPush);
      if (newId == null || newId.isEmpty) continue;
      final oldHref = (st?['remote_href'] as String?) ?? '';
      if (oldHref.isNotEmpty && oldHref != newId) {
        // 原生桥不支持按 UID 原地更新：先创建新事件成功后再删除旧事件，避免重复堆积
        try {
          await bridge.deleteEvent(oldHref);
        } catch (_) {}
      }
      await AppDatabase.instance.upsertSyncState({
        'account_id': accountId,
        'item_uid': projected,
        'remote_href': newId,
        'local_hash': h,
        'last_synced_at': nowMs,
      });
      pushed++;
    }

    // 4) 本地已删除 / 不再镜像的条目：从系统日历移除并清理同步状态
    final stateAfter = await AppDatabase.instance.getSyncStates(accountId);
    for (final s in stateAfter) {
      final uid = s['item_uid'] as String? ?? '';
      if (uid.isEmpty || mirrorUids.contains(uid)) continue;
      final href = (s['remote_href'] as String?) ?? '';
      if (href.isNotEmpty) {
        try {
          await bridge.deleteEvent(href);
        } catch (_) {}
      }
      await AppDatabase.instance.deleteSyncState(accountId, uid);
      pushed++;
    }
    return SyncResult(name, pulled: pulled, pushed: pushed);
  }

  /// 桌面原生日历读回的 ScheduleItem → SystemEventRow，供 CalendarRelayCodec 复用任务元数据还原。
  SystemEventRow _desktopSystemEventRow(ScheduleItem i) => SystemEventRow(
        uid: i.uid,
        providerId: i.uid,
        title: i.title,
        description: i.description,
        location: i.location,
        rrule: i.rrule ?? '',
        startMs: i.startAt?.toUtc().millisecondsSinceEpoch,
        endMs: i.endAt?.toUtc().millisecondsSinceEpoch,
        allDay: i.allDay,
      );

  // ---------- WebDAV ----------
  Future<SyncResult> _syncWebDav(http.Client client, Map<String, Object?> account,
      String name, String secret) async {
    final base = (account['base_url'] as String? ?? '').trim();
    if (base.isEmpty) return SyncResult(name, error: '未填写 WebDAV 地址');
    final uri = Uri.parse(base.endsWith('/') ? base : '$base/');
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final accountId = account['id'] as String;

    final prop = await _request(client, 'PROPFIND', uri,
        headers: {...headers, 'Depth': '0', 'Content-Type': 'application/xml'},
        body: '<?xml version="1.0"?><D:propfind xmlns:D="DAV:"><D:prop><D:getetag/></D:prop></D:propfind>');
    final remoteETag = _propfindETag(prop.body);

    // v0.3.8：WebDAV 是单个共享 .ics 文件，必须「整体读取 → 三端合并 → 整体写回」。
    // 旧实现只 PUT 变更条目会把文件里其它日程全部抹掉，且不拉取远端修改与删除。
    final getResp = await client.get(uri, headers: headers);
    String? remoteBody;
    if (getResp.statusCode == 200) {
      remoteBody = getResp.body;
    } else if (getResp.statusCode != 404) {
      return SyncResult(name, error: 'WebDAV GET ${getResp.statusCode}');
    }
    final remoteItems =
        remoteBody == null ? <ScheduleItem>[] : ICalCodec.decodeCalendar(remoteBody);
    final remoteMap = {for (final i in remoteItems) i.uid: i};
    final states = await AppDatabase.instance.getSyncStates(accountId);
    final stateMap = {for (final s in states) s['item_uid'] as String: s};
    final disabledCals = await AppDatabase.instance.getDisabledCalendarIds();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    var pulled = 0, pushed = 0;
    final merged = <String, ScheduleItem>{};

    // 1) 远端 → 缓存
    for (final entry in remoteMap.entries) {
      final uid = entry.key;
      final remote = entry.value;
      final local = await AppDatabase.instance.getItemByUid(uid);
      final state = stateMap[uid];
      final remoteHash = itemContentHash(remote);
      final lastHash = state?['local_hash'] as String?;
      if (local == null) {
        final created = remote.copyWith(
          createdAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
        );
        await AppDatabase.instance.saveItem(created, bumpVersion: false);
        await _markSynced(accountId, uid, remoteETag,
            href: uri.toString(), lastSyncedAt: nowMs, localHash: remoteHash);
        pulled++;
        merged[uid] = created;
        continue;
      }
      if (local.deleted) {
        // 本地已删除：不进入 merged，整体写回时从远端移除
        continue;
      }
      final localHash = itemContentHash(local);
      if (localHash == remoteHash) {
        if (lastHash != remoteHash) {
          await _markSynced(accountId, uid, remoteETag,
              href: uri.toString(), lastSyncedAt: nowMs, localHash: remoteHash);
        }
        merged[uid] = local;
        continue;
      }
      final localChanged = lastHash != null && localHash != lastHash;
      final remoteChanged = lastHash == null || remoteHash != lastHash;
      final remoteWins = lastHash == null
          ? remote.updatedAt.isAfter(local.updatedAt)
          : remoteChanged && (!localChanged || remote.updatedAt.isAfter(local.updatedAt));
      if (remoteWins) {
        final saved = remote.copyWith(
          id: local.id,
          calendarId: local.calendarId,
          version: local.version + 1,
          createdAt: local.createdAt,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
        );
        await AppDatabase.instance.saveItem(saved, bumpVersion: false);
        await _markSynced(accountId, uid, remoteETag,
            href: uri.toString(), lastSyncedAt: nowMs, localHash: remoteHash);
        pulled++;
        merged[uid] = saved;
      } else {
        merged[uid] = local;
      }
    }

    // 2) 远端删除传播：曾同步过、本地未修改且远端已消失的条目 → 本地软删除
    final locals = await AppDatabase.instance.getItems(includeDeleted: true);
    final localByUid = {for (final i in locals) i.uid: i};
    for (final s in states) {
      final uid = s['item_uid'] as String? ?? '';
      if (uid.isEmpty || remoteMap.containsKey(uid)) continue;
      final local = localByUid[uid];
      if (local == null || local.deleted) continue;
      if (disabledCals.contains(local.calendarId)) continue;
      final lastHash = s['local_hash'] as String?;
      if (lastHash != null && itemContentHash(local) == lastHash) {
        await AppDatabase.instance.deleteItem(uid);
        await AppDatabase.instance.deleteSyncState(accountId, uid);
        pulled++;
      }
    }

    // 3) 缓存 → 合并集合（本地新增 / 修改；本地已删除不进入 merged 以从远端移除）
    // v0.3.8：第 2 步可能软删了「远端已删除」的条目，必须刷新快照，否则第 2 步前的
    // locals 中该条目仍是 deleted=false，会被重新合并并整体 PUT 回远端（删除传播失效 + 回声循环）。
    final localsAfterDelete = await AppDatabase.instance.getItems(includeDeleted: true);
    final localByUidAfterDelete = {for (final i in localsAfterDelete) i.uid: i};
    for (final item in localsAfterDelete) {
      if (disabledCals.contains(item.calendarId)) continue;
      if (item.deleted) continue;
      if (merged.containsKey(item.uid)) continue;
      if (remoteMap.containsKey(item.uid)) continue;
      if (item.uid.contains('-conflict-')) continue;
      if (!isItemSyncable(item)) continue;
      merged[item.uid] = item;
    }
    // 已禁用分类的远端条目原样保留，避免整体写回时误删
    for (final entry in remoteMap.entries) {
      if (merged.containsKey(entry.key)) continue;
      final local = localByUidAfterDelete[entry.key];
      if (local != null && local.deleted) continue;
      if (local != null && disabledCals.contains(local.calendarId)) {
        merged[entry.key] = entry.value;
      }
    }

    // 4) 按 UID 集合与逐条内容哈希比较，有差异才整体 PUT
    final mergedList = merged.values.toList();
    final mergedHashes = {for (final i in mergedList) i.uid: itemContentHash(i)};
    final remoteHashes = {for (final i in remoteItems) i.uid: itemContentHash(i)};
    final sameSet = mergedHashes.length == remoteHashes.length &&
        mergedHashes.entries.every((e) => remoteHashes[e.key] == e.value);
    if (!sameSet || remoteBody == null) {
      final encoded = ICalCodec.encodeCalendar(mergedList);
      final put = await client.put(uri,
          headers: {...headers, 'Content-Type': 'text/calendar; charset=utf-8'}, body: encoded);
      if (put.statusCode < 200 || put.statusCode >= 300) {
        return SyncResult(name, pulled: pulled, pushed: pushed, error: 'WebDAV PUT ${put.statusCode}');
      }
      final newETag = put.headers['etag'] ?? remoteETag ?? '';
      for (final item in mergedList) {
        final h = itemContentHash(item);
        final prev = stateMap[item.uid];
        if (prev == null || prev['local_hash'] != h) pushed++;
        await _markSynced(accountId, item.uid, newETag,
            href: uri.toString(), lastSyncedAt: nowMs, localHash: h);
      }
    }
    // 清理不再存在于合并集合的残留状态（本地墓碑由 SyncHub 末尾统一硬删除）
    final mergedUids = merged.keys.toSet();
    for (final s in states) {
      final uid = s['item_uid'] as String? ?? '';
      if (uid.isEmpty || mergedUids.contains(uid)) continue;
      final local = localByUidAfterDelete[uid];
      if (local == null || local.deleted) {
        await AppDatabase.instance.deleteSyncState(accountId, uid);
      }
    }
    return SyncResult(name, pulled: pulled, pushed: pushed);
  }

  // ---------- CalDAV（Synology Calendar / DAViCal） ----------
  Future<SyncResult> _syncCalDav(http.Client client, Map<String, Object?> account,
      String name, String secret) async {
    final base = (account['base_url'] as String? ?? '').trim();
    if (base.isEmpty) return SyncResult(name, error: '未填写 CalDAV 地址');
    final uri = Uri.parse(base.endsWith('/') ? base : '$base/');
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final accountId = account['id'] as String;

    final remoteCalendars = await _discoverCalendars(client, uri, headers);
    if (remoteCalendars.isEmpty) {
      return SyncResult(name, error: '未发现任何 CalDAV 日历集合，请检查 URL 与账号权限');
    }

    var pulled = 0, pushed = 0, conflicts = 0, merged = 0;
    final existingCals = await AppDatabase.instance.getCalendars();
    var nextCalSort = 0;
    for (final c in existingCals) {
      final sort = (c['sort_order'] as int?) ?? 0;
      if (sort >= nextCalSort) nextCalSort = sort + 10;
    }
    for (final remoteCal in remoteCalendars) {
      final components = remoteCal.components.toList();
      for (final comp in components) {
        final kind = comp == 'VTODO' ? ItemKind.task : ItemKind.event;
        final externalUrl = remoteCal.url.toString();
        Map<String, Object?>? existingCal;
        for (final c in existingCals) {
          if (c['external_url'] == externalUrl && c['kind'] == kind.value) {
            existingCal = c;
            break;
          }
        }
        final localCalId = existingCal?['id'] as String? ??
            'caldav_${accountId}_${_safeName(remoteCal.name)}_${kind.value}';
        await AppDatabase.instance.upsertCalendar({
          'id': localCalId,
          'name': existingCal?['name'] ??
              '${account['provider'] == 'synology' ? '群晖' : 'CalDAV'} · ${remoteCal.name}',
          'alias': existingCal?['alias'],
          'color_hex': existingCal?['color_hex'] ??
              (kind == ItemKind.event ? '#2563EB' : '#16806A'),
          'kind': kind.value,
          'source_type': 'caldav',
          'source_account': accountId,
          'external_url': externalUrl,
          'visible': existingCal?['visible'] ?? 1,
          'sync_enabled': existingCal?['sync_enabled'] ?? 1,
          'sort_order': existingCal?['sort_order'] ?? nextCalSort++,
        });
        // v0.3.0：已禁用的分类（日程/任务分类）不同步：不拉取、不推送、不删除，重新启用后增量恢复
        if ((existingCal?['sync_enabled'] as int? ?? 1) == 0) continue;

        // v0.3.8：存在可用远程日历分类时，把遗留「我的日程/我的任务」系统桶归入默认远程分类
        await adoptSystemBucketItems();

        final resources = await _reportCalendar(client, remoteCal.url, headers, comp);
        final states = await AppDatabase.instance.getSyncStates(accountId);
        final stateMap = {for (final s in states) s['item_uid'] as String: s};
        final calStates = states.where((s) {
          final h = s['remote_href'] as String? ?? '';
          return h.startsWith(externalUrl);
        }).toList();
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final remoteHrefs = <String>{};

        for (final res in resources) {
          final href = remoteCal.url.resolve(res.href).toString();
          remoteHrefs.add(href);
          final decoded = ICalCodec.decodeCalendar(res.ics, fallbackCalendar: localCalId);
          for (final raw in decoded) {
            if (raw.kind != kind) continue;
            final item = raw.copyWith(calendarId: localCalId);
            final existing = await AppDatabase.instance.getItemByUid(item.uid);
            final state = stateMap[item.uid];
            final remoteEtag = res.etag;

            if (existing == null) {
              final candidate = await _findFingerprintCandidate(item, localCalId, stateMap);
              if (candidate != null) {
                final remoteNewer = item.updatedAt.isAfter(candidate.updatedAt);
                final candState = stateMap[candidate.uid];
                final oldHref = candState?['remote_href'] as String?;
                final hasOtherHref =
                    oldHref != null && oldHref.isNotEmpty && oldHref != href;
                if (remoteNewer) {
                  if (hasOtherHref) {
                    try {
                      await client.delete(Uri.parse(oldHref),
                          headers: {'Authorization': headers['Authorization']!});
                    } catch (_) {}
                  }
                  await AppDatabase.instance.deleteItem(candidate.uid, hard: true);
                  if (stateMap.containsKey(candidate.uid)) {
                    await AppDatabase.instance.deleteSyncState(accountId, candidate.uid);
                  }
                  await AppDatabase.instance.saveItem(
                    item.copyWith(
                      calendarId: localCalId,
                      createdAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
                      updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
                    ),
                    bumpVersion: false,
                  );
                  await _markSynced(accountId, item.uid, remoteEtag, href: href, lastSyncedAt: nowMs);
                  merged++;
                  pulled++;
                } else if (hasOtherHref) {
                  // 本地已更新且已绑定其他远端资源：删除这个重复的远端副本
                  try {
                    await client.delete(Uri.parse(href),
                        headers: {'Authorization': headers['Authorization']!});
                  } catch (_) {}
                  merged++;
                } else {
                  // 本地更新或时间相同：以本地内容覆盖该远端资源，并采用远端 UID 作为统一身份，
                  // 避免服务器保留原 UID 导致后续重复匹配/重复写入
                  final localToPush = candidate.copyWith(uid: item.uid, calendarId: localCalId);
                  final putResp = await client.put(Uri.parse(href),
                      headers: {...headers, 'Content-Type': 'text/calendar; charset=utf-8'},
                      body: ICalCodec.encodeCalendar([localToPush]));
                  if (putResp.statusCode >= 200 && putResp.statusCode < 300) {
                    if (candidate.uid != item.uid) {
                      await AppDatabase.instance.deleteItem(candidate.uid, hard: true);
                      if (stateMap.containsKey(candidate.uid)) {
                        await AppDatabase.instance.deleteSyncState(accountId, candidate.uid);
                      }
                    }
                    await AppDatabase.instance.saveItem(localToPush, bumpVersion: false);
                    await _markSynced(accountId, item.uid,
                        putResp.headers['etag'] ?? remoteEtag,
                        href: href,
                        lastSyncedAt: candidate.updatedAt.millisecondsSinceEpoch);
                    merged++;
                    pushed++;
                  }
                }
                continue;
              }
              await AppDatabase.instance.saveItem(
                item.copyWith(
                  createdAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
                  updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
                ),
                bumpVersion: false,
              );
              await _markSynced(accountId, item.uid, remoteEtag,
                  href: href, lastSyncedAt: nowMs, localHash: itemContentHash(item));
              pulled++;
            } else {
              // v0.3.8：内容一致时仅刷新同步快照，不重写本地 updatedAt，避免「拉取 → 刷新时间 → 再推送」回声
              final localHash = itemContentHash(existing);
              final remoteHash = itemContentHash(item);
              final same = localHash == remoteHash;
              if (state == null) {
                if (same) {
                  await _markSynced(accountId, item.uid, remoteEtag,
                      href: href, lastSyncedAt: nowMs, localHash: remoteHash);
                } else if (item.updatedAt.isAfter(existing.updatedAt)) {
                  await AppDatabase.instance.saveItem(
                    item.copyWith(
                      id: existing.id,
                      calendarId: existing.calendarId,
                      version: existing.version + 1,
                      createdAt: existing.createdAt,
                      updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
                    ),
                    bumpVersion: false,
                  );
                  await _markSynced(accountId, item.uid, remoteEtag,
                      href: href, lastSyncedAt: nowMs, localHash: remoteHash);
                  pulled++;
                } else {
                  // 保留本地内容并绑定远端 href，由推送阶段写回同一资源
                  await AppDatabase.instance.upsertSyncState({
                    'account_id': accountId,
                    'item_uid': item.uid,
                    'remote_etag': remoteEtag,
                    'remote_href': href,
                    'local_hash': localHash,
                    'last_synced_at': 0,
                  });
                }
              } else {
                final last = state['last_synced_at'] as int? ?? 0;
                final lastHash = state['local_hash'] as String?;
                final localChanged = existing.updatedAt.millisecondsSinceEpoch > last;
                final hasEtag = remoteEtag.isNotEmpty &&
                    ((state['remote_etag'] as String?) ?? '').isNotEmpty;
                final remoteChanged = hasEtag ? remoteEtag != state['remote_etag'] : !same;
                if (same) {
                  if (remoteChanged || lastHash != remoteHash) {
                    await _markSynced(accountId, item.uid, remoteEtag,
                        href: href, lastSyncedAt: nowMs, localHash: remoteHash);
                  }
                } else if (remoteChanged && localChanged) {
                  // v0.2.0：双向对等，系统与远端同时修改 → 入队差异审阅，由用户裁决，不静默覆盖
                  if (state['conflict_payload'] != remoteEtag) {
                    await AppDatabase.instance.enqueueConflict(
                      uid: item.uid,
                      entity: 'item',
                      accountId: accountId,
                      remoteHref: href,
                      remoteEtag: remoteEtag,
                      local: existing.toMap(),
                      remote: item.toMap(),
                    );
                    await AppDatabase.instance.upsertSyncState({
                      ...state,
                      'account_id': accountId,
                      'item_uid': item.uid,
                      'remote_etag': state['remote_etag'],
                      'remote_href': href,
                      'last_synced_at': last,
                      'conflict_payload': remoteEtag,
                    });
                    conflicts++;
                  }
                } else if (remoteChanged) {
                  await AppDatabase.instance.saveItem(
                    item.copyWith(
                      id: existing.id,
                      calendarId: existing.calendarId,
                      version: existing.version + 1,
                      createdAt: existing.createdAt,
                      updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
                    ),
                    bumpVersion: false,
                  );
                  await _markSynced(accountId, item.uid, remoteEtag,
                      href: href, lastSyncedAt: nowMs, localHash: remoteHash);
                  pulled++;
                }
                // 仅本地修改：由推送阶段写回同一 href
              }
            }
          }
        }

        // 远端删除：服务端已不存在的资源，在本地未修改时同步删除
        for (final st in calStates) {
          final href = st['remote_href'] as String? ?? '';
          if (href.isEmpty || remoteHrefs.contains(href)) continue;
          final uid = st['item_uid'] as String;
          final local = await AppDatabase.instance.getItemByUid(uid);
          final last = st['last_synced_at'] as int? ?? 0;
          if (local == null || local.deleted) {
            await AppDatabase.instance.deleteSyncState(accountId, uid);
            continue;
          }
          if (local.updatedAt.millisecondsSinceEpoch <= last) {
            await AppDatabase.instance.deleteItem(uid);
            await AppDatabase.instance.deleteSyncState(accountId, uid);
            pulled++;
          }
        }

        // 推送该清单下的本地新增/变更/删除条目（仅当前账户映射的清单，避免污染其他清单）
        final locals = await AppDatabase.instance.getItems(
            calendarIds: [localCalId], kind: kind, includeDeleted: true);
        final freshStates = await AppDatabase.instance.getSyncStates(accountId);
        final freshMap = {for (final s in freshStates) s['item_uid'] as String: s};
        for (final item in locals) {
          if (item.uid.contains('-conflict-')) continue;
          // 无日期任务仅缓存不同步（不推送、不删除远端）
          if (!isItemSyncable(item) && !item.deleted) continue;
          final st = freshMap[item.uid];
          final last = st?['last_synced_at'] as int? ?? 0;
          if (st != null && item.updatedAt.millisecondsSinceEpoch <= last) continue;
          if (item.deleted && st == null) continue;
          final href = (st?['remote_href'] as String?) ??
              remoteCal.url.resolve('${_safeUid(item.uid)}.ics').toString();
          final target = Uri.parse(href);
          if (item.deleted) {
            final resp = await client.delete(target,
                headers: {'Authorization': headers['Authorization']!});
            if (resp.statusCode == 204 || resp.statusCode == 200 || resp.statusCode == 404) {
              pushed++;
              // 远端已删除：直接清理同步状态，本地墓碑由 SyncHub 末尾统一硬删除
              await AppDatabase.instance.deleteSyncState(accountId, item.uid);
            }
          } else {
            final resp = await client.put(target,
                headers: {...headers, 'Content-Type': 'text/calendar; charset=utf-8'},
                body: ICalCodec.encodeCalendar([item]));
            if (resp.statusCode >= 200 && resp.statusCode < 300) {
              pushed++;
              await _markSynced(accountId, item.uid, resp.headers['etag'],
                  href: href,
                  lastSyncedAt: item.updatedAt.millisecondsSinceEpoch,
                  localHash: itemContentHash(item));
            }
          }
        }
        await AppDatabase.instance.markCalendarSynced(localCalId, at: nowMs);
      }
    }
    return SyncResult(name, pulled: pulled, pushed: pushed, conflicts: conflicts, merged: merged);
  }

  /// 首次同步/跨 UID 兜底：按内容指纹在本地查找可能是同一条的日程或任务。
  /// 优先当前清单的条目，其次尚无本账户同步状态的本地条目；派生事件与冲突副本不参与。
  Future<ScheduleItem?> _findFingerprintCandidate(
      ScheduleItem remote, String localCalId, Map<String, Object?> stateMap) async {
    final all = await AppDatabase.instance.getItems();
    final fp = itemFingerprint(remote);
    final candidates = all
        .where((c) =>
            c.uid != remote.uid &&
            !c.uid.contains('-conflict-') &&
            (c.calendarId == localCalId || !stateMap.containsKey(c.uid)) &&
            itemFingerprint(c) == fp)
        .toList();
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) {
      final aSame = a.calendarId == localCalId ? 0 : 1;
      final bSame = b.calendarId == localCalId ? 0 : 1;
      if (aSame != bSame) return aSame.compareTo(bSame);
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return candidates.first;
  }

  /// 标准 CalDAV 发现：calendar-home-set → 日历集合（含 VEVENT / VTODO 能力）。
  Future<List<_RemoteCalendar>> _discoverCalendars(
      http.Client client, Uri base, Map<String, String> headers) async {
    final homeSets = <Uri>[];
    final propBody = '<?xml version="1.0"?><D:propfind xmlns:D="DAV:" xmlns:C="$_caldavNs">'
        '<D:prop><D:resourcetype/><C:calendar-home-set/><C:current-user-principal/></D:prop></D:propfind>';
    final rootResp = await _request(client, 'PROPFIND', base,
        headers: {...headers, 'Depth': '0', 'Content-Type': 'application/xml; charset=utf-8'},
        body: propBody);
    if (rootResp.statusCode == 207 || rootResp.statusCode == 200) {
      homeSets.addAll(_extractHrefs(rootResp.body, 'calendar-home-set', base));
      for (final p in _extractHrefs(rootResp.body, 'current-user-principal', base)) {
        final pr = await _request(client, 'PROPFIND', p,
            headers: {...headers, 'Depth': '0', 'Content-Type': 'application/xml; charset=utf-8'},
            body: propBody);
        homeSets.addAll(_extractHrefs(pr.body, 'calendar-home-set', p));
      }
    }
    if (homeSets.isEmpty) homeSets.add(base);

    final ignored = <String>{...await _ignoredRemoteCalendars()};
    final found = <_RemoteCalendar>[];
    final seen = <String>{};
    for (final home in homeSets) {
      final listResp = await _request(client, 'PROPFIND', home,
          headers: {...headers, 'Depth': '1', 'Content-Type': 'application/xml; charset=utf-8'},
          body: '<?xml version="1.0"?><D:propfind xmlns:D="DAV:" xmlns:C="$_caldavNs">'
              '<D:prop><D:resourcetype/><D:displayname/><C:supported-calendar-component-set/></D:prop></D:propfind>');
      if (listResp.statusCode != 207 && listResp.statusCode != 200) continue;
      final doc = XmlDocument.parse(listResp.body);
      for (final resp in _elements(doc, 'response')) {
        final href = _elements(resp, 'href').map((e) => e.innerText.trim()).firstOrNull;
        if (href == null) continue;
        final rt = _elements(resp, 'resourcetype').firstOrNull;
        if (rt == null) continue;
        final isCalendar = _children(rt, 'calendar').any((e) =>
            e.namespaceUri == _caldavNs || (e.namespaceUri?.isEmpty ?? true));
        if (!isCalendar) continue;
        final lower = href.toLowerCase();
        if (lower.endsWith('.in/') ||
            lower.endsWith('.out/') ||
            lower.contains('schedule-inbox') ||
            lower.contains('schedule-outbox')) {
          continue;
        }
        final url = home.resolve(href);
        final urlStr = url.toString();
        if (ignored.contains(urlStr)) continue;
        if (!seen.add(urlStr)) continue;
        final displayName =
            _elements(resp, 'displayname').map((e) => e.innerText.trim()).firstOrNull;
        final comps = _elements(resp, 'comp')
            .map((e) => (e.getAttribute('name') ?? '').toUpperCase())
            .where((c) => c == 'VEVENT' || c == 'VTODO')
            .toSet();
        if (comps.isEmpty) comps.addAll(['VEVENT', 'VTODO']);
        found.add(_RemoteCalendar(url, displayName ?? '远程日历', comps));
      }
    }
    return found;
  }

  Future<List<_RemoteResource>> _reportCalendar(
      http.Client client, Uri calUri, Map<String, String> headers, String comp) async {
    final body = '<?xml version="1.0"?>'
        '<C:calendar-query xmlns:D="DAV:" xmlns:C="$_caldavNs">'
        '<D:prop><D:getetag/><C:calendar-data/></D:prop>'
        '<C:filter><C:comp-filter name="VCALENDAR"><C:comp-filter name="$comp"/>'
        '</C:comp-filter></C:filter></C:calendar-query>';
    final resp = await _request(client, 'REPORT', calUri,
        headers: {...headers, 'Depth': '1', 'Content-Type': 'application/xml; charset=utf-8'},
        body: body);
    if (resp.statusCode != 207 && resp.statusCode != 200) return [];
    final doc = XmlDocument.parse(resp.body);
    final out = <_RemoteResource>[];
    for (final r in _elements(doc, 'response')) {
      final href = _elements(r, 'href').map((e) => e.innerText.trim()).firstOrNull;
      final etag = _elements(r, 'getetag').map((e) => e.innerText.trim()).firstOrNull ?? '';
      final data = _elements(r, 'calendar-data').map((e) => e.innerText).firstOrNull;
      if (href != null && data != null && data.contains('BEGIN:VCALENDAR')) {
        out.add(_RemoteResource(href, etag, data));
      }
    }
    return out;
  }

  // ---------- CardDAV（Synology Contacts / 通用 CardDAV，多通讯录） ----------
  Future<SyncResult> _syncCardDav(http.Client client, Map<String, Object?> account,
      String name, String secret) async {
    final base = (account['base_url'] as String? ?? '').trim();
    if (base.isEmpty) return SyncResult(name, error: '未填写 CardDAV 地址簿 URL');
    final baseUri = Uri.parse(base.endsWith('/') ? base : '$base/');
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final accountId = account['id'] as String;

    final remoteBooks = await _discoverAddressBooks(client, baseUri, headers);
    if (remoteBooks.isEmpty) {
      return SyncResult(name, error: '未发现任何 CardDAV 通讯录（地址簿），请检查 URL 与账号权限');
    }
    var pulled = 0, pushed = 0, conflicts = 0, merged = 0;
    final errors = <String>[];
    final existingBooks = await AppDatabase.instance.getAddressBooks();
    const palette = ['#7C3AED', '#C2790A', '#B45373', '#0E7490', '#2563EB', '#16806A'];
    var colorIndex = 0;
    var nextBookSort = 0;
    for (final b in existingBooks) {
      final sort = (b['sort_order'] as int?) ?? 0;
      if (sort >= nextBookSort) nextBookSort = sort + 10;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final remoteBook in remoteBooks) {
      final bookUrl = remoteBook.url.toString();
      final bookId = AddressBook.remoteIdFor(accountId, bookUrl);
      Map<String, Object?>? existingBook;
      for (final b in existingBooks) {
        if (b['id'] == bookId) {
          existingBook = b;
          break;
        }
      }
      // 保留用户对该远程通讯录的启用/禁用选择、别名、颜色与排序；仅新发现的通讯录才追加到末尾
      final enabled = (existingBook?['enabled'] as int? ?? 1) == 1;
      await AppDatabase.instance.upsertAddressBook({
        'id': bookId,
        'name': remoteBook.name.isEmpty ? 'CardDAV 通讯录' : remoteBook.name,
        'alias': existingBook?['alias'],
        'color_hex': existingBook?['color_hex'] ?? palette[colorIndex++ % palette.length],
        'kind': 'carddav',
        'account_id': accountId,
        'url': bookUrl,
        'read_only': remoteBook.readOnly ? 1 : 0,
        'enabled': enabled ? 1 : 0,
        'last_synced_at': existingBook?['last_synced_at'],
        'created_at': existingBook?['created_at'] ?? nowMs,
        'sort_order': existingBook?['sort_order'] ?? nextBookSort,
      });
      if (existingBook == null) nextBookSort += 10;
      // 已禁用的远程通讯录：不同步（不拉取、不推送、不删除），重新启用后下次同步恢复增量同步
      if (!enabled) continue;
      try {
        final stats = await _syncCardDavBook(client, accountId, bookId, remoteBook, headers, nowMs);
        pulled += stats.pulled;
        pushed += stats.pushed;
        conflicts += stats.conflicts;
        merged += stats.merged;
        errors.addAll(stats.errors.map((e) => '${remoteBook.name}: $e'));
        await AppDatabase.instance
            .updateAddressBookFields(bookId, {'last_synced_at': nowMs});
      } catch (e) {
        errors.add('${remoteBook.name}: $e');
      }
    }
    return SyncResult(name,
        pulled: pulled,
        pushed: pushed,
        conflicts: conflicts,
        merged: merged,
        error: errors.isEmpty ? null : errors.join('；'));
  }

  /// 单个地址簿的双向同步：按远端资源 href 与本地联系人建立映射，同一联系人可同时存在于多个通讯录。
  Future<_BookStats> _syncCardDavBook(http.Client client, String accountId, String bookId,
      _RemoteAddressBook book, Map<String, String> headers, int nowMs) async {
    final stats = _BookStats();
    final uri = book.url;
    final reportBody = '<?xml version="1.0"?>'
        '<C:addressbook-query xmlns:D="DAV:" xmlns:C="$_carddavNs">'
        '<D:prop><D:getetag/><C:address-data/></D:prop>'
        '</C:addressbook-query>';
    final resp = await _request(client, 'REPORT', uri,
        headers: {...headers, 'Depth': '1', 'Content-Type': 'application/xml; charset=utf-8'},
        body: reportBody);
    if (resp.statusCode != 207 && resp.statusCode != 200) {
      throw Exception('CardDAV REPORT ${resp.statusCode}');
    }
    final doc = XmlDocument.parse(resp.body);
    final states = await AppDatabase.instance.getContactSyncStates(accountId, bookId: bookId);
    final stateMap = {for (final s in states) s['contact_uid'] as String: s};
    final stateByHref = <String, String>{
      for (final s in states)
        if (((s['remote_href'] as String?) ?? '').isNotEmpty) s['remote_href'] as String: s['contact_uid'] as String,
    };
    final remoteHrefs = <String>{};

    for (final r in _elements(doc, 'response')) {
      final hrefRaw = _elements(r, 'href').map((e) => e.innerText.trim()).firstOrNull;
      final etag = _elements(r, 'getetag').map((e) => e.innerText.trim()).firstOrNull ?? '';
      final data = _elements(r, 'address-data').map((e) => e.innerText).firstOrNull;
      if (hrefRaw == null || data == null || !data.toUpperCase().contains('BEGIN:VCARD')) continue;
      final href = uri.resolve(hrefRaw).toString();
      remoteHrefs.add(href);
      final fallbackUid = _uidFromHref(href);
      final parsedList = VCardCodec.decodeAll(data, fallbackUid: fallbackUid);
      for (final parsed in parsedList) {
        final remoteUid = parsed.uid.isEmpty ? fallbackUid : parsed.uid;
        final remote = parsed.copyWith(uid: remoteUid);

        // 1) 同一远端 href 已映射到某本地联系人（即使服务端 PUT 后保留旧 UID 也能稳定识别）
        Contact? local;
        final mappedUid = stateByHref[href];
        if (mappedUid != null) {
          local = await AppDatabase.instance.getContactByUid(mappedUid);
        }
        // 2) 按 vCard UID 匹配本地联系人
        local ??= await AppDatabase.instance.getContactByUid(remoteUid);
        // 3) 按综合特征（姓名/电话/邮箱）匹配已有联系人，实现跨通讯录去重合并
        var matchedCandidate = false;
        if (local == null) {
          local = await _findContactCandidate(remote);
          matchedCandidate = local != null;
        }

        if (local == null) {
          await AppDatabase.instance.saveContact(
            remote.copyWith(
              createdAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
              updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
            ),
            bumpVersion: false,
          );
          await AppDatabase.instance.addContactToBook(remoteUid, bookId);
          await _markContactSynced(accountId, bookId, remoteUid, etag, href, nowMs);
          stats.pulled++;
          continue;
        }

        if (matchedCandidate) {
          // 首次合并同人不同 UID：若该本地联系人尚未同步到本账户任何地址簿，采用远端 UID 统一身份；
          // 若已存在于其它地址簿，则保留本地 UID，通过 href 映射复用同一联系人。
          final priorStates = (await AppDatabase.instance.getContactSyncStates(accountId))
              .where((s) => s['contact_uid'] == local!.uid)
              .toList();
          final oldBooks = (await AppDatabase.instance.getContactBookIds(local.uid)).toSet();
          if (priorStates.isEmpty) {
            if (remote.updatedAt.isAfter(local.updatedAt)) {
              await AppDatabase.instance.deleteContact(local.uid, hard: true);
              await AppDatabase.instance.saveContact(
                remote.copyWith(
                  syncBirthday: local.syncBirthday,
                  syncEvents: local.syncEvents,
                  createdAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
                  updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
                ),
                bumpVersion: false,
              );
              await AppDatabase.instance.setContactBooks(remoteUid, {...oldBooks, bookId});
              await _markContactSynced(accountId, bookId, remoteUid, etag, href, nowMs);
              stats.merged++;
              stats.pulled++;
            } else {
              final localToPush = local.copyWith(uid: remoteUid);
              final put = await client.put(Uri.parse(href),
                  headers: {...headers, 'Content-Type': 'text/vcard; charset=utf-8'},
                  body: VCardCodec.fold(VCardCodec.encode(localToPush)));
              if (put.statusCode >= 200 && put.statusCode < 300) {
                await AppDatabase.instance.deleteContact(local.uid, hard: true);
                await AppDatabase.instance.saveContact(localToPush, bumpVersion: false);
                await AppDatabase.instance.setContactBooks(remoteUid, {...oldBooks, bookId});
                await _markContactSynced(accountId, bookId, remoteUid,
                    put.headers['etag'] ?? etag, href, local.updatedAt.millisecondsSinceEpoch);
                stats.merged++;
                stats.pushed++;
              } else {
                stats.errors.add('推送 ${local.displayName} 失败 HTTP ${put.statusCode}');
              }
            }
          } else if (remote.updatedAt.isAfter(local.updatedAt)) {
            // 跨通讯录同一人合并：以较新记录为主，同时补齐另一通讯录中才有的生日/事件/联系方式，避免信息丢失
            await AppDatabase.instance.saveContact(
              _mergeAcrossBooks(local, remote, nowMs: nowMs),
              bumpVersion: false,
            );
            await AppDatabase.instance.addContactToBook(local.uid, bookId);
            await _markContactSynced(accountId, bookId, local.uid, etag, href, nowMs);
            stats.merged++;
            stats.pulled++;
          } else {
            final put = await client.put(Uri.parse(href),
                headers: {...headers, 'Content-Type': 'text/vcard; charset=utf-8'},
                body: VCardCodec.fold(VCardCodec.encode(local)));
            if (put.statusCode >= 200 && put.statusCode < 300) {
              await AppDatabase.instance.addContactToBook(local.uid, bookId);
              await _markContactSynced(accountId, bookId, local.uid,
                  put.headers['etag'] ?? etag, href, local.updatedAt.millisecondsSinceEpoch);
              stats.merged++;
              stats.pushed++;
            } else {
              stats.errors.add('推送 ${local.displayName} 失败 HTTP ${put.statusCode}');
            }
          }
          continue;
        }

        final uid = local.uid;
        final st = stateMap[uid];
        final last = st?['last_synced_at'] as int? ?? 0;
        if (st != null) {
          // 已本地解除该通讯录归属：不要因远端仍存在而重新加回，交由推送阶段删除远端资源
          final memberBooks = await AppDatabase.instance.getContactBookIds(uid);
          if (!memberBooks.contains(bookId)) continue;
        }
        // 远端资源存在即代表该联系人归属此通讯录
        await AppDatabase.instance.addContactToBook(uid, bookId);

        // 该地址簿首次见到此联系人（例如同一联系人已存在于另一通讯录）：不视为冲突
        if (st == null) {
          if (sameContactContent(local, remote) || !remote.updatedAt.isAfter(local.updatedAt)) {
            if (sameContactContent(local, remote)) {
              await _markContactSynced(accountId, bookId, uid, etag, href, nowMs);
            } else {
              final put = await client.put(Uri.parse(href),
                  headers: {...headers, 'Content-Type': 'text/vcard; charset=utf-8'},
                  body: VCardCodec.fold(VCardCodec.encode(local)));
              if (put.statusCode >= 200 && put.statusCode < 300) {
                await _markContactSynced(accountId, bookId, uid,
                    put.headers['etag'] ?? etag, href, local.updatedAt.millisecondsSinceEpoch);
                stats.pushed++;
              } else {
                stats.errors.add('推送 ${local.displayName} 失败 HTTP ${put.statusCode}');
              }
            }
          } else {
            await AppDatabase.instance.saveContact(
              remote.copyWith(
                id: local.id,
                uid: uid,
                syncBirthday: local.syncBirthday,
                syncEvents: local.syncEvents,
                version: local.version + 1,
                createdAt: local.createdAt,
                updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
              ),
              bumpVersion: false,
            );
            await _markContactSynced(accountId, bookId, uid, etag, href, nowMs);
            stats.pulled++;
          }
          continue;
        }

        final remoteChanged = etag.isNotEmpty && etag != st['remote_etag'];
        final localChanged = local.updatedAt.millisecondsSinceEpoch > last;

        if (remoteChanged && localChanged) {
          // v0.2.0：双向对等，系统通讯录与远端同时修改 → 入队差异审阅，由用户裁决
          if (st['conflict_payload'] != etag) {
            await AppDatabase.instance.enqueueConflict(
              uid: uid,
              entity: 'contact',
              accountId: accountId,
              remoteHref: href,
              remoteEtag: etag,
              local: local.toMap(),
              remote: remote.toMap(),
            );
            await AppDatabase.instance.upsertContactSyncState({
              ...st,
              'account_id': accountId,
              'book_id': bookId,
              'contact_uid': uid,
              'remote_etag': st['remote_etag'],
              'remote_href': href,
              'last_synced_at': last,
              'conflict_payload': etag,
            });
            stats.conflicts++;
          }
        } else if (remoteChanged) {
          await AppDatabase.instance.saveContact(
            remote.copyWith(
              id: local.id,
              uid: uid,
              // 本地专属的开关不随远端覆盖
              syncBirthday: local.syncBirthday,
              syncEvents: local.syncEvents,
              version: local.version + 1,
              createdAt: local.createdAt,
              updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
            ),
            bumpVersion: false,
          );
          await _markContactSynced(accountId, bookId, uid, etag, href, nowMs);
          stats.pulled++;
        } else if (!localChanged && !sameContactContent(local, remote)) {
          // 远端 ETag 与本地更新时间均未变化，但内容指纹不一致：典型为旧版升级到
          // v0.1.2 动态字段编解码器后存量 vCard 尚未重新解析入库。用远端完整字段
          // 补齐本地（保留本地专属开关），避免存量联系人动态字段长期缺失。
          await AppDatabase.instance.saveContact(
            remote.copyWith(
              id: local.id,
              uid: uid,
              syncBirthday: local.syncBirthday,
              syncEvents: local.syncEvents,
              version: local.version + 1,
              createdAt: local.createdAt,
              updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
            ),
            bumpVersion: false,
          );
          await _markContactSynced(accountId, bookId, uid, etag, href, nowMs);
          stats.pulled++;
        }
        // 仅本地修改：交由下方推送阶段写回同一 href
      }
    }

    // 2) 远端删除同步：该地址簿已不存在的资源，本地未修改时解除该通讯录归属
    for (final st in states) {
      final href = st['remote_href'] as String? ?? '';
      if (href.isEmpty || remoteHrefs.contains(href)) continue;
      final uid = st['contact_uid'] as String;
      final local = await AppDatabase.instance.getContactByUid(uid);
      final last = st['last_synced_at'] as int? ?? 0;
      if (local == null || local.deleted) {
        await AppDatabase.instance.deleteContactSyncState(accountId, uid, bookId: bookId);
        continue;
      }
      if (local.updatedAt.millisecondsSinceEpoch <= last) {
        await AppDatabase.instance.removeContactFromBook(uid, bookId);
        await AppDatabase.instance.deleteContactSyncState(accountId, uid, bookId: bookId);
        final remaining = await AppDatabase.instance.getContactBookIds(uid);
        // v0.3.6：远端删除后若已无任何通讯录归属，无论是否镜像到系统账号都软删除本地，
        // 由随后的系统账号同步把「神奇通讯录」中的对应联系人一并移除。
        if (remaining.isEmpty) {
          await AppDatabase.instance.deleteContact(uid);
        }
        stats.pulled++;
      }
    }

    // 3) 推送本地新增 / 修改 / 删除（仅当前地址簿成员）
    final allContacts = await AppDatabase.instance.getContacts(includeDeleted: true);
    final contactByUid = {for (final c in allContacts) c.uid: c};
    final memberUids = (await AppDatabase.instance.getContactUidsByBook(bookId, includeDeleted: true)).toSet();
    final freshStates = await AppDatabase.instance.getContactSyncStates(accountId, bookId: bookId);
    final freshMap = {for (final s in freshStates) s['contact_uid'] as String: s};

    // 3a) 已从通讯录移除或被删除的联系人：清理远端资源
    for (final st in freshStates) {
      final uid = st['contact_uid'] as String;
      final contact = contactByUid[uid];
      final stillMember = memberUids.contains(uid);
      final deleted = contact == null || contact.deleted || !stillMember;
      if (!deleted) continue;
      final href = st['remote_href'] as String? ?? '';
      if (href.isNotEmpty && !book.readOnly) {
        final del = await client.delete(Uri.parse(href),
            headers: {'Authorization': headers['Authorization']!});
        if (del.statusCode == 200 || del.statusCode == 204 || del.statusCode == 404) {
          stats.pushed++;
        } else {
          stats.errors.add('删除 ${contact?.displayName ?? uid} 失败 HTTP ${del.statusCode}');
          continue;
        }
      }
      await AppDatabase.instance.deleteContactSyncState(accountId, uid, bookId: bookId);
      await AppDatabase.instance.removeContactFromBook(uid, bookId);
      if (contact != null && contact.deleted) {
        final remainingStates =
            await AppDatabase.instance.getContactSyncStates(accountId);
        if (!remainingStates.any((s) => s['contact_uid'] == uid)) {
          await AppDatabase.instance.deleteContact(uid, hard: true);
        }
      }
    }

    // 3b) 成员新增或本地更新：推送到当前地址簿
    if (!book.readOnly) {
      for (final uid in memberUids) {
        final contact = contactByUid[uid];
        if (contact == null || contact.deleted || contact.uid.contains('-conflict-')) continue;
        final st = freshMap[uid];
        final last = st?['last_synced_at'] as int? ?? 0;
        if (st != null && contact.updatedAt.millisecondsSinceEpoch <= last) continue;
        final href = (st?['remote_href'] as String?) ??
            uri.resolve('${_safeUid(contact.uid)}.vcf').toString();
        final target = Uri.parse(href);
        final body = VCardCodec.fold(VCardCodec.encode(contact));
        final put = await client.put(target,
            headers: {...headers, 'Content-Type': 'text/vcard; charset=utf-8'},
            body: body);
        if (put.statusCode >= 200 && put.statusCode < 300) {
          stats.pushed++;
          await _markContactSynced(accountId, bookId, contact.uid,
              put.headers['etag'] ?? (st?['remote_etag'] as String? ?? ''), href,
              contact.updatedAt.millisecondsSinceEpoch);
        } else {
          stats.errors.add('推送 ${contact.displayName} 失败 HTTP ${put.statusCode}');
        }
      }
    }
    return stats;
  }

  /// 从指定远程通讯录删除联系人（解除归属时调用）：删除远端 vCard 并清理该地址簿同步状态。
  Future<bool> removeContactFromRemoteBook(
      Map<String, Object?> account, String bookId, String contactUid) async {
    final accountId = account['id'] as String;
    final state = await AppDatabase.instance.getContactSyncState(accountId, bookId, contactUid);
    if (state == null) {
      await AppDatabase.instance.deleteContactSyncState(accountId, contactUid, bookId: bookId);
      return true;
    }
    final href = state['remote_href'] as String? ?? '';
    if (href.isEmpty) {
      await AppDatabase.instance.deleteContactSyncState(accountId, contactUid, bookId: bookId);
      return true;
    }
    final secret = await readSecret(accountId) ?? '';
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final client = _createClient(allowSelfSigned: allowSelfSigned);
    try {
      final resp = await client.delete(Uri.parse(href), headers: headers);
      if (resp.statusCode == 200 || resp.statusCode == 204 || resp.statusCode == 404) {
        await AppDatabase.instance.deleteContactSyncState(accountId, contactUid, bookId: bookId);
        return true;
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      if (_client == null) client.close();
    }
  }

  /// 发现账户下全部 CardDAV 地址簿：优先 base 本身 + addressbook-home-set / principal，
  /// 其次列父级集合（群晖 CardDAV 的地址簿位于 `/carddav/<user>/` 下），并解析只读权限。
  Future<List<_RemoteAddressBook>> _discoverAddressBooks(
      http.Client client, Uri base, Map<String, String> headers) async {
    final found = <_RemoteAddressBook>[];
    final seen = <String>{};
    void addBook(Uri url, String? name, bool readOnly) {
      var normalized = url;
      if (!normalized.path.endsWith('/')) {
        normalized = normalized.replace(path: '${normalized.path}/');
      }
      final key = normalized.toString();
      if (!seen.add(key)) return;
      found.add(_RemoteAddressBook(
          normalized, (name ?? '').trim().isEmpty ? '通讯录' : name!.trim(), readOnly));
    }

    final propBody = '<?xml version="1.0"?>'
        '<D:propfind xmlns:D="DAV:" xmlns:C="$_carddavNs"><D:prop>'
        '<D:resourcetype/><D:displayname/><D:current-user-privilege-set/>'
        '<C:addressbook-home-set/><C:current-user-principal/>'
        '</D:prop></D:propfind>';
    Uri? parentOf(Uri u) {
      final segs = u.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segs.length < 2) return null;
      return u.replace(path: '/${segs.sublist(0, segs.length - 1).join('/')}/', query: null, fragment: null);
    }

    final expandRoots = <Uri>{};
    final baseResp = await _request(client, 'PROPFIND', base,
        headers: {...headers, 'Depth': '0', 'Content-Type': 'application/xml; charset=utf-8'},
        body: propBody);
    bool baseIsBook = false;
    if (baseResp.statusCode == 207 || baseResp.statusCode == 200) {
      try {
        final doc = XmlDocument.parse(baseResp.body);
        final first = _elements(doc, 'response').firstOrNull;
        if (first != null) {
          final rt = _elements(first, 'resourcetype').firstOrNull;
          baseIsBook = rt != null && _children(rt, 'addressbook').isNotEmpty;
          if (baseIsBook) {
            final dn = _elements(first, 'displayname').map((e) => e.innerText.trim()).firstOrNull;
            addBook(base, dn, !_isWritablePrivilege(first));
          } else if (rt != null && _children(rt, 'collection').isNotEmpty) {
            expandRoots.add(base);
          }
        }
        final homes = _extractHrefs(baseResp.body, 'addressbook-home-set', base);
        expandRoots.addAll(homes);
        for (final p in _extractHrefs(baseResp.body, 'current-user-principal', base)) {
          final pr = await _request(client, 'PROPFIND', p,
              headers: {...headers, 'Depth': '0', 'Content-Type': 'application/xml; charset=utf-8'},
              body: propBody);
          if (pr.statusCode == 207 || pr.statusCode == 200) {
            expandRoots.addAll(_extractHrefs(pr.body, 'addressbook-home-set', p));
          }
        }
      } catch (_) {}
    }
    // 群晖等实现不在 base 暴露 home-set 时，尝试列父级集合发现同一账户下全部通讯录
    final parent = parentOf(base);
    if (parent != null) expandRoots.add(parent);

    final listBody = '<?xml version="1.0"?>'
        '<D:propfind xmlns:D="DAV:" xmlns:C="$_carddavNs"><D:prop>'
        '<D:resourcetype/><D:displayname/><D:current-user-privilege-set/>'
        '</D:prop></D:propfind>';
    for (final root in expandRoots) {
      final r = await _request(client, 'PROPFIND', root,
          headers: {...headers, 'Depth': '1', 'Content-Type': 'application/xml; charset=utf-8'},
          body: listBody);
      if (r.statusCode != 207 && r.statusCode != 200) continue;
      try {
        final doc = XmlDocument.parse(r.body);
        for (final resp in _elements(doc, 'response')) {
          final rt = _elements(resp, 'resourcetype').firstOrNull;
          if (rt == null || _children(rt, 'addressbook').isEmpty) continue;
          final href = _elements(resp, 'href').map((e) => e.innerText.trim()).firstOrNull;
          if (href == null) continue;
          final dn = _elements(resp, 'displayname').map((e) => e.innerText.trim()).firstOrNull;
          addBook(root.resolve(href), dn, !_isWritablePrivilege(resp));
        }
      } catch (_) {}
    }
    if (found.isEmpty) addBook(base, null, false);
    return found;
  }

  bool _isWritablePrivilege(XmlElement response) {
    final priv = _elements(response, 'current-user-privilege-set').firstOrNull;
    if (priv == null) return true;
    final names = _elements(priv, 'privilege')
        .expand((p) => p.childElements)
        .map((e) => e.name.local)
        .toSet();
    if (names.isEmpty) return true;
    return names.contains('write') || names.contains('write-content') || names.contains('all');
  }

  /// 跨通讯录合并同一联系人：保留本地身份与开关，远端较新时以远端为主动补齐本地字段。
  Contact _mergeAcrossBooks(Contact local, Contact remote, {required int nowMs}) {
    List<ContactValue> mergeValues(List<ContactValue> primary, List<ContactValue> secondary) {
      final seen = <String>{};
      final out = <ContactValue>[];
      for (final v in [...primary, ...secondary]) {
        if (v.value.trim().isEmpty) continue;
        final key = '${v.type}|${v.value.trim().toLowerCase()}';
        if (seen.add(key)) out.add(v);
      }
      return out;
    }

    String pick(String primary, String secondary) => primary.trim().isNotEmpty ? primary : secondary;
    List<ContactField> mergeFields(List<ContactField> primary, List<ContactField> secondary) {
      final seen = <String>{};
      final out = <ContactField>[];
      for (final f in [...primary, ...secondary]) {
        if (f.rawValue.trim().isEmpty && f.components == null) continue;
        if (seen.add(f.fingerprint)) out.add(f);
      }
      return out;
    }

    return local.copyWith(
      displayName: pick(remote.displayName, local.displayName),
      givenName: pick(remote.givenName, local.givenName),
      middleName: pick(remote.middleName, local.middleName),
      familyName: pick(remote.familyName, local.familyName),
      nickname: pick(remote.nickname, local.nickname),
      phones: mergeValues(remote.phones, local.phones),
      emails: mergeValues(remote.emails, local.emails),
      company: pick(remote.company, local.company),
      department: pick(remote.department, local.department),
      title: pick(remote.title, local.title),
      avatar: pick(remote.avatar, local.avatar),
      note: pick(remote.note, local.note),
      birthday: remote.birthday ?? local.birthday,
      events: remote.events.isNotEmpty ? remote.events : local.events,
      extraFields: mergeFields(remote.extraFields, local.extraFields),
      syncBirthday: local.syncBirthday,
      syncEvents: local.syncEvents,
      version: local.version + 1,
      createdAt: local.createdAt,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
    );
  }

  Future<Contact?> _findContactCandidate(Contact remote) async {
    final all = await AppDatabase.instance.getContacts();
    final matches = all
        .where((c) =>
            c.uid != remote.uid &&
            !c.uid.contains('-conflict-') &&
            // v0.3.3：系统账号缓存联系人不得与远端 vCard 合并，避免两个方向互相污染
            !c.isSystemCached &&
            contactMatches(c, remote))
        .toList();
    if (matches.isEmpty) return null;
    matches.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return matches.first;
  }

  Future<void> _markContactSynced(
      String accountId, String bookId, String uid, String etag, String href, int at) async {
    await AppDatabase.instance.upsertContactSyncState({
      'account_id': accountId,
      'book_id': bookId,
      'contact_uid': uid,
      'remote_etag': etag,
      'remote_href': href,
      'last_synced_at': at,
    });
  }

  String _uidFromHref(String href) {
    final seg = Uri.parse(href).pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
    return seg.replaceAll(RegExp(r'\.vcf$', caseSensitive: false), '');
  }

  Future<http.Response> _request(http.Client client, String method, Uri uri,
      {required Map<String, String> headers, String? body}) async {
    final req = http.Request(method, uri)..headers.addAll(headers);
    if (body != null) req.body = body;
    final streamed = await client.send(req);
    return http.Response.fromStream(streamed);
  }

  List<XmlElement> _elements(XmlNode node, String localName) =>
      node.descendants.whereType<XmlElement>().where((e) => e.name.local == localName).toList();

  List<XmlElement> _children(XmlElement node, String localName) =>
      node.children.whereType<XmlElement>().where((e) => e.name.local == localName).toList();

  List<Uri> _extractHrefs(String xmlBody, String localName, Uri base) {
    try {
      final doc = XmlDocument.parse(xmlBody);
      return _elements(doc, localName)
          .map((e) => _elements(e, 'href').map((h) => h.innerText.trim()).firstOrNull)
          .whereType<String>()
          .map((h) => base.resolve(h))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _markSynced(String accountId, String uid, String? etag,
      {String? href, int? lastSyncedAt, String? localHash}) async {
    await AppDatabase.instance.upsertSyncState({
      'account_id': accountId,
      'item_uid': uid,
      'remote_etag': etag,
      'remote_href': href,
      if (localHash != null) 'local_hash': localHash,
      'last_synced_at': lastSyncedAt ?? DateTime.now().millisecondsSinceEpoch,
    });
  }

  String _basicAuth(String user, String pass) => 'Basic ${base64Encode(utf8.encode('$user:$pass'))}';

  String _safeName(String s) => s.replaceAll(RegExp(r'[^a-zA-Z0-9\u4e00-\u9fff_-]'), '_');

  String _safeUid(String uid) => uid.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

  String? _propfindETag(String xmlBody) {
    try {
      final doc = XmlDocument.parse(xmlBody);
      final els = _elements(doc, 'getetag');
      if (els.isEmpty) return null;
      return els.first.innerText.trim();
    } catch (_) {
      return null;
    }
  }

  /// 冲突裁决「保留系统」：把缓存中（已由系统账号对账）的条目写回远端同一 href。
  Future<String?> pushItemToHref(
      Map<String, Object?> account, ScheduleItem item, String href) async {
    final secret = await readSecret(account['id'] as String) ?? '';
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final client = _createClient(allowSelfSigned: allowSelfSigned);
    try {
      final uri = Uri.parse(href);
      final resp = await client.put(uri,
          headers: {...headers, 'Content-Type': 'text/calendar; charset=utf-8'},
          body: ICalCodec.encodeCalendar([item]));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception('PUT ${resp.statusCode}: ${resp.body.trim()}');
      }
      final etag = resp.headers['etag'];
      await _markSynced(account['id'] as String, item.uid, etag,
          href: href, lastSyncedAt: DateTime.now().millisecondsSinceEpoch);
      return etag;
    } finally {
      if (_client == null) client.close();
    }
  }

  /// 冲突裁决「保留系统」：把缓存中（已由系统账号对账）的联系人写回远端同一 href。
  Future<String?> pushContactToHref(
      Map<String, Object?> account, Contact contact, String href, String bookId) async {
    final secret = await readSecret(account['id'] as String) ?? '';
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final client = _createClient(allowSelfSigned: allowSelfSigned);
    try {
      final uri = Uri.parse(href);
      final resp = await client.put(uri,
          headers: {...headers, 'Content-Type': 'text/vcard; charset=utf-8'},
          body: VCardCodec.encode(contact));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception('PUT ${resp.statusCode}: ${resp.body.trim()}');
      }
      final etag = resp.headers['etag'];
      await _markContactSynced(account['id'] as String, bookId, contact.uid, etag ?? '', href,
          DateTime.now().millisecondsSinceEpoch);
      return etag;
    } finally {
      if (_client == null) client.close();
    }
  }

  // ---------- v0.3.0：远端 CalDAV 集合（日历分类）CRUD ----------

  /// 在 CalDAV 账户下新建日历集合并写入颜色，返回集合 URL；失败抛出异常由调用方回滚。
  Future<String?> createRemoteCalendar(Map<String, Object?> account, String calendarId,
      String name, String colorHex, {String? kind}) async {
    final base = (account['base_url'] as String? ?? '').trim();
    if (base.isEmpty) return null;
    final secret = await readSecret(account['id'] as String) ?? '';
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final client = _createClient(allowSelfSigned: allowSelfSigned);
    try {
      final baseUri = Uri.parse(base.endsWith('/') ? base : '$base/');
      final home = await _resolveHome(client, baseUri, headers) ?? baseUri;
      final slug = 'sqtaks-${_safeUid(calendarId).toLowerCase()}-${DateTime.now().millisecondsSinceEpoch % 100000}';
      final target = home.resolve('$slug/');
      final body = '<?xml version="1.0"?>'
          '<C:mkcalendar xmlns:D="DAV:" xmlns:C="$_caldavNs">'
          '<D:set><D:prop><D:displayname>${_xmlEscape(name)}</D:displayname>'
          '<C:supported-calendar-component-set><C:comp name="${kind == 'task' ? 'VTODO' : 'VEVENT'}"/>'
          '</C:supported-calendar-component-set></D:prop></D:set></C:mkcalendar>';
      final resp = await _request(client, 'MKCALENDAR', target,
          headers: {...headers, 'Content-Type': 'application/xml; charset=utf-8'}, body: body);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception('MKCALENDAR ${resp.statusCode}: ${resp.body.trim()}');
      }
      await _proppatchColor(client, target, headers, colorHex);
      await unignoreRemoteCalendar(target.toString());
      return target.toString();
    } finally {
      if (_client == null) client.close();
    }
  }

  /// 重命名 / 改色同步至 CalDAV（PROPPATCH displayname + calendar-color）。
  Future<void> updateRemoteCalendar(
      Map<String, Object?> account, String calendarUrl, {String? name, String? colorHex}) async {
    final secret = await readSecret(account['id'] as String) ?? '';
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final client = _createClient(allowSelfSigned: allowSelfSigned);
    try {
      final target = Uri.parse(calendarUrl);
      final props = StringBuffer();
      if (name != null) props.write('<D:displayname>${_xmlEscape(name)}</D:displayname>');
      if (colorHex != null) {
        props.write('<I:calendar-color xmlns:I="$_appleIcalNs">$colorHex</I:calendar-color>');
      }
      if (props.isEmpty) return;
      final body = '<?xml version="1.0"?>'
          '<D:propertyupdate xmlns:D="DAV:" xmlns:C="$_caldavNs">'
          '<D:set><D:prop>$props</D:prop></D:set></D:propertyupdate>';
      final resp = await _request(client, 'PROPPATCH', target,
          headers: {...headers, 'Content-Type': 'application/xml; charset=utf-8'}, body: body);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception('PROPPATCH ${resp.statusCode}');
      }
    } finally {
      if (_client == null) client.close();
    }
  }

  Future<void> _proppatchColor(http.Client client, Uri target, Map<String, String> headers,
      String? colorHex) async {
    if (colorHex == null || colorHex.isEmpty) return;
    final body = '<?xml version="1.0"?>'
        '<D:propertyupdate xmlns:D="DAV:" xmlns:I="$_appleIcalNs">'
        '<D:set><D:prop><I:calendar-color>$colorHex</I:calendar-color></D:prop></D:set>'
        '</D:propertyupdate>';
    await _request(client, 'PROPPATCH', target,
        headers: {...headers, 'Content-Type': 'application/xml; charset=utf-8'}, body: body);
  }

  /// 删除远程日历集合；服务器不支持集合删除时返回 false（本地忽略该集合 URL，避免再次同步）。
  Future<bool> deleteRemoteCalendar(Map<String, Object?> account, String calendarUrl) async {
    final secret = await readSecret(account['id'] as String) ?? '';
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final client = _createClient(allowSelfSigned: allowSelfSigned);
    try {
      final resp = await client.delete(Uri.parse(calendarUrl), headers: headers);
      await _ignoreRemoteCalendar(calendarUrl);
      return resp.statusCode >= 200 && resp.statusCode < 300 || resp.statusCode == 404;
    } catch (_) {
      await _ignoreRemoteCalendar(calendarUrl);
      return false;
    } finally {
      if (_client == null) client.close();
    }
  }

  Future<Uri?> _resolveHome(http.Client client, Uri base, Map<String, String> headers) async {
    final propBody = '<?xml version="1.0"?><D:propfind xmlns:D="DAV:" xmlns:C="$_caldavNs">'
        '<D:prop><C:calendar-home-set/><C:current-user-principal/></D:prop></D:propfind>';
    final root = await _request(client, 'PROPFIND', base,
        headers: {...headers, 'Depth': '0', 'Content-Type': 'application/xml; charset=utf-8'},
        body: propBody);
    if (root.statusCode == 207 || root.statusCode == 200) {
      final sets = _extractHrefs(root.body, 'calendar-home-set', base);
      if (sets.isNotEmpty) return sets.first;
      for (final p in _extractHrefs(root.body, 'current-user-principal', base)) {
        final pr = await _request(client, 'PROPFIND', p,
            headers: {...headers, 'Depth': '0', 'Content-Type': 'application/xml; charset=utf-8'},
            body: propBody);
        final s = _extractHrefs(pr.body, 'calendar-home-set', p);
        if (s.isNotEmpty) return s.first;
      }
    }
    return null;
  }

  Future<Set<String>> _ignoredRemoteCalendars() async {
    final raw = await AppDatabase.instance.getSetting('ignored_remote_calendars', '[]');
    try {
      return (jsonDecode(raw) as List).whereType<String>().toSet();
    } catch (_) {
      return {};
    }
  }

  Future<void> _ignoreRemoteCalendar(String url) async {
    final set = await _ignoredRemoteCalendars();
    set.add(url);
    await AppDatabase.instance.setSetting('ignored_remote_calendars', jsonEncode(set.toList()));
  }

  Future<void> unignoreRemoteCalendar(String url) async {
    final set = await _ignoredRemoteCalendars();
    if (set.remove(url)) {
      await AppDatabase.instance.setSetting('ignored_remote_calendars', jsonEncode(set.toList()));
    }
  }

  String _xmlEscape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}
