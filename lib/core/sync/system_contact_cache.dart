import 'dart:convert';

import '../database/app_database.dart';

/// v0.3.3：系统通讯录（其他账号）分账号缓存通讯录工具。
///
/// 每个系统账号（如「小米账号」「本机」）在应用内对应一个 `kind='system'` 的通讯录，
/// 仅作为系统通讯录同步缓存：不参与 CardDAV 同步、不镜像到「神奇通讯录」账号；
/// 用户可在应用中增删改查，并手动「复制到远程通讯录」（复制为独立联系人，不是同步）。
class SystemContactCacheBooks {
  SystemContactCacheBooks._();

  /// 系统账号 → 缓存通讯录映射的设置键（JSON）：{bookId: {name, type, label}}。
  static const String accountsSettingKey = 'system_cache_accounts';
  static const String idPrefix = 'sysacc_';

  static bool isCacheBookId(String id) => id.startsWith(idPrefix);

  static String labelFor(String accountType, String accountName) {
    final n = accountName.trim();
    if (n.isNotEmpty) return n;
    final t = accountType.trim();
    if (t.isNotEmpty) return t;
    return '本机';
  }

  static String bookNameFor(String accountType, String accountName) =>
      '系统通讯录 · ${labelFor(accountType, accountName)}';

  /// 按系统账号生成稳定通讯录 ID（本机账号固定为 sysacc_local）。
  static String bookIdFor(String accountType, String accountName) {
    final t = accountType.trim();
    final n = accountName.trim();
    if (t.isEmpty && n.isEmpty) return '${idPrefix}local';
    final input = '$t|$n';
    var hash = 0xcbf29ce484222325;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return '$idPrefix${hash.toRadixString(16)}';
  }

  /// 从设置映射解析已登记的系统账号缓存通讯录（bookId → {name, type, label}）。
  static Map<String, Map<String, String>> accountsFromSettings(Map<String, String> settings) {
    final raw = settings[accountsSettingKey] ?? '{}';
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final e in decoded.entries)
          if (e.value is Map)
            e.key.toString(): {
              'name': (e.value as Map)['name']?.toString() ?? '',
              'type': (e.value as Map)['type']?.toString() ?? '',
              'label': (e.value as Map)['label']?.toString() ?? '本机',
            },
      };
    } catch (_) {
      return {};
    }
  }

  /// 读取已登记的系统账号缓存通讯录（bookId → {name, type, label}）。
  static Future<Map<String, Map<String, String>>> accounts(AppDatabase db) async =>
      accountsFromSettings(await db.allSettings());

  /// 登记系统账号（幂等）；已存在时不覆盖用户设置的别名/颜色。
  static Future<String> ensureBook(
    AppDatabase db, {
    required String accountType,
    required String accountName,
  }) async {
    final t = accountType.trim();
    final n = accountName.trim();
    final id = bookIdFor(t, n);
    final label = labelFor(t, n);
    final books = await db.getAddressBooks();
    if (!books.any((b) => b['id'] == id)) {
      await db.upsertAddressBook({
        'id': id,
        'name': bookNameFor(t, n),
        'alias': null,
        'color_hex': '#16806A',
        'kind': 'system',
        'account_id': null,
        'url': null,
        'read_only': 0,
        'enabled': 1,
        'created_at': DateTime.now().millisecondsSinceEpoch,
        'sort_order': await db.nextAddressBookSortOrder(),
      });
    }
    final registry = await accounts(db);
    registry[id] = {'name': n, 'type': t, 'label': label};
    await db.setSetting(accountsSettingKey, jsonEncode(registry));
    return id;
  }
}
