import 'dart:convert';

import 'contact.dart';

/// 单个联系人字段类型映射：原始值（vCard TYPE / X-ABLabel / Android 类型）→ 显示文字。
class ContactTypeMapping {
  final String raw;
  final String display;
  const ContactTypeMapping({required this.raw, required this.display});

  Map<String, Object?> toJson() => {'raw': raw, 'display': display};

  factory ContactTypeMapping.fromJson(Map<String, dynamic> j) => ContactTypeMapping(
        raw: (j['raw'] ?? j['r'] ?? '').toString().trim(),
        display: (j['display'] ?? j['d'] ?? '').toString().trim(),
      );

  ContactTypeMapping copyWith({String? raw, String? display}) =>
      ContactTypeMapping(raw: raw ?? this.raw, display: display ?? this.display);
}

/// 联系人字段类型映射表：原始值保持与 vCard / Android 一致，界面展示与下拉选项使用映射后的显示文字。
/// 未命中的原始值按原样显示；自定义添加的类型原始文字等于显示文字。
class ContactTypeMappings {
  final List<ContactTypeMapping> items;
  const ContactTypeMappings(this.items);

  /// 社交工具 / 即时通讯协议的规范原始值（与 vCard TYPE、Android Im 协议名统一）。
  /// 这些值只作为存储与映射键，界面显示文字由映射表决定。
  static const List<String> socialProtocolRaws = [
    'qq', 'skype', 'wechat', 'telegram', 'whatsapp', 'signal', 'line',
    'dingtalk', 'feishu', 'aim', 'msn', 'yahoo', 'gtalk', 'icq', 'jabber', 'other',
  ];

  /// 协议别名归一：大小写、X- 前缀、常见写法统一到 [socialProtocolRaws] 的规范值。
  static String canonicalProtocol(String? raw) {
    var s = (raw ?? '').trim().toLowerCase();
    if (s.startsWith('x-')) s = s.substring(2).trim();
    if (s.isEmpty) return '';
    switch (s) {
      case 'weixin':
      case 'wx':
        return 'wechat';
      case 'google_talk':
      case 'googletalk':
      case 'google talk':
      case 'gtalk':
        return 'gtalk';
      case 'windows live':
      case 'windows_live':
      case 'window live':
      case 'live':
      case 'msn':
        return 'msn';
      case 'sky':
        return 'skype';
      case 'qq':
        return 'qq';
      default:
        return s;
    }
  }

  static bool isPresetSocial(String? raw) {
    final c = canonicalProtocol(raw);
    return c == 'other' || socialProtocolRaws.contains(c);
  }

  static const List<ContactTypeMapping> defaultItems = [
    ContactTypeMapping(raw: 'home', display: '住宅'),
    ContactTypeMapping(raw: 'work', display: '工作'),
    ContactTypeMapping(raw: 'cell', display: '手机'),
    ContactTypeMapping(raw: 'mobile', display: '手机'),
    ContactTypeMapping(raw: 'fax', display: '传真'),
    ContactTypeMapping(raw: 'other', display: '其它'),
    ContactTypeMapping(raw: 'custom', display: '自定义'),
    ContactTypeMapping(raw: 'blog', display: '博客'),
    ContactTypeMapping(raw: 'profile', display: '个人主页'),
    ContactTypeMapping(raw: 'main', display: '主要'),
    ContactTypeMapping(raw: 'pager', display: '寻呼机'),
    ContactTypeMapping(raw: 'qq', display: 'QQ'),
    ContactTypeMapping(raw: 'skype', display: 'Skype'),
    ContactTypeMapping(raw: 'wechat', display: '微信'),
    ContactTypeMapping(raw: 'telegram', display: 'Telegram'),
    ContactTypeMapping(raw: 'whatsapp', display: 'WhatsApp'),
    ContactTypeMapping(raw: 'signal', display: 'Signal'),
    ContactTypeMapping(raw: 'line', display: 'LINE'),
    ContactTypeMapping(raw: 'dingtalk', display: '钉钉'),
    ContactTypeMapping(raw: 'feishu', display: '飞书'),
    ContactTypeMapping(raw: 'aim', display: 'AIM'),
    ContactTypeMapping(raw: 'msn', display: 'MSN'),
    ContactTypeMapping(raw: 'yahoo', display: 'Yahoo'),
    ContactTypeMapping(raw: 'gtalk', display: 'Google Talk'),
    ContactTypeMapping(raw: 'icq', display: 'ICQ'),
    ContactTypeMapping(raw: 'jabber', display: 'Jabber'),
  ];

  static const ContactTypeMappings defaults = ContactTypeMappings(defaultItems);

  factory ContactTypeMappings.decode(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return defaults;
    try {
      final list = jsonDecode(s);
      if (list is! List) return defaults;
      final out = <ContactTypeMapping>[];
      final seen = <String>{};
      for (final e in list) {
        if (e is! Map) continue;
        final m = ContactTypeMapping.fromJson(Map<String, dynamic>.from(e));
        if (m.raw.isEmpty) continue;
        final key = m.raw.toLowerCase();
        if (!seen.add(key)) continue;
        out.add(ContactTypeMapping(raw: m.raw, display: m.display.isEmpty ? m.raw : m.display));
      }
      return out.isEmpty ? defaults : ContactTypeMappings(out);
    } catch (_) {
      return defaults;
    }
  }

  String encode() => jsonEncode(items.map((e) => e.toJson()).toList());

  /// 原始值 → 显示文字；空值返回 ''，未命中返回原始文字（自定义类型原始文字等于显示文字）。
  String label(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return '';
    final key = s.toLowerCase();
    for (final m in items) {
      if (m.raw.toLowerCase() == key) {
        return m.display.trim().isEmpty ? m.raw : m.display.trim();
      }
    }
    return s;
  }

  /// 电话 / 邮箱类型显示：自定义类型使用自定义文字，预设类型使用映射显示文字。
  String valueLabel(ContactValue v) {
    final t = v.type.trim();
    final l = (v.label ?? '').trim();
    if (t == 'custom' || t.isEmpty) {
      return l.isEmpty ? label('custom') : label(l);
    }
    final base = label(t);
    return l.isEmpty ? base : '$base·${label(l)}';
  }

  /// 动态字段（地址 / 网址 / 社交）的分类原始值。
  String categoryRaw(ContactField f) {
    final l = (f.label ?? '').trim();
    final t = (f.type ?? '').trim();
    final tl = t.toLowerCase();
    if (f.isSocial) {
      if (tl.isNotEmpty && tl != 'custom') return canonicalProtocol(tl);
      if (l.isNotEmpty) return canonicalProtocol(l);
      if (f.key.startsWith('X-')) return canonicalProtocol(f.key.substring(2));
      return tl == 'custom' ? 'custom' : '';
    }
    if (f.isUrl || f.isAddress) {
      if (l.isNotEmpty) return l;
      return tl;
    }
    return '';
  }

  /// 动态字段分类显示文字（为空时回退为「其它」；自定义/未映射保持原始文字）。
  String fieldCategory(ContactField f) {
    final raw = categoryRaw(f);
    if (raw.isEmpty) return label('other');
    return label(raw);
  }

  /// 地址查看格式：类型：国家 省份 城市 地址 地址2（邮编）。
  String addressLine(ContactField f) {
    final cat = fieldCategory(f);
    final body = f.displayValue;
    if (body.isEmpty) return cat;
    if (cat.isEmpty) return body;
    return '$cat：$body';
  }

  ContactTypeMappings upsert(String raw, String display) {
    final r = raw.trim();
    if (r.isEmpty) return this;
    final d = display.trim().isEmpty ? r : display.trim();
    final key = r.toLowerCase();
    final out = <ContactTypeMapping>[];
    var replaced = false;
    for (final m in items) {
      if (m.raw.toLowerCase() == key) {
        out.add(ContactTypeMapping(raw: r, display: d));
        replaced = true;
      } else {
        out.add(m);
      }
    }
    if (!replaced) out.add(ContactTypeMapping(raw: r, display: d));
    return ContactTypeMappings(out);
  }

  ContactTypeMappings removeRaw(String raw) {
    final key = raw.trim().toLowerCase();
    return ContactTypeMappings(
      items.where((m) => m.raw.toLowerCase() != key).toList(),
    );
  }
}
