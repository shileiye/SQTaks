/// 通讯录（地址簿）模型：用户自建本地清单、系统分账号缓存通讯录、CardDAV 远程通讯录统一建模。
/// 远程日程清单（CalDAV 集合）与通讯录均支持本地别名（alias），展示时别名优先。
class AddressBook {
  final String id;
  final String name;
  final String alias;
  final String colorHex;
  final String kind; // local | system | carddav
  final String? accountId;
  final String? url;
  final bool readOnly;
  final bool enabled;
  final int? lastSyncedAt;
  final int createdAt;

  const AddressBook({
    required this.id,
    required this.name,
    this.alias = '',
    this.colorHex = '#2563EB',
    this.kind = 'local',
    this.accountId,
    this.url,
    this.readOnly = false,
    this.enabled = true,
    this.lastSyncedAt,
    this.createdAt = 0,
  });

  /// v0.3.4 起已移除的历史占位通讯录 ID（仅用于迁移与测试断言其不存在）。
  static const localDefaultId = 'local_default';
  static const systemDefaultId = 'system_default';

  String get displayName => alias.trim().isNotEmpty ? alias.trim() : name;
  bool get isRemote => kind == 'carddav';
  bool get isSystem => kind == 'system';
  bool get isLocal => kind == 'local';

  String get kindLabel => switch (kind) {
        'carddav' => 'CardDAV',
        'system' => '本机系统',
        _ => '本地',
      };

  /// 远程地址簿稳定 ID：按账户 + 规范化 URL 生成（FNV-1a 64 位，跨重启稳定）。
  static String remoteIdFor(String accountId, String url) {
    final normalized = url.trim().replaceAll(RegExp(r'/+$'), '').toLowerCase();
    final input = '$accountId|$normalized';
    var hash = 0xcbf29ce484222325;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return 'carddav_${hash.toRadixString(16)}';
  }

  factory AddressBook.fromMap(Map<String, Object?> m) => AddressBook(
        id: m['id'] as String,
        name: m['name'] as String? ?? '',
        alias: m['alias'] as String? ?? '',
        colorHex: m['color_hex'] as String? ?? '#2563EB',
        kind: m['kind'] as String? ?? 'local',
        accountId: m['account_id'] as String?,
        url: m['url'] as String?,
        readOnly: (m['read_only'] as int? ?? 0) == 1,
        enabled: (m['enabled'] as int? ?? 1) == 1,
        lastSyncedAt: m['last_synced_at'] as int?,
        createdAt: m['created_at'] as int? ?? 0,
      );
}
