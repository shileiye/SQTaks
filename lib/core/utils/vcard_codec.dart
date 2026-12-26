import '../models/contact.dart';

class _VProp {
  final String name;
  final String? group;
  final String rawValue;
  final Map<String, String> params;
  const _VProp(this.name, this.group, this.rawValue, this.params);
}

/// vCard 3.0 / 4.0 编解码：面向群晖 Contacts（CardDAV）与通用 CardDAV 服务端。
/// - 写出采用 vCard 3.0（Synology Contacts 仅支持 3.0）；读取同时兼容 4.0。
/// - 生日用 BDAY；无年份生日按 Apple/Synology 约定写 1604 年 + X-APPLE-OMIT-YEAR=1604。
/// - 事件/纪念日按 Apple/Synology 的 itemN.X-ABDATE + itemN.X-ABLabel 扩展写出，
///   读取兼容 4.0 的 ANNIVERSARY 与 X-ANNIVERSARY。
/// - v0.1.2：所有动态字段（ORG 部门、ADR、URL、IMPP/X-SKYPE 等社交工具与任意未知属性）
///   通过 Contact.extraFields 无损往返，避免同步时丢弃群晖或本机联系人字段。
class VCardCodec {
  /// 这些属性已由 Contact 的一等字段承载，不重复进入 [Contact.extraFields]。
  static const _handled = <String>{
    'BEGIN', 'END', 'VERSION', 'UID', 'FN', 'N', 'NICKNAME', 'BDAY', 'NOTE', 'REV',
    'ORG', 'TITLE', 'TEL', 'EMAIL', 'ADR', 'ANNIVERSARY', 'X-ANNIVERSARY', 'X-ABDATE',
    'X-ABLABEL', 'PRODID',
  };

  static String encode(Contact c, {DateTime? rev}) {
    final buf = StringBuffer()
      ..writeln('BEGIN:VCARD')
      ..writeln('VERSION:3.0')
      ..writeln('UID:${_escape(c.uid)}')
      ..writeln('FN:${_escape(c.displayName)}');
    final nField = c.extraFields.where((f) => f.key == 'N').firstOrNull;
    if (nField != null && nField.components != null && nField.components!.length >= 5) {
      buf.writeln('N:${nField.components!.map(_escape).join(';')}');
    } else {
      buf.writeln('N:${_escape(c.familyName)};${_escape(c.givenName)};;;');
    }
    buf.writeln('REV:${_utcStamp(rev ?? c.updatedAt)}');
    if (c.nickname.isNotEmpty) buf.writeln('NICKNAME:${_escape(c.nickname)}');

    // ORG：第 1 段公司，后续为部门（可多级，用 ';' 分隔）
    final orgParts = <String>[
      c.company,
      ...c.department.split(';').map((s) => s.trim()).where((s) => s.isNotEmpty),
    ].where((s) => s.isNotEmpty).toList();
    if (orgParts.isNotEmpty) buf.writeln('ORG:${orgParts.map(_escape).join(';')}');
    if (c.title.isNotEmpty) buf.writeln('TITLE:${_escape(c.title)}');

    for (final p in c.phones) {
      if (p.value.isEmpty) continue;
      final params = _encodeValueParams(type: p.type, label: p.label, extra: p.params);
      buf.writeln('TEL$params:${_escape(p.value)}');
    }
    for (final e in c.emails) {
      if (e.value.isEmpty) continue;
      final params = _encodeValueParams(type: e.type, label: e.label, extra: e.params);
      buf.writeln('EMAIL$params:${_escape(e.value)}');
    }

    // 动态字段先写出；分组编号与事件编号错开，避免 itemN.X-ABLabel 串号
    var groupIdx = 1;
    for (final ev in c.events) {
      final label = ev.label.trim().isEmpty ? '纪念日' : ev.label.trim();
      buf
        ..writeln('item$groupIdx.X-ABDATE:${ev.date.toVCard3Date()}')
        ..writeln('item$groupIdx.X-ABLabel:${_escape(label)}');
      groupIdx++;
    }
    for (final f in c.extraFields) {
      if (f.key.isEmpty || f.key == 'N') continue;
      final raw = f.components == null ? _escape(f.rawValue) : f.components!.map(_escape).join(';');
      final paramStr = _encodeFieldParams(f);
      // 分组编号由事件编号之后重新分配，避免复用旧 itemN 与事件标签串号
      var g = '';
      final label = (f.label ?? '').trim().isNotEmpty
          ? f.label!.trim()
          : (f.type != null && (f.isUrl || f.key.startsWith('X-')) ? f.type!.trim() : '');
      if (label.isNotEmpty) g = 'item${groupIdx++}';
      final prefix = g.isEmpty ? '' : '$g.';
      buf.writeln('$prefix${f.key}$paramStr:$raw');
      if (label.isNotEmpty) {
        buf.writeln('$g.X-ABLabel:${_escape(label)}');
      }
    }

    // 兼容历史数据：只有旧 address 而无 ADR 动态字段时写出家庭地址
    if (!c.extraFields.any((f) => f.isAddress) && c.address.isNotEmpty) {
      buf.writeln('ADR;TYPE=home:;;${_escape(c.address)};;;;');
    }
    if (c.note.isNotEmpty) buf.writeln('NOTE:${_escape(c.note)}');
    if (c.birthday != null) {
      if (c.birthday!.hasYear) {
        buf.writeln('BDAY:${c.birthday!.toVCard3Date()}');
      } else {
        buf.writeln('BDAY;X-APPLE-OMIT-YEAR=1604:${c.birthday!.toVCard3Date()}');
      }
    }
    buf.writeln('END:VCARD');
    return buf.toString();
  }

  static String _encodeValueParams({
    required String type,
    String? label,
    Map<String, String> extra = const {},
  }) {
    final parts = <String>[];
    final t = _normType(type);
    if (t.isNotEmpty) parts.add('TYPE=$t');
    if (label != null && label.trim().isNotEmpty) parts.add('LABEL=${_escapeParam(label.trim())}');
    for (final e in extra.entries) {
      if (e.key.toUpperCase() == 'TYPE' || e.key.toUpperCase() == 'LABEL') continue;
      parts.add('${e.key}=${_escapeParam(e.value)}');
    }
    return parts.isEmpty ? '' : ';${parts.join(';')}';
  }

  static String _encodeFieldParams(ContactField f) {
    final parts = <String>[];
    if (f.type != null && f.type!.trim().isNotEmpty && !(f.isUrl || f.key.startsWith('X-'))) {
      parts.add('TYPE=${_escapeParam(f.type!.trim())}');
    }
    for (final e in f.params.entries) {
      final k = e.key.toUpperCase();
      if (k == 'TYPE' || k == 'LABEL') continue;
      parts.add('$k=${_escapeParam(e.value)}');
    }
    return parts.isEmpty ? '' : ';${parts.join(';')}';
  }

  static String _escapeParam(String s) => s
      .replaceAll('\\', '\\\\')
      .replaceAll(';', '\\;')
      .replaceAll(':', '\\:')
      .replaceAll(',', '\\,');

  /// 解析单个或多个 vCard，返回联系人列表（不含同步开关，调用方按本地开关合并）。
  static List<Contact> decodeAll(String source, {String? fallbackUid, DateTime? fallbackTime}) {
    final lines = _unfold(source);
    final out = <Contact>[];
    final entries = <_VProp>[];
    var inCard = false;

    void flush() {
      if (!inCard) return;
      String? first(String name, {String? group}) => entries
          .where((e) => e.name == name && (group == null || e.group == group))
          .map((e) => _unescape(e.rawValue))
          .firstOrNull;

      final fn = first('FN') ?? first('NICKNAME') ?? '';
      final nRaw = first('N') ?? '';
      var family = '', given = '';
      final extraFields = <ContactField>[];
      if (nRaw.isNotEmpty) {
        final parts = ContactField.splitStructured(nRaw);
        if (parts.isNotEmpty) family = parts[0];
        if (parts.length > 1) given = parts[1];
        if (parts.length > 2 && parts.sublist(2).any((s) => s.trim().isNotEmpty)) {
          extraFields.add(ContactField(
            key: 'N',
            components: parts.length >= 5
                ? parts
                : [...parts, ...List.filled(5 - parts.length, '')],
          ));
        }
      }
      final name = fn.isNotEmpty ? fn : [family, given].where((s) => s.isNotEmpty).join(' ');
      final uidRaw = first('UID');
      final uid = (uidRaw == null || uidRaw.isEmpty) ? (fallbackUid ?? '') : uidRaw;
      if (name.isEmpty && uid.isEmpty) return;

      // itemN.X-ABLabel 分组标签表
      final groupLabels = <String, String>{};
      for (final e in entries) {
        if (e.name == 'X-ABLABEL' && e.group != null) {
          groupLabels[e.group!] = _unescape(e.rawValue);
        }
      }

      final phones = <ContactValue>[];
      final emails = <ContactValue>[];
      for (final e in entries) {
        final val = _unescape(e.rawValue);
        if (val.trim().isEmpty) continue;
        final label = e.params['LABEL'] ??
            (e.group != null ? groupLabels[e.group!] : null);
        if (e.name == 'TEL') {
          phones.add(ContactValue(val,
              type: _typeFrom(e.params)!,
              label: label,
              params: _extraParams(e.params)));
        } else if (e.name == 'EMAIL') {
          emails.add(ContactValue(val,
              type: _typeFrom(e.params)!,
              label: label,
              params: _extraParams(e.params)));
        }
      }

      // ADR：多条结构化地址全部保留为动态字段
      String address = '';
      for (final e in entries.where((x) => x.name == 'ADR')) {
        final components = ContactField.splitStructured(_unescape(e.rawValue));
        final f = ContactField(
          key: 'ADR',
          value: components.join(' '),
          components: components,
          type: _typeFrom(e.params, fallback: null),
          label: e.params['LABEL'] ?? (e.group != null ? groupLabels[e.group!] : null),
          group: e.group,
          params: _extraParams(e.params),
        );
        extraFields.add(f);
        if (address.isEmpty) address = f.displayValue;
      }

      final orgRaw = first('ORG');
      var company = '', department = '';
      if (orgRaw != null && orgRaw.isNotEmpty) {
        final parts = ContactField.splitStructured(orgRaw);
        if (parts.isNotEmpty) company = parts[0].trim();
        if (parts.length > 1) {
          department = parts.sublist(1).map((s) => s.trim()).where((s) => s.isNotEmpty).join(';');
        }
      }

      // URL / IMPP / X-* / 其它任意属性：全部保留
      for (final e in entries) {
        if (_handled.contains(e.name)) continue;
        final val = _unescape(e.rawValue);
        if (val.trim().isEmpty && e.name != 'PHOTO') continue;
        final label = e.params['LABEL'] ??
            (e.group != null ? groupLabels[e.group!] : null);
        String? type = _typeFrom(e.params, fallback: null) ?? e.params['X-SERVICE-TYPE'];
        if (e.name == 'IMPP' && type == null) {
          final scheme = val.split(':').firstOrNull?.trim().toLowerCase() ?? '';
          if (scheme.isNotEmpty && scheme.length <= 20 && !scheme.contains(' ')) type = scheme;
        }
        extraFields.add(ContactField(
          key: e.name,
          value: val,
          type: type,
          label: label,
          group: e.group,
          params: _extraParams(e.params),
        ));
      }

      ContactDate? birthday;
      final bdayRaw = first('BDAY');
      if (bdayRaw != null) birthday = ContactDate.parseVCard(bdayRaw);

      final events = <ContactEvent>[];
      for (final e in entries.where((x) => x.name == 'X-ABDATE')) {
        final date = ContactDate.parseVCard(_unescape(e.rawValue));
        if (date == null) continue;
        final rawLabel = (e.group != null ? groupLabels[e.group!] : null) ?? '纪念日';
        events.add(ContactEvent(label: _normalizeLabel(rawLabel), date: date));
      }
      final anniv = first('ANNIVERSARY') ?? first('X-ANNIVERSARY');
      if (anniv != null) {
        final date = ContactDate.parseVCard(anniv);
        if (date != null && !events.any((e) => e.date == date)) {
          events.add(ContactEvent(label: '纪念日', date: date));
        }
      }
      final revRaw = first('REV');
      final rev = _parseRev(revRaw);
      final now = fallbackTime ?? DateTime.now().toUtc();
      out.add(Contact(
        uid: uid,
        displayName: name.isEmpty ? '未命名联系人' : name,
        givenName: given,
        familyName: family,
        nickname: _unescape(first('NICKNAME') ?? ''),
        phones: phones,
        emails: emails,
        company: company,
        department: department,
        title: _unescape(first('TITLE') ?? ''),
        address: address,
        note: _unescape(first('NOTE') ?? ''),
        birthday: birthday,
        events: events,
        extraFields: extraFields,
        createdAt: rev ?? now,
        updatedAt: rev ?? now,
      ));
    }

    for (final raw in lines) {
      final idx = raw.indexOf(':');
      if (idx < 0) continue;
      final left = raw.substring(0, idx);
      final value = raw.substring(idx + 1);
      final parsed = _parseLeft(left);
      if (parsed == null) continue;
      final name = parsed.name;
      final group = parsed.group;
      final params = parsed.params;
      if (name == 'BEGIN' && _unescape(value).toUpperCase() == 'VCARD') {
        inCard = true;
        entries.clear();
      } else if (name == 'END' && _unescape(value).toUpperCase() == 'VCARD') {
        flush();
        inCard = false;
      } else if (inCard) {
        entries.add(_VProp(name, group, value, params));
      }
    }
    return out;
  }

  static ({String name, String? group, Map<String, String> params})? _parseLeft(String left) {
    final segs = <String>[];
    final buf = StringBuffer();
    var quoted = false;
    for (var i = 0; i < left.length; i++) {
      final ch = left[i];
      if (ch == '"') {
        quoted = !quoted;
        buf.write(ch);
      } else if (ch == ';' && !quoted) {
        segs.add(buf.toString());
        buf.clear();
      } else if (ch == '\\' && i + 1 < left.length) {
        buf.write(ch);
        buf.write(left[++i]);
      } else {
        buf.write(ch);
      }
    }
    segs.add(buf.toString());
    if (segs.isEmpty) return null;
    final nameRaw = segs.first.trim();
    if (nameRaw.isEmpty) return null;
    final dot = nameRaw.indexOf('.');
    final group = dot > 0 ? nameRaw.substring(0, dot) : null;
    final name = (dot > 0 ? nameRaw.substring(dot + 1) : nameRaw).toUpperCase();
    final params = <String, String>{};
    for (final seg in segs.skip(1)) {
      final eq = seg.indexOf('=');
      if (eq <= 0) continue;
      final k = seg.substring(0, eq).trim().toUpperCase();
      var v = seg.substring(eq + 1).trim();
      if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
        v = v.substring(1, v.length - 1);
      }
      params[k] = _unescape(v);
    }
    return (name: name, group: group, params: params);
  }

  static Map<String, String> _extraParams(Map<String, String> params) => Map.fromEntries(
        params.entries.where((e) => e.key != 'TYPE' && e.key != 'LABEL'));

  static String fold(String input) {
    // 折叠长行：每行 <=75 octet（中文按 UTF-8 3 字节计）
    final out = StringBuffer();
    for (final line in input.replaceAll('\r\n', '\n').split('\n')) {
      if (line.isEmpty) {
        out.write('\r\n');
        continue;
      }
      var count = 0;
      var first = true;
      for (final rune in line.runes) {
        final ch = String.fromCharCode(rune);
        final bytes = rune < 128 ? 1 : (rune < 2048 ? 2 : 3);
        if (count + bytes > (first ? 75 : 74)) {
          out.write('\r\n ');
          count = 0;
          first = false;
        }
        out.write(ch);
        count += bytes;
      }
      out.write('\r\n');
    }
    return out.toString();
  }

  static List<String> _unfold(String source) {
    final acc = <String>[];
    for (final line in source.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n')) {
      if ((line.startsWith(' ') || line.startsWith('\t')) && acc.isNotEmpty) {
        acc[acc.length - 1] += line.substring(1);
      } else if (line.isNotEmpty) {
        acc.add(line);
      }
    }
    return acc;
  }

  static String _escape(String s) => s
      .replaceAll('\\', '\\\\')
      .replaceAll('\n', '\\n')
      .replaceAll(',', '\\,')
      .replaceAll(';', '\\;');

  static String _unescape(String s) {
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == '\\' && i + 1 < s.length) {
        final next = s[++i];
        if (next == 'n' || next == 'N') {
          buf.write('\n');
        } else {
          buf.write(next);
        }
      } else {
        buf.write(ch);
      }
    }
    return buf.toString();
  }

  static String _normType(String t) {
    final s = t.trim().toLowerCase();
    if (s == 'mobile' || s == 'cell') return 'cell';
    if (s == 'work' || s == 'home' || s == 'fax' || s == 'other' || s == 'pref') return s;
    if (s.contains('work')) return 'work';
    if (s.contains('home')) return 'home';
    if (s == 'telegram' || s == 'qq' || s == 'skype' || s == 'wechat' || s == 'whatsapp') return s;
    return s.isEmpty ? 'cell' : s;
  }

  static String? _typeFrom(Map<String, String> params, {String? fallback = 'cell'}) {
    final raw = params['TYPE'];
    if (raw == null || raw.trim().isEmpty) return fallback;
    final tokens = raw.split(',').map((s) => s.trim().toLowerCase()).where((s) => s.isNotEmpty).toList();
    for (final k in const ['mobile', 'cell', 'work', 'home', 'fax', 'pref', 'other']) {
      if (tokens.contains(k)) return k == 'mobile' ? 'cell' : k;
    }
    return _normType(tokens.first);
  }

  static String _normalizeLabel(String label) {
    final l = label.trim();
    if (l.contains('Anniversary')) return '纪念日';
    if (l.contains('Other')) return '重要日期';
    if (l.contains(r'_$!<') && l.contains(r'>!$_')) return l.replaceAll(RegExp(r'_\$!<|>!\$_'), '');
    return l.isEmpty ? '纪念日' : l;
  }

  static String _utcStamp(DateTime d) {
    final u = d.toUtc();
    return '${u.year.toString().padLeft(4, '0')}'
        '${u.month.toString().padLeft(2, '0')}'
        '${u.day.toString().padLeft(2, '0')}T'
        '${u.hour.toString().padLeft(2, '0')}'
        '${u.minute.toString().padLeft(2, '0')}'
        '${u.second.toString().padLeft(2, '0')}Z';
  }

  static DateTime? _parseRev(String? raw) {
    if (raw == null) return null;
    final s = raw.trim();
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z?$').firstMatch(s);
    if (m == null) return null;
    return DateTime.utc(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!),
        int.parse(m.group(4)!), int.parse(m.group(5)!), int.parse(m.group(6)!));
  }
}
