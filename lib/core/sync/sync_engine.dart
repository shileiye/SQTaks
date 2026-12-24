import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:xml/xml.dart';

import '../database/app_database.dart';
import '../models/schedule_item.dart';
import '../platform/native_calendar.dart';
import '../utils/ical_codec.dart';

enum SyncProtocol { webdav, caldav, native }
enum SyncDirection { twoWay, pullOnly, pushOnly }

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

/// 同步总线：SQLite 为唯一事实源，按账户串行执行增量拉取/推送与冲突保护。
/// - WebDAV：读写共享目录下的 calendar.ics / tasks.ics，基于 ETag/Last-Modified 判断变更。
/// - CalDAV（Synology Calendar 重点适配）：PROPFIND 发现、REPORT calendar-query、PUT/DELETE + ETag。
/// - Native：平台原生日历 MethodChannel 双向同步。
class SyncEngine {
  SyncEngine({http.Client? client, FlutterSecureStorage? storage})
      : _client = client ?? http.Client(),
        _storage = storage ?? const FlutterSecureStorage();

  final http.Client _client;
  final FlutterSecureStorage _storage;

  static const synologyHelp = [
    'Synology Calendar 自 2.4.0 起不再由 WebDAV Server 提供 CalDAV 服务，请选择「CalDAV（群晖 Calendar）」。',
    'CalDAV 端口：HTTP 5000 / HTTPS 5001（2.5.0 起已关闭 38008 / 38443）。',
    '不支持 QuickConnect，请改用 DDNS、域名或内网 IP。',
    'macOS / iOS 要求受信任证书，建议 DDNS + Let\'s Encrypt。',
    'iOS 不支持非 ASCII 账号名，建议使用英文 DSM 账号。',
    'CalDAV URL 以「套件设置 → CalDAV 账号」复制值为准。',
    '不支持 Kerberos 认证。',
  ];

  /// 群晖常见 CalDAV 地址推断，最终以套件设置中复制值优先。
  static String guessSynologyCalDav(String host, String username) {
    var h = host.trim().replaceFirst(RegExp(r'^https?://'), '').replaceAll(RegExp(r'/+$'), '');
    h = h.split(':').first;
    return 'https://$h:5001/caldav/$username/';
  }

  Future<void> saveSecret(String accountId, String secret) =>
      _storage.write(key: 'sync_secret_$accountId', value: secret);

  Future<String?> readSecret(String accountId) async {
    try {
      return await _storage.read(key: 'sync_secret_$accountId');
    } catch (_) {
      return null;
    }
  }

  Future<void> removeSecret(String accountId) =>
      _storage.delete(key: 'sync_secret_$accountId');

  Future<SyncResult> syncAccount(Map<String, Object?> account) async {
    final id = account['id'] as String;
    final name = account['display_name'] as String? ?? id;
    final protocol = account['protocol'] as String? ?? 'caldav';
    final enabled = (account['enabled'] as int? ?? 1) == 1;
    if (!enabled) return SyncResult(name, error: '账户已禁用');
    try {
      final secret = await readSecret(id);
      switch (protocol) {
        case 'native':
          return await _syncNative(account, name);
        case 'webdav':
          return await _syncWebDav(account, name, secret ?? '');
        case 'caldav':
          return await _syncCalDav(account, name, secret ?? '');
        default:
          return SyncResult(name, error: '未知协议 $protocol');
      }
    } catch (e) {
      await AppDatabase.instance.setSyncAccountError(id, '$e');
      return SyncResult(name, error: '$e');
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
      await AppDatabase.instance.upsertSyncAccount({
        ...acc,
        'last_sync_at': DateTime.now().millisecondsSinceEpoch,
        'last_error': r.error,
      });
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
  Future<SyncResult> _syncWebDav(Map<String, Object?> account, String name, String secret) async {
    final base = (account['base_url'] as String? ?? '').trim();
    if (base.isEmpty) return SyncResult(name, error: '未填写 WebDAV 地址');
    final uri = Uri.parse(base.endsWith('/') ? base : '$base/');
    final auth = _basicAuth(account['username'] as String? ?? '', secret);
    final headers = {'Authorization': auth};

    // 1) PROPFIND 获取 ETag
    final prop = await _client.send(http.Request('PROPFIND', uri)
      ..headers.addAll({...headers, 'Depth': '0', 'Content-Type': 'application/xml'})
      ..body = '<?xml version="1.0"?><D:propfind xmlns:D="DAV:"><D:prop><D:getetag/></D:prop></D:propfind>');
    final propBody = await prop.stream.bytesToString();
    final remoteETag = _propfindETag(propBody);

    final states = await AppDatabase.instance.getSyncStates(account['id'] as String);
    String? localETag;
    for (final s in states) {
      if (s['remote_etag'] != null && (s['remote_etag'] as String).isNotEmpty) {
        localETag = s['remote_etag'] as String;
        break;
      }
    }
    final remoteChanged = remoteETag != null && remoteETag != localETag;

    var pulled = 0;
    if (remoteChanged) {
      final res = await _client.get(uri, headers: headers);
      if (res.statusCode == 200) {
        final remoteItems = ICalCodec.decodeCalendar(res.body);
        for (final item in remoteItems) {
          final local = await AppDatabase.instance.getItemByUid(item.uid);
          if (local == null) {
            await AppDatabase.instance.saveItem(item, bumpVersion: false);
            await _markSynced(account['id'] as String, item.uid, remoteETag);
            pulled++;
          } else if (local.updatedAt.isBefore(item.updatedAt) && local.title != item.title) {
            await AppDatabase.instance.saveItem(item, bumpVersion: false);
            pulled++;
          }
        }
      } else if (res.statusCode != 404) {
        return SyncResult(name, error: 'WebDAV GET ${res.statusCode}');
      }
    }

    // 2) 推送本地变更
    final all = await AppDatabase.instance.getItems();
    final stateMap = {for (final s in states) s['item_uid'] as String: s};
    final changed = all.where((i) {
      final s = stateMap[i.uid];
      return s == null || (i.updatedAt.millisecondsSinceEpoch > (s['last_synced_at'] as int? ?? 0));
    }).toList();
    var pushed = 0;
    if (changed.isNotEmpty) {
      final payload = ICalCodec.encodeCalendar(changed);
      final put = await _client.put(uri, headers: {...headers, 'Content-Type': 'text/calendar; charset=utf-8'}, body: payload);
      if (put.statusCode >= 200 && put.statusCode < 300) {
        final newETag = put.headers['etag'] ?? remoteETag;
        for (final i in changed) {
          await _markSynced(account['id'] as String, i.uid, newETag);
        }
        pushed = changed.length;
      } else {
        return SyncResult(name, pulled: pulled, pushed: pushed, error: 'WebDAV PUT ${put.statusCode}');
      }
    }
    return SyncResult(name, pulled: pulled, pushed: pushed);
  }

  // ---------- CalDAV（Synology Calendar） ----------
  Future<SyncResult> _syncCalDav(Map<String, Object?> account, String name, String secret) async {
    final base = (account['base_url'] as String? ?? '').trim();
    if (base.isEmpty) return SyncResult(name, error: '未填写 CalDAV 地址');
    final uri = Uri.parse(base.endsWith('/') ? base : '$base/');
    final auth = _basicAuth(account['username'] as String? ?? '', secret);
    final headers = {'Authorization': auth, 'Content-Type': 'application/xml; charset=utf-8'};

    // 1) PROPFIND 发现日历资源与 ctag
    final req = http.Request('PROPFIND', uri)
      ..headers.addAll({...headers, 'Depth': '1'})
      ..body = '<?xml version="1.0"?><D:propfind xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
          '<D:prop><D:resourcetype/><D:displayname/><D:getetag/><C:calendar-timezone/></D:prop></D:propfind>';
    final resp = await _client.send(req);
    final body = await resp.stream.bytesToString();
    if (resp.statusCode != 207 && resp.statusCode != 200) {
      return SyncResult(name, error: 'CalDAV PROPFIND ${resp.statusCode}');
    }
    final hrefs = _extractHrefs(body);
    final calendarUrls = <Uri>[];
    for (final h in hrefs) {
      final resolved = uri.resolve(h);
      if (resolved.path != uri.path && (h.endsWith('/') || _isIcs(h))) {
        calendarUrls.add(resolved);
      }
    }
    if (calendarUrls.isEmpty) calendarUrls.add(uri);

    var pulled = 0, pushed = 0, conflicts = 0;
    for (final calUri in calendarUrls) {
      // REPORT calendar-query 拉取时间窗内资源
      final report = http.Request('REPORT', calUri)
        ..headers.addAll({...headers, 'Depth': '1'})
        ..body = '<?xml version="1.0"?><C:calendar-query xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
            '<D:prop><D:getetag/><C:calendar-data/></D:prop>'
            '<C:filter><C:comp-filter name="VCALENDAR"><C:comp-filter name="VEVENT"/>'
            '<C:comp-filter name="VTODO"/></C:comp-filter></C:filter></C:calendar-query>';
      final rr = await _client.send(report);
      final rb = await rr.stream.bytesToString();
      if (rr.statusCode == 207 || rr.statusCode == 200) {
        final parsed = _parseCalendarData(rb);
        for (final entry in parsed) {
          final remoteItems = ICalCodec.decodeCalendar(entry.ics,
              fallbackCalendar: account['provider'] == 'synology' ? 'synology_calendar' : 'caldav');
          for (final item in remoteItems) {
            final local = await AppDatabase.instance.getItemByUid(item.uid);
            if (local == null) {
              await AppDatabase.instance.saveItem(item, bumpVersion: false);
              await _markSynced(account['id'] as String, item.uid, entry.etag);
              pulled++;
            } else if (local.updatedAt != item.updatedAt &&
                local.title != item.title &&
                local.version > 1) {
              // 双向修改冲突：保留本地并生成标记，绝不静默覆盖
              await AppDatabase.instance.saveItem(local.copyWith(
                  title: '[冲突副本] ${item.title}',
                  uid: '${item.uid}-conflict-${DateTime.now().millisecondsSinceEpoch}',
                  version: 1,
                  createdAt: DateTime.now().toUtc(),
                  updatedAt: DateTime.now().toUtc()));
              conflicts++;
            }
          }
        }
      }

      // 推送本地新增/变更条目
      final states = await AppDatabase.instance.getSyncStates(account['id'] as String);
      final stateMap = {for (final s in states) s['item_uid'] as String: s};
      final locals = await AppDatabase.instance.getItems();
      for (final item in locals) {
        final s = stateMap[item.uid];
        if (s != null && item.updatedAt.millisecondsSinceEpoch <= (s['last_synced_at'] as int? ?? 0)) {
          continue;
        }
        final itemUri = calUri.resolve('${item.uid}.ics');
        if (item.deleted) {
          await _client.delete(itemUri, headers: {'Authorization': auth});
        } else {
          final put = await _client.put(itemUri,
              headers: {...headers, 'Content-Type': 'text/calendar; charset=utf-8'},
              body: ICalCodec.encodeCalendar([item]));
          if (put.statusCode >= 200 && put.statusCode < 300) {
            pushed++;
            await _markSynced(account['id'] as String, item.uid, put.headers['etag']);
          }
        }
      }
    }
    return SyncResult(name, pulled: pulled, pushed: pushed, conflicts: conflicts);
  }

  Future<void> _markSynced(String accountId, String uid, String? etag) async {
    await AppDatabase.instance.upsertSyncState({
      'account_id': accountId,
      'item_uid': uid,
      'remote_etag': etag,
      'last_synced_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  String _basicAuth(String user, String pass) =>
      'Basic ${base64Encode(utf8.encode('$user:$pass'))}';

  bool _isIcs(String href) => href.toLowerCase().endsWith('.ics');

  String? _propfindETag(String xmlBody) {
    try {
      final doc = XmlDocument.parse(xmlBody);
      final els = doc.findAllElements('getetag');
      if (els.isEmpty) return null;
      return els.first.innerText.trim();
    } catch (_) {
      return null;
    }
  }

  List<String> _extractHrefs(String xmlBody) {
    try {
      final doc = XmlDocument.parse(xmlBody);
      return doc.findAllElements('href').map((e) => e.innerText.trim()).toList();
    } catch (_) {
      return [];
    }
  }

  List<({String etag, String ics})> _parseCalendarData(String xmlBody) {
    final out = <({String etag, String ics})>[];
    try {
      final doc = XmlDocument.parse(xmlBody);
      for (final resp in doc.findAllElements('response')) {
        final etag = resp.findAllElements('getetag').map((e) => e.innerText.trim()).firstOrNull;
        final data = resp.findAllElements('calendar-data').map((e) => e.innerText).firstOrNull;
        if (data != null && data.contains('BEGIN:VCALENDAR')) {
          out.add((etag: etag ?? '', ics: data));
        }
      }
    } catch (_) {}
    return out;
  }
}
