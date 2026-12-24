import '../models/contact.dart';

/// vCard 3.0 / 4.0 编解码：面向群晖 Contacts（CardDAV）与通用 CardDAV 服务端。
/// - 写出采用 vCard 3.0（Synology Contacts 仅支持 3.0）；读取同时兼容 4.0。
/// - 生日用 BDAY；无年份生日按 Apple/Synology 约定写 1604 年 + X-APPLE-OMIT-YEAR=1604。
/// - 事件/纪念日按 Apple/Synology 的 itemN.X-ABDATE + itemN.X-ABLabel 扩展写出，
///   读取兼容 4.0 的 ANNIVERSARY 与 X-ANNIVERSARY。
class VCardCodec {
  static String encode(Contact c, {DateTime? rev}) {
    final buf = StringBuffer()
      ..writeln('BEGIN:VCARD')
      ..writeln('VERSION:3.0')
      ..writeln('UID:${_escape(c.uid)}')
      ..writeln('FN:${_escape(c.displayName)}')
      ..writeln(
          'N:${_escape(c.familyName)};${_escape(c.givenName)};;;')
      ..writeln('REV:${_utcStamp(rev ?? c.updatedAt)}');
    if (c.nickname.isNotEmpty) buf.writeln('NICKNAME:${_escape(c.nickname)}');
    if (c.company.isNotEmpty) buf.writeln('ORG:${_escape(c.company)}');
    if (c.title.isNotEmpty) buf.writeln('TITLE:${_escape(c.title)}');
    for (final p in c.phones) {
      if (p.value.isEmpty) continue;
      buf.writeln('TEL;TYPE=${_normType(p.type)}:${_escape(p.value)}');
    }
    for (final e in c.emails) {
      if (e.value.isEmpty) continue;
      buf.writeln('EMAIL;TYPE=${_normType(e.type)}:${_escape(e.value)}');
    }
    if (c.address.isNotEmpty) {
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
    var idx = 1;
    for (final ev in c.events) {
      final label = ev.label.trim().isEmpty ? '纪念日' : ev.label.trim();
      buf
        ..writeln('item$idx.X-ABDATE:${ev.date.toVCard3Date()}')
        ..writeln('item$idx.X-ABLabel:${_escape(label)}');
      idx++;
    }
    buf.writeln('END:VCARD');
    return buf.toString();
  }

  /// 解析单个或多个 vCard，返回联系人列表（不含同步开关，调用方按本地开关合并）。
  static List<Contact> decodeAll(String source, {String? fallbackUid, DateTime? fallbackTime}) {
    final lines = _unfold(source);
    final out = <Contact>[];
    final props = <String, List<String>>{};
    final entries = <List<String>>[];
    DateTime? rev;
    var inCard = false;

    void flush() {
      if (!inCard) return;
      final fn = _first(props, 'FN') ?? _first(props, 'NICKNAME') ?? '';
      final n = _first(props, 'N') ?? '';
      var family = '', given = '';
      if (n.isNotEmpty) {
        final parts = n.split(';');
        if (parts.isNotEmpty) family = _unescape(parts[0]);
        if (parts.length > 1) given = _unescape(parts[1]);
      }
      final name = fn.isNotEmpty
          ? _unescape(fn)
          : [family, given].where((s) => s.isNotEmpty).join(' ');
      final uidRaw = _first(props, 'UID');
      final uid = (uidRaw == null || uidRaw.isEmpty) ? (fallbackUid ?? '') : _unescape(uidRaw);
      if (name.isEmpty && uid.isEmpty) return;
      final phones = <ContactValue>[];
      final emails = <ContactValue>[];
      for (final en in entries) {
        final raw = en[1];
        if (raw.trim().isEmpty) continue;
        if (en[0] == 'TEL') {
          phones.add(ContactValue(_unescape(raw), type: _typeFrom(en[2])));
        } else if (en[0] == 'EMAIL') {
          emails.add(ContactValue(_unescape(raw), type: _typeFrom(en[2])));
        }
      }
      String address = '';
      final adr = _first(props, 'ADR');
      if (adr != null && adr.isNotEmpty) {
        address = adr
            .split(';')
            .map(_unescape)
            .where((s) => s.trim().isNotEmpty)
            .join(' ');
      }
      final org = _first(props, 'ORG');
      ContactDate? birthday;
      final bdayRaw = _first(props, 'BDAY');
      if (bdayRaw != null) {
        birthday = ContactDate.parseVCard(bdayRaw);
      }
      final events = <ContactEvent>[];
      // Apple / Synology 扩展：itemN.X-ABDATE + itemN.X-ABLabel
      final abDates = <String, String>{};
      final abLabels = <String, String>{};
      props.forEach((key, values) {
        final dot = key.indexOf('.');
        if (dot <= 0) return;
        final prefix = key.substring(0, dot).toLowerCase();
        final prop = key.substring(dot + 1).toUpperCase();
        if (prop == 'X-ABDATE' && values.isNotEmpty) abDates[prefix] = values.first;
        if (prop == 'X-ABLABEL' && values.isNotEmpty) abLabels[prefix] = _unescape(values.first);
      });
      for (final entry in abDates.entries) {
        final date = ContactDate.parseVCard(entry.value);
        if (date == null) continue;
        final rawLabel = abLabels[entry.key] ?? '纪念日';
        events.add(ContactEvent(label: _normalizeLabel(rawLabel), date: date));
      }
      final anniv = _first(props, 'ANNIVERSARY') ?? _first(props, 'X-ANNIVERSARY');
      if (anniv != null) {
        final date = ContactDate.parseVCard(anniv);
        if (date != null && !events.any((e) => e.date == date)) {
          events.add(ContactEvent(label: '纪念日', date: date));
        }
      }
      final revRaw = _first(props, 'REV');
      rev = _parseRev(revRaw);
      final now = fallbackTime ?? DateTime.now().toUtc();
      out.add(Contact(
        uid: uid,
        displayName: name.isEmpty ? '未命名联系人' : name,
        givenName: given,
        familyName: family,
        nickname: _unescape(_first(props, 'NICKNAME') ?? ''),
        phones: phones,
        emails: emails,
        company: _unescape(org ?? ''),
        title: _unescape(_first(props, 'TITLE') ?? ''),
        address: address,
        note: _unescape(_first(props, 'NOTE') ?? ''),
        birthday: birthday,
        events: events,
        createdAt: rev ?? now,
        updatedAt: rev ?? now,
      ));
    }

    for (final raw in lines) {
      final idx = raw.indexOf(':');
      if (idx < 0) continue;
      final left = raw.substring(0, idx);
      final value = raw.substring(idx + 1);
      final segs = left.split(';');
      final name = segs.first.toUpperCase();
      final p = segs.skip(1).join(';');
      if (name == 'BEGIN' && value.toUpperCase() == 'VCARD') {
        inCard = true;
        props.clear();
        entries.clear();
        rev = null;
      } else if (name == 'END' && value.toUpperCase() == 'VCARD') {
        flush();
        inCard = false;
      } else if (inCard) {
        props.putIfAbsent(name, () => []).add(value);
        entries.add([name, value, p]);
        if (name == 'REV') rev = _parseRev(value);
      }
    }
    return out;
  }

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

  static String? _first(Map<String, List<String>> props, String key) {
    final list = props[key];
    return (list == null || list.isEmpty) ? null : list.first;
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
    if (s == 'work' || s == 'home' || s == 'fax' || s == 'other') return s;
    return 'home';
  }

  static String _typeFrom(String rawParams) {
    final m = RegExp(r'TYPE=([^;:]+)', caseSensitive: false).firstMatch(rawParams);
    if (m == null) return 'cell';
    final v = m.group(1)!.toLowerCase();
    if (v.contains('work')) return 'work';
    if (v.contains('home')) return 'home';
    if (v.contains('fax')) return 'fax';
    return 'cell';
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
