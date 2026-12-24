import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:xml/xml.dart';

import '../database/app_database.dart';
import '../models/contact.dart';
import '../models/schedule_item.dart';
import '../platform/native_calendar.dart';
import '../utils/ical_codec.dart';
import '../utils/vcard_codec.dart';
import 'contact_schedule_sync.dart';
import 'dedupe.dart';

enum SyncProtocol { webdav, caldav, carddav, native }
enum SyncDirection { twoWay, pullOnly, pushOnly }

const String _caldavNs = 'urn:ietf:params:xml:ns:caldav';
const String _carddavNs = 'urn:ietf:params:xml:ns:carddav';
const String _appleIcalNs = 'http://apple.com/ns/ical/';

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

class _RemoteResource {
  final String href;
  final String etag;
  final String ics;
  const _RemoteResource(this.href, this.etag, this.ics);
}

/// 同步总线：SQLite 为唯一事实源，按账户串行执行增量拉取/推送与冲突保护。
/// - CalDAV（Synology Calendar / DAViCal）：calendar-home-set 发现 →
///   PROPFIND 日历集合 → REPORT calendar-query → PUT/DELETE + ETag；
///   支持 MKCALENDAR / PROPPATCH / DELETE 传播日历清单变更。
/// - CardDAV（Synology Contacts）：REPORT addressbook-query → vCard 3.0 双向推送；
///   联系人同步后触发「生日/事件 → 日程」对账。
/// - WebDAV：读写共享目录下的 calendar.ics / tasks.ics，基于 ETag 增量合并。
/// - Native：平台原生日历 MethodChannel 双向同步。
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
    var pulled = 0, pushed = 0, conflicts = 0;
    final errors = <String>[];
    for (final acc in accounts) {
      final r = await syncAccount(acc);
      pulled += r.pulled;
      pushed += r.pushed;
      conflicts += r.conflicts;
      if (r.error != null) errors.add('${r.accountName}: ${r.error}');
    }
    return SyncResult('全部同步',
        pulled: pulled,
        pushed: pushed,
        conflicts: conflicts,
        error: errors.isEmpty ? null : errors.join('；'));
  }

  // ---------- 原生日历 ----------
  Future<SyncResult> _syncNative(Map<String, Object?> account, String name) async {
    final bridge = NativeCalendarBridge.instance;
    final granted = await bridge.requestPermission();
    if (!granted) return SyncResult(name, error: '未获得系统日历权限');
    final now = DateTime.now();
    final remote = await bridge.fetchEvents(now.subtract(const Duration(days: 30)),
        now.add(const Duration(days: 365)));
    var pulled = 0;
    for (final item in remote) {
      final existing = await AppDatabase.instance.getItemByUid(item.uid);
      if (existing == null) {
        await AppDatabase.instance.saveItem(item, bumpVersion: false);
        pulled++;
      }
    }
    final locals = await AppDatabase.instance.getItems(
        from: now.subtract(const Duration(days: 30)), to: now.add(const Duration(days: 365)));
    var pushed = 0;
    for (final item in locals) {
      if (item.calendarId.startsWith('native_')) continue;
      if (item.kind != ItemKind.event) continue;
      if (ContactScheduleSync.isGeneratedUid(item.uid)) continue;
      final newId = await bridge.upsertEvent(item);
      if (newId != null) pushed++;
    }
    return SyncResult(name, pulled: pulled, pushed: pushed);
  }

  // ---------- WebDAV ----------
  Future<SyncResult> _syncWebDav(http.Client client, Map<String, Object?> account,
      String name, String secret) async {
    final base = (account['base_url'] as String? ?? '').trim();
    if (base.isEmpty) return SyncResult(name, error: '未填写 WebDAV 地址');
    final uri = Uri.parse(base.endsWith('/') ? base : '$base/');
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};

    final prop = await _request(client, 'PROPFIND', uri,
        headers: {...headers, 'Depth': '0', 'Content-Type': 'application/xml'},
        body: '<?xml version="1.0"?><D:propfind xmlns:D="DAV:"><D:prop><D:getetag/></D:prop></D:propfind>');
    final remoteETag = _propfindETag(prop.body);

    final states = await AppDatabase.instance.getSyncStates(account['id'] as String);
    String? localETag;
    for (final s in states) {
      if (s['remote_etag'] != null && (s['remote_etag'] as String).isNotEmpty) {
        localETag = s['remote_etag'] as String;
        break;
      }
    }
    var pulled = 0;
    if (remoteETag != null && remoteETag != localETag) {
      final res = await client.get(uri, headers: headers);
      if (res.statusCode == 200) {
        final remoteItems = ICalCodec.decodeCalendar(res.body);
        for (final item in remoteItems) {
          final local = await AppDatabase.instance.getItemByUid(item.uid);
          if (local == null) {
            await AppDatabase.instance.saveItem(item, bumpVersion: false);
            await _markSynced(account['id'] as String, item.uid, remoteETag, href: uri.toString());
            pulled++;
          }
        }
      } else if (res.statusCode != 404) {
        return SyncResult(name, error: 'WebDAV GET ${res.statusCode}');
      }
    }

    final all = await AppDatabase.instance.getItems(includeDeleted: true);
    final stateMap = {for (final s in states) s['item_uid'] as String: s};
    final changed = all.where((i) {
      if (ContactScheduleSync.isGeneratedUid(i.uid)) return false;
      final s = stateMap[i.uid];
      return s == null || i.updatedAt.millisecondsSinceEpoch > (s['last_synced_at'] as int? ?? 0);
    }).toList();
    var pushed = 0;
    if (changed.isNotEmpty) {
      final payload = ICalCodec.encodeCalendar(changed.where((i) => !i.deleted).toList());
      final put = await client.put(uri,
          headers: {...headers, 'Content-Type': 'text/calendar; charset=utf-8'}, body: payload);
      if (put.statusCode >= 200 && put.statusCode < 300) {
        final newETag = put.headers['etag'] ?? remoteETag;
        for (final i in changed) {
          await _markSynced(account['id'] as String, i.uid, newETag, href: uri.toString());
        }
        pushed = changed.length;
      } else {
        return SyncResult(name, pulled: pulled, pushed: pushed, error: 'WebDAV PUT ${put.statusCode}');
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
          'color_hex': existingCal?['color_hex'] ??
              (kind == ItemKind.event ? '#2563EB' : '#16806A'),
          'kind': kind.value,
          'source_type': 'caldav',
          'source_account': accountId,
          'external_url': externalUrl,
          'visible': existingCal?['visible'] ?? 1,
          'sync_enabled': existingCal?['sync_enabled'] ?? 1,
        });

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
            final last = state?['last_synced_at'] as int? ?? 0;
            final remoteEtag = res.etag;
            final remoteChanged =
                state == null || (remoteEtag.isNotEmpty && remoteEtag != state['remote_etag']);
            final localChanged = existing != null && existing.updatedAt.millisecondsSinceEpoch > last;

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
              await _markSynced(accountId, item.uid, remoteEtag, href: href, lastSyncedAt: nowMs);
              pulled++;
            } else if (remoteChanged && localChanged) {
              // 双向同时修改：保留本地并生成远端内容的冲突副本，绝不静默覆盖
              if (state?['conflict_payload'] != remoteEtag) {
                await AppDatabase.instance.saveItem(item.copyWith(
                  uid: '${item.uid}-conflict-$nowMs',
                  title: '[冲突副本] ${item.title}',
                  version: 1,
                  createdAt: DateTime.now().toUtc(),
                  updatedAt: DateTime.now().toUtc(),
                ), bumpVersion: false);
                await AppDatabase.instance.upsertSyncState({
                  if (state != null) ...state,
                  'account_id': accountId,
                  'item_uid': item.uid,
                  'remote_etag': state?['remote_etag'],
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
              await _markSynced(accountId, item.uid, remoteEtag, href: href, lastSyncedAt: nowMs);
              pulled++;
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
          if (ContactScheduleSync.isGeneratedUid(item.uid)) continue;
          if (item.uid.contains('-conflict-')) continue;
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
              await _markSynced(accountId, item.uid, '',
                  href: href, lastSyncedAt: item.updatedAt.millisecondsSinceEpoch);
            }
          } else {
            final resp = await client.put(target,
                headers: {...headers, 'Content-Type': 'text/calendar; charset=utf-8'},
                body: ICalCodec.encodeCalendar([item]));
            if (resp.statusCode >= 200 && resp.statusCode < 300) {
              pushed++;
              await _markSynced(accountId, item.uid, resp.headers['etag'],
                  href: href, lastSyncedAt: item.updatedAt.millisecondsSinceEpoch);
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
            !ContactScheduleSync.isGeneratedUid(c.uid) &&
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

    final ignored = await _ignoredRemoteCalendars();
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

  // ---------- CardDAV（Synology Contacts / 通用 CardDAV） ----------
  Future<SyncResult> _syncCardDav(http.Client client, Map<String, Object?> account,
      String name, String secret) async {
    final base = (account['base_url'] as String? ?? '').trim();
    if (base.isEmpty) return SyncResult(name, error: '未填写 CardDAV 地址簿 URL');
    final uri = Uri.parse(base.endsWith('/') ? base : '$base/');
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final accountId = account['id'] as String;

    // 1) REPORT addressbook-query 拉取全部 vCard 与 ETag
    final reportBody = '<?xml version="1.0"?>'
        '<C:addressbook-query xmlns:D="DAV:" xmlns:C="$_carddavNs">'
        '<D:prop><D:getetag/><C:address-data/></D:prop>'
        '</C:addressbook-query>';
    final resp = await _request(client, 'REPORT', uri,
        headers: {...headers, 'Depth': '1', 'Content-Type': 'application/xml; charset=utf-8'},
        body: reportBody);
    if (resp.statusCode != 207 && resp.statusCode != 200) {
      return SyncResult(name, error: 'CardDAV REPORT ${resp.statusCode}');
    }
    final doc = XmlDocument.parse(resp.body);
    final states = await AppDatabase.instance.getContactSyncStates(accountId);
    final stateMap = {for (final s in states) s['contact_uid'] as String: s};
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final remoteHrefs = <String>{};
    var pulled = 0, pushed = 0, conflicts = 0, merged = 0;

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
        final uid = parsed.uid.isEmpty ? fallbackUid : parsed.uid;
        final remote = parsed.copyWith(uid: uid);
        final local = await AppDatabase.instance.getContactByUid(uid);
        final st = stateMap[uid];
        final last = st?['last_synced_at'] as int? ?? 0;
        final remoteChanged = st == null || (etag.isNotEmpty && etag != st['remote_etag']);
        final localChanged = local != null && local.updatedAt.millisecondsSinceEpoch > last;

        if (local == null) {
          final candidate = await _findContactCandidate(remote);
          if (candidate != null) {
            final remoteNewer = remote.updatedAt.isAfter(candidate.updatedAt);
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
              await AppDatabase.instance.deleteContact(candidate.uid, hard: true);
              if (stateMap.containsKey(candidate.uid)) {
                await AppDatabase.instance.deleteContactSyncState(accountId, candidate.uid);
              }
              await AppDatabase.instance.saveContact(
                remote.copyWith(
                  syncBirthday: candidate.syncBirthday,
                  syncEvents: candidate.syncEvents,
                  createdAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
                  updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
                ),
                bumpVersion: false,
              );
              await _markContactSynced(accountId, uid, etag, href, nowMs);
              merged++;
              pulled++;
            } else if (hasOtherHref) {
              try {
                await client.delete(Uri.parse(href),
                    headers: {'Authorization': headers['Authorization']!});
              } catch (_) {}
              merged++;
            } else {
              // 采用远端 UID 作为统一身份（服务器 PUT 可能保留原 UID），内容以较新的本地为准
              final localToPush = candidate.copyWith(uid: uid);
              final put = await client.put(Uri.parse(href),
                  headers: {...headers, 'Content-Type': 'text/vcard; charset=utf-8'},
                  body: VCardCodec.fold(VCardCodec.encode(localToPush)));
              if (put.statusCode >= 200 && put.statusCode < 300) {
                if (candidate.uid != uid) {
                  await AppDatabase.instance.deleteContact(candidate.uid, hard: true);
                  if (stateMap.containsKey(candidate.uid)) {
                    await AppDatabase.instance.deleteContactSyncState(accountId, candidate.uid);
                  }
                }
                await AppDatabase.instance.saveContact(localToPush, bumpVersion: false);
                await _markContactSynced(accountId, uid,
                    put.headers['etag'] ?? etag, href,
                    candidate.updatedAt.millisecondsSinceEpoch);
                merged++;
                pushed++;
              }
            }
            continue;
          }
          await AppDatabase.instance.saveContact(
            remote.copyWith(
              createdAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
              updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
            ),
            bumpVersion: false,
          );
          await _markContactSynced(accountId, uid, etag, href, nowMs);
          pulled++;
        } else if (remoteChanged && localChanged) {
          if (st?['conflict_payload'] != etag) {
            await AppDatabase.instance.saveContact(
              remote.copyWith(
                uid: '$uid-conflict-$nowMs',
                displayName: '[冲突副本] ${remote.displayName}',
                syncBirthday: local.syncBirthday,
                syncEvents: local.syncEvents,
                version: 1,
                createdAt: DateTime.now().toUtc(),
                updatedAt: DateTime.now().toUtc(),
              ),
              bumpVersion: false,
            );
            await AppDatabase.instance.upsertContactSyncState({
              if (st != null) ...st,
              'account_id': accountId,
              'contact_uid': uid,
              'remote_etag': st?['remote_etag'],
              'remote_href': href,
              'last_synced_at': last,
              'conflict_payload': etag,
            });
            conflicts++;
          }
        } else if (remoteChanged) {
          await AppDatabase.instance.saveContact(
            remote.copyWith(
              id: local.id,
              uid: local.uid,
              // 本地专属的开关不随远端覆盖
              syncBirthday: local.syncBirthday,
              syncEvents: local.syncEvents,
              version: local.version + 1,
              createdAt: local.createdAt,
              updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
            ),
            bumpVersion: false,
          );
          await _markContactSynced(accountId, uid, etag, href, nowMs);
          pulled++;
        }
      }
    }

    // 2) 远端删除同步
    for (final st in states) {
      final href = st['remote_href'] as String? ?? '';
      if (href.isEmpty || remoteHrefs.contains(href)) continue;
      final uid = st['contact_uid'] as String;
      final local = await AppDatabase.instance.getContactByUid(uid);
      final last = st['last_synced_at'] as int? ?? 0;
      if (local == null || local.deleted) {
        await AppDatabase.instance.deleteContactSyncState(accountId, uid);
        continue;
      }
      if (local.updatedAt.millisecondsSinceEpoch <= last) {
        await AppDatabase.instance.deleteContact(uid);
        await AppDatabase.instance.deleteContactSyncState(accountId, uid);
        pulled++;
      }
    }

    // 3) 推送本地新增 / 修改 / 删除（仅本账户）
    final locals = await AppDatabase.instance.getContacts(includeDeleted: true);
    final freshStates = await AppDatabase.instance.getContactSyncStates(accountId);
    final freshMap = {for (final s in freshStates) s['contact_uid'] as String: s};
    for (final contact in locals) {
      if (contact.uid.contains('-conflict-')) continue;
      final st = freshMap[contact.uid];
      // 首启演示联系人仅保留本地，不自动上传到用户的 CardDAV 通讯录
      if (contact.uid.startsWith('demo_contact_') && st == null) continue;
      final last = st?['last_synced_at'] as int? ?? 0;
      if (st != null && contact.updatedAt.millisecondsSinceEpoch <= last) continue;
      if (contact.deleted && st == null) continue;
      final href = (st?['remote_href'] as String?) ??
          uri.resolve('${_safeUid(contact.uid)}.vcf').toString();
      final target = Uri.parse(href);
      if (contact.deleted) {
        final del = await client.delete(target, headers: {'Authorization': headers['Authorization']!});
        if (del.statusCode == 200 || del.statusCode == 204 || del.statusCode == 404) {
          pushed++;
          await AppDatabase.instance.deleteContactSyncState(accountId, contact.uid);
          await AppDatabase.instance.deleteContact(contact.uid, hard: true);
        }
      } else {
        final body = VCardCodec.fold(VCardCodec.encode(contact));
        final put = await client.put(target,
            headers: {...headers, 'Content-Type': 'text/vcard; charset=utf-8'},
            body: body);
        if (put.statusCode >= 200 && put.statusCode < 300) {
          pushed++;
          await _markContactSynced(accountId, contact.uid,
              put.headers['etag'] ?? (st?['remote_etag'] as String? ?? ''), href,
              contact.updatedAt.millisecondsSinceEpoch);
        }
      }
    }

    await ContactScheduleSync.reconcile();
    await AppDatabase.instance.markCalendarSynced('local_birthday', at: nowMs);
    return SyncResult(name, pulled: pulled, pushed: pushed, conflicts: conflicts, merged: merged);
  }

  Future<Contact?> _findContactCandidate(Contact remote) async {
    final all = await AppDatabase.instance.getContacts();
    final matches = all
        .where((c) => c.uid != remote.uid && !c.uid.contains('-conflict-') && contactMatches(c, remote))
        .toList();
    if (matches.isEmpty) return null;
    matches.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return matches.first;
  }

  Future<void> _markContactSynced(String accountId, String uid, String etag, String href,
      int at) async {
    await AppDatabase.instance.upsertContactSyncState({
      'account_id': accountId,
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

  // ---------- 日历清单（CalDAV 集合）CRUD 传播 ----------
  /// 在指定 CalDAV 账户下创建远程日历集合（MKCALENDAR），返回集合 URL。
  Future<String?> createRemoteCalendar(Map<String, Object?> account, String calendarId,
      String name, String colorHex, {String? kind}) async {
    final base = (account['base_url'] as String? ?? '').trim();
    if (base.isEmpty) return null;
    final secret = await readSecret(account['id'] as String) ?? '';
    final headers = {'Authorization': _basicAuth(account['username'] as String? ?? '', secret)};
    final client = _createClient(allowSelfSigned: true);
    try {
      final baseUri = Uri.parse(base.endsWith('/') ? base : '$base/');
      final home = await _resolveHome(client, baseUri, headers) ?? baseUri;
      final slug = 'ms-${_safeUid(calendarId).toLowerCase()}-${DateTime.now().millisecondsSinceEpoch % 100000}';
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
    final client = _createClient(allowSelfSigned: true);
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
    final client = _createClient(allowSelfSigned: true);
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
      {String? href, int? lastSyncedAt}) async {
    await AppDatabase.instance.upsertSyncState({
      'account_id': accountId,
      'item_uid': uid,
      'remote_etag': etag,
      'remote_href': href,
      'last_synced_at': lastSyncedAt ?? DateTime.now().millisecondsSinceEpoch,
    });
  }

  String _basicAuth(String user, String pass) => 'Basic ${base64Encode(utf8.encode('$user:$pass'))}';

  String _safeName(String s) => s.replaceAll(RegExp(r'[^a-zA-Z0-9\u4e00-\u9fff_-]'), '_');

  String _safeUid(String uid) => uid.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

  String _xmlEscape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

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
}
