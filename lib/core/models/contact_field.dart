import 'dart:convert';

/// 联系人动态字段：承载 vCard / Android ContactsContract 中除姓名、电话、邮箱、
/// 公司、职位、备注、生日、纪念日以外的一切字段。
///
/// 设计目标：三方（群晖 CardDAV、本机系统通讯录、本地 SQLite）字段无损往返。
/// - 结构化属性（ADR / ORG / N）以 [components] 保存各子段，编码时逐段转义后再用 ';' 连接；
/// - [type] 保存 TYPE 参数或 IM 服务名（home / work / blog / profile / telegram / QQ ...）；
/// - [label] 保存 itemN.X-ABLabel 或 vCard 4.0 LABEL 参数；
/// - [group] 保存 itemN 分组前缀，便于还原 itemN.URL 与 itemN.X-ABLabel 的关联；
/// - [params] 原样保留其余参数，确保未知扩展不丢失。
class ContactField {
  final String key;
  final String value;
  final List<String>? components;
  final String? type;
  final String? label;
  final String? group;
  final Map<String, String> params;

  const ContactField({
    required this.key,
    this.value = '',
    this.components,
    this.type,
    this.label,
    this.group,
    this.params = const {},
  });

  /// 规范化属性名（去掉 itemN. 前缀并转大写）。
  static String normalizeKey(String raw) {
    var s = raw.trim();
    final dot = s.indexOf('.');
    if (dot > 0) s = s.substring(dot + 1);
    return s.toUpperCase();
  }

  /// 按未转义的 ';' 拆分结构化 vCard 值并逐段反转义。
  static List<String> splitStructured(String raw) {
    final parts = <String>[];
    final buf = StringBuffer();
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (ch == '\\' && i + 1 < raw.length) {
        final next = raw[++i];
        buf.write(next == 'n' || next == 'N' ? '\n' : next);
      } else if (ch == ';') {
        parts.add(buf.toString());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    parts.add(buf.toString());
    return parts;
  }

  /// vCard 原始值（结构化属性按各组件以 ';' 连接）。
  String get rawValue => components == null ? value : components!.join(';');

  /// vCard ADR 七段：PO Box(0); 地址2/Ext(1); 地址/Street(2); 城市(3); 省份(4); 邮编(5); 国家(6)。
  /// 展示顺序：国家 省份 城市 地址 地址2（邮编），忽略备用的 PO Box。
  String get addressBody {
    final p = components ?? const <String>[];
    String at(int i) => i >= 0 && i < p.length ? p[i].trim() : '';
    final parts = [at(6), at(4), at(3), at(2), at(1)].where((s) => s.isNotEmpty).toList();
    final postal = at(5);
    final body = parts.join(' ');
    if (postal.isEmpty) return body;
    return body.isEmpty ? '（$postal）' : '$body（$postal）';
  }

  /// 用于界面展示的可读值。
  String get displayValue {
    if (components == null || components!.isEmpty) return value.trim();
    if (key == 'ADR' || key == 'ADDRESS') return addressBody;
    return components!.where((s) => s.trim().isNotEmpty).join(' · ');
  }

  bool get isAddress => key == 'ADR' || key == 'ADDRESS';
  bool get isUrl => key == 'URL';

  bool get isSocial {
    if (key == 'IMPP' || key == 'IM') return true;
    if (!key.startsWith('X-')) return false;
    const hints = ['SKYPE', 'QQ', 'WECHAT', 'WEIXIN', 'TELEGRAM', 'WHATSAPP',
      'SIGNAL', 'LINE', 'MESSENGER', 'IM', 'TWITTER', 'DINGTALK', 'FEISHU'];
    return hints.any((h) => key.contains(h));
  }

  String get category => isAddress ? 'address' : (isUrl ? 'url' : (isSocial ? 'social' : 'other'));

  /// 用于同值比较的规范化指纹（不含 group，因分组编号只是打包细节）。
  String get fingerprint => [
        key,
        rawValue.trim(),
        (type ?? '').trim().toLowerCase(),
        (label ?? '').trim().toLowerCase(),
        params.entries.map((e) => '${e.key.toLowerCase()}=${e.value.trim().toLowerCase()}').toList()
          ..sort(),
      ].join('|');

  ContactField copyWith({
    String? key,
    String? value,
    List<String>? components,
    bool clearComponents = false,
    String? type,
    bool clearType = false,
    String? label,
    bool clearLabel = false,
    String? group,
    bool clearGroup = false,
    Map<String, String>? params,
  }) =>
      ContactField(
        key: key ?? this.key,
        value: value ?? this.value,
        components: clearComponents ? null : (components ?? this.components),
        type: clearType ? null : (type ?? this.type),
        label: clearLabel ? null : (label ?? this.label),
        group: clearGroup ? null : (group ?? this.group),
        params: params ?? this.params,
      );

  Map<String, Object?> toJson() => {
        'k': key,
        'v': value,
        if (components != null) 'c': components,
        if (type != null && type!.isNotEmpty) 't': type,
        if (label != null && label!.isNotEmpty) 'l': label,
        if (group != null && group!.isNotEmpty) 'g': group,
        if (params.isNotEmpty) 'p': params,
      };

  factory ContactField.fromJson(Map<String, dynamic> j) => ContactField(
        key: (j['k'] as String? ?? j['key'] as String? ?? '').trim().toUpperCase(),
        value: j['v'] as String? ?? j['value'] as String? ?? '',
        components: (j['c'] as List?)?.map((e) => e.toString()).toList(),
        type: j['t'] as String? ?? j['type'] as String?,
        label: j['l'] as String? ?? j['label'] as String?,
        group: j['g'] as String? ?? j['group'] as String?,
        params: (j['p'] as Map?)?.map((k, v) => MapEntry(k.toString(), v.toString())) ?? const {},
      );

  static List<ContactField> decodeList(Object? raw) {
    if (raw is! String || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw) as List;
      return list
          .whereType<Map>()
          .map((e) => ContactField.fromJson(Map<String, dynamic>.from(e)))
          .where((f) => f.key.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static String encodeList(List<ContactField> fields) => jsonEncode(fields.map((f) => f.toJson()).toList());

  @override
  bool operator ==(Object other) =>
      other is ContactField &&
      other.key == key &&
      other.rawValue == rawValue &&
      other.type == type &&
      other.label == label &&
      other.group == group &&
      _sameParams(other.params, params);

  @override
  int get hashCode => Object.hash(key, rawValue, type, label, group,
      Object.hashAllUnordered(params.entries.map((e) => Object.hash(e.key, e.value))));

  static bool _sameParams(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }
}
