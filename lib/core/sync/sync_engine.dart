import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:xml/xml.dart';

import '../database/app_database.dart';
import '../models/schedule_item.dart';
import '../platform/native_calendar.dart';
import '../utils/ical_codec.dart';

enum SyncProtocol { webdav, caldav, native }
enum SyncDirection { twoWay, pullOnly, pushOnly }

const String _caldavNs = 'urn:ietf:params:xml:ns:caldav';

class SyncResult {
  final String accountName;
  final int pulled;
  final int pushed;
  final int conflicts;
  final String? error;
  const SyncResult(this.accountName,
      {this.pulled = 0, this.pushed = 0, this.conflicts = 0, this.error});
  bool get ok => error == null;
  @override
  String toString() => '$accountName: 拉取 $pulled / 推送 $pushed / 冲突 $conflicts${error == null ? '' : ' · $error'}';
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
/// - CalDAV（Synology Calendar / DAViCal 重点适配）：calendar-home-set 发现 →
///   PROPFIND 日历集合 → REPORT calendar-query → PUT/DELETE + ETag。
/// - WebDAV：读写共享目录下的 calendar.ics / tasks.ics，基于 ETag 增量合并。
/// - Native：平台原生日历 MethodChannel 双向同步。
class SyncEngine {
  SyncEngine({http.Client? client, FlutterSecureStorage? storage, this.allowSelfSigned = true,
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
    try {
      final secret = await readSecret(id);
      switch (protocol) {
        case 'native':
          return await _syncNative(account, name);
        case 'webdav':
          return await _syncWebDav(client, account, name, secret ?? '');
        case 'caldav':
          return await _syncCalDav(client, account, name, secret ?? '');
        default:
          return SyncResult(name, error: '未知协议 $protocol');
      }
    } catch (e) {
      await AppDatabase.instance.setSyncAccountError(id, '$e');
      return SyncResult(name, error: '$e');
    } finally {
      if (ownsClient) client.close();
    }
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
      await AppDatabase.instance.setSyncAccountError(acc['id'] as String, r.error);
      if (r.ok) {
        await AppDatabase.instance.upsertSyncAccount({
          ...acc,
          'last_sync_at': DateTime.now().millisecondsSinceEpoch,
          'last_error': null,
        });
      }
    }
    return SyncResult('全部同步', pulled: pulled, pushed: pushed, conflicts: conflicts,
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
    final locals = await AppDatabase.instance.getItems(from: now.subtract(const Duration(days: 30)),
        to: now.add(const Duration(days: 365)));
    var pushed = 0;
    for (final item in locals) {
      if (item.calendarId.startsWith('native_')) continue;
      if (item.kind != ItemKind.event) continue;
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
            await _markSynced(account['id'] as String, item.uid, remoteETag,
                href: uri.toString());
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

    var pulled = 0, pushed = 0, conflicts = 0;
    for (final remoteCal in remoteCalendars) {
      final components = remoteCal.components.toList();
      for (final comp in components) {
        final kind = comp == 'VTODO' ? ItemKind.task : ItemKind.event;
        final localCalId = 'caldav_${accountId}_${_safeName(remoteCal.name)}_${kind.value}';
        await AppDatabase.instance.upsertCalendar({
          'id': localCalId,
          'name': '${account['provider'] == 'synology' ? '群晖' : 'CalDAV'} · ${remoteCal.name}',
          'color_hex': kind == ItemKind.event ? '#2563EB' : '#16806A',
          'kind': kind.value,
          'source_type': 'caldav',
          'source_account': accountId,
          'external_url': remoteCal.url.toString(),
          'visible': 1,
          'sync_enabled': 1,
        });

        final resources = await _reportCalendar(client, remoteCal.url, headers, comp);
        final states = await AppDatabase.instance.getSyncStates(accountId);
        final stateMap = {for (final s in states) s['item_uid'] as String: s};
        final nowMs = DateTime.now().millisecondsSinceEpoch;

        for (final res in resources) {
          final decoded = ICalCodec.decodeCalendar(res.ics, fallbackCalendar: localCalId);
          for (final raw in decoded) {
            if (raw.kind != kind) continue;
            final item = raw.copyWith(calendarId: localCalId);
            final existing = await AppDatabase.instance.getItemByUid(item.uid);
            final state = stateMap[item.uid];
            final last = state?['last_synced_at'] as int? ?? 0;
            final remoteEtag = res.etag;
            final remoteChanged = state == null || (remoteEtag.isNotEmpty && remoteEtag != state['remote_etag']);
            final localChanged = existing != null && existing.updatedAt.millisecondsSinceEpoch > last;
            final href = remoteCal.url.resolve(res.href).toString();

            if (existing == null) {
              await AppDatabase.instance.saveItem(item, bumpVersion: false);
              await _markSynced(accountId, item.uid, remoteEtag, href: href, lastSyncedAt: nowMs);
              pulled++;
            } else if (remoteChanged && localChanged) {
              // 双向同时修改：保留本地并生成冲突副本，绝不静默覆盖
              await AppDatabase.instance.saveItem(existing.copyWith(
                uid: '${item.uid}-conflict-$nowMs',
                title: '[冲突副本] ${item.title}',
                version: 1,
                createdAt: DateTime.now().toUtc(),
                updatedAt: DateTime.now().toUtc(),
              ), bumpVersion: false);
              conflicts++;
            } else if (remoteChanged) {
              await AppDatabase.instance.saveItem(item.copyWith(id: existing.id), bumpVersion: false);
              await _markSynced(accountId, item.uid, remoteEtag, href: href, lastSyncedAt: nowMs);
              pulled++;
            }
          }
        }

        // 推送本地新增/变更/删除条目
        final locals = await AppDatabase.instance.getItems(kind: kind, includeDeleted: true);
        final freshStates = await AppDatabase.instance.getSyncStates(accountId);
        final freshMap = {for (final s in freshStates) s['item_uid'] as String: s};
        for (final item in locals) {
          final st = freshMap[item.uid];
          final last = st?['last_synced_at'] as int? ?? 0;
          if (st != null && item.updatedAt.millisecondsSinceEpoch <= last) continue;
          final href = (st?['remote_href'] as String?) ??
              remoteCal.url.resolve('${_safeUid(item.uid)}.ics').toString();
          final target = Uri.parse(href);
          if (item.deleted) {
            final resp = await client.delete(target, headers: {'Authorization': headers['Authorization']!});
            if (resp.statusCode == 204 || resp.statusCode == 200 || resp.statusCode == 404) {
              pushed++;
              await _markSynced(accountId, item.uid, '', href: href, lastSyncedAt: item.updatedAt.millisecondsSinceEpoch);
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
      }
    }
    return SyncResult(name, pulled: pulled, pushed: pushed, conflicts: conflicts);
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
        if (lower.endsWith('.in/') || lower.endsWith('.out/') ||
            lower.contains('schedule-inbox') || lower.contains('schedule-outbox')) {
          continue;
        }
        final url = home.resolve(href);
        if (!seen.add(url.toString())) continue;
        final displayName = _elements(resp, 'displayname')
            .map((e) => e.innerText.trim()).firstOrNull;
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

  String _basicAuth(String user, String pass) =>
      'Basic ${base64Encode(utf8.encode('$user:$pass'))}';

  String _safeName(String s) =>
      s.replaceAll(RegExp(r'[^a-zA-Z0-9\u4e00-\u9fff_-]'), '_');

  String _safeUid(String uid) =>
      uid.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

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
