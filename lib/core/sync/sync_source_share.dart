import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

/// 远程同步源分享配置：导出后加密为可复制字符串 / 二维码，供另一设备快速导入。
class SyncSourceShare {
  final String protocol; // caldav | carddav | webdav
  final String provider; // synology | generic ...
  final String displayName;
  final String baseUrl;
  final String username;
  final String password;
  final bool allowSelfSigned;

  const SyncSourceShare({
    required this.protocol,
    this.provider = 'generic',
    required this.displayName,
    required this.baseUrl,
    this.username = '',
    this.password = '',
    this.allowSelfSigned = true,
  });

  factory SyncSourceShare.fromAccount(Map<String, Object?> account, {String password = ''}) =>
      SyncSourceShare(
        protocol: (account['protocol'] as String? ?? '').trim(),
        provider: (account['provider'] as String? ?? '').trim(),
        displayName: (account['display_name'] as String? ?? '').trim().isEmpty
            ? '同步账户'
            : (account['display_name'] as String? ?? '').trim(),
        baseUrl: (account['base_url'] as String? ?? '').trim(),
        username: (account['username'] as String? ?? '').trim(),
        password: password,
        allowSelfSigned: (account['allow_self_signed'] as int? ?? 1) == 1,
      );

  Map<String, Object?> toJson() => {
        'app': 'sqtaks',
        'v': 1,
        'protocol': protocol,
        'provider': provider,
        'name': displayName,
        'url': baseUrl,
        'user': username,
        'pass': password,
        'selfSigned': allowSelfSigned,
      };

  factory SyncSourceShare.fromJson(Map<String, dynamic> j) {
    final protocol = (j['protocol'] ?? '').toString().trim().toLowerCase();
    const allowed = {'caldav', 'carddav', 'webdav'};
    if (!allowed.contains(protocol)) {
      throw const FormatException('不支持的同步源协议');
    }
    final url = (j['url'] ?? '').toString().trim();
    if (url.isEmpty) throw const FormatException('同步源地址为空');
    final provider = (j['provider'] ?? '').toString().trim();
    final name = (j['name'] ?? '').toString().trim();
    return SyncSourceShare(
      protocol: protocol,
      provider: provider.isEmpty ? 'generic' : provider,
      displayName: name.isEmpty ? '同步账户' : name,
      baseUrl: url,
      username: (j['user'] ?? '').toString().trim(),
      password: (j['pass'] ?? '').toString(),
      allowSelfSigned: j['selfSigned'] is bool ? j['selfSigned'] as bool : true,
    );
  }

  String get protocolLabel => switch (protocol) {
        'caldav' => 'CalDAV',
        'carddav' => 'CardDAV',
        'webdav' => 'WebDAV',
        _ => protocol.toUpperCase(),
      };
}

/// 同步源加密字符串编解码：AES-256-GCM 认证加密，前缀 `SQTaksSync1.`，Base64URL 无填充。
class SyncSourceShareCodec {
  static const String prefix = 'SQTaksSync1.';
  static const int _nonceLength = 12;
  static const int _macLength = 16;

  static final SecretKey _key = SecretKey(
    crypto.sha256.convert(utf8.encode('magic_schedule.sync_source.share.aes256.v1')).bytes,
  );

  static Future<String> encode(SyncSourceShare share) async {
    final algo = AesGcm.with256bits();
    final nonce = algo.newNonce();
    final box = await algo.encrypt(
      utf8.encode(jsonEncode(share.toJson())),
      secretKey: _key,
      nonce: nonce,
    );
    final bytes = <int>[...nonce, ...box.cipherText, ...box.mac.bytes];
    return '$prefix${base64Url.encode(bytes).replaceAll('=', '')}';
  }

  static Future<SyncSourceShare> decode(String token) async {
    final s = token.trim();
    if (!s.startsWith(prefix)) {
      throw const FormatException('不是有效的同步源加密字符串');
    }
    final payload = s.substring(prefix.length).replaceAll(RegExp(r'\s+'), '');
    if (payload.isEmpty) throw const FormatException('加密字符串为空');
    List<int> bytes;
    try {
      bytes = base64Url.decode(base64Url.normalize(payload));
    } catch (_) {
      throw const FormatException('加密字符串格式错误');
    }
    if (bytes.length <= _nonceLength + _macLength) {
      throw const FormatException('加密字符串内容不完整');
    }
    final nonce = bytes.sublist(0, _nonceLength);
    final cipherText = bytes.sublist(_nonceLength, bytes.length - _macLength);
    final macBytes = bytes.sublist(bytes.length - _macLength);
    List<int> clear;
    try {
      final algo = AesGcm.with256bits();
      clear = await algo.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes)),
        secretKey: _key,
      );
    } catch (_) {
      throw const FormatException('加密字符串校验失败或已损坏');
    }
    try {
      final map = jsonDecode(utf8.decode(clear));
      if (map is! Map) throw const FormatException('内容格式错误');
      return SyncSourceShare.fromJson(Map<String, dynamic>.from(map));
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('加密字符串内容无法解析');
    }
  }
}
