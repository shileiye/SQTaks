import 'dart:convert';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import 'contact_field.dart';

export 'contact_field.dart';

const _uuid = Uuid();

/// 联系人日期（公历）：年可选（生日/纪念日常见「只记月日」）。
/// 闰日 2 月 29 日在平年按 3 月 1 日发生（与 Dart DateTime 归一化一致，并在 UI 说明）。
class ContactDate {
  final int? year;
  final int month;
  final int day;

  const ContactDate({this.year, required this.month, required this.day});

  bool get hasYear => year != null;

  bool get isValid {
    if (month < 1 || month > 12 || day < 1 || day > 31) return false;
    final probe = DateTime(year ?? 2000, month, day);
    return probe.month == month && probe.day == day;
  }

  static bool isLeap(int y) => (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;

  /// 下一个发生日期（从 [from] 的本地日期起算，含当天）。
  DateTime nextOccurrence(DateTime from) {
    final today = DateTime(from.year, from.month, from.day);
    for (var offset = 0; offset < 5; offset++) {
      final y = today.year + offset;
      var candidate = DateTime(y, month, day);
      if (month == 2 && day == 29) {
        // 平年 2 月 29 日归一化到 3 月 1 日（DateTime 自动处理）
        candidate = DateTime(y, 2, 29);
      }
      if (!candidate.isBefore(today)) return candidate;
    }
    return DateTime(today.year + 1, month, day);
  }

  /// 生成某一年（本地）的全天日期锚点，用于写入日程。
  DateTime occurrenceIn(int y) => DateTime(y, month, day);

  String format({bool withWeekday = false}) {
    final base = '${year != null ? '$year年' : ''}$month月$day日';
    if (!withWeekday) return base;
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    final d = DateTime(year ?? 2000, month, day);
    return '$base 周${names[d.weekday - 1]}';
  }

  String toVCard3Date() =>
      (year ?? 1604).toString().padLeft(4, '0') +
      month.toString().padLeft(2, '0') +
      day.toString().padLeft(2, '0');

  String toVCard4Date() => year == null
      ? '--${month.toString().padLeft(2, '0')}${day.toString().padLeft(2, '0')}'
      : toVCard3Date();

  Map<String, Object?> toJson() => {'y': year, 'm': month, 'd': day};

  factory ContactDate.fromJson(Map<String, dynamic> j) => ContactDate(
        year: (j['y'] as num?)?.toInt(),
        month: (j['m'] as num).toInt(),
        day: (j['d'] as num).toInt(),
      );

  static ContactDate? parseVCard(String? raw) {
    if (raw == null) return null;
    var s = raw.trim();
    if (s.isEmpty) return null;
    final idx = s.indexOf('T');
    if (idx > 0) s = s.substring(0, idx);
    if (s.startsWith('--')) {
      final body = s.substring(2).replaceAll('-', '');
      if (body.length != 4) return null;
      final m = int.tryParse(body.substring(0, 2));
      final d = int.tryParse(body.substring(2, 4));
      if (m == null || d == null) return null;
      final r = ContactDate(month: m, day: d);
      return r.isValid ? r : null;
    }
    s = s.replaceAll('-', '');
    if (s.length == 8) {
      final y = int.tryParse(s.substring(0, 4));
      final m = int.tryParse(s.substring(4, 6));
      final d = int.tryParse(s.substring(6, 8));
      if (y == null || m == null || d == null) return null;
      final r = ContactDate(year: y == 1604 ? null : y, month: m, day: d);
      return r.isValid ? r : null;
    }
    return null;
  }

  static ContactDate? fromIso(String? iso) {
    if (iso == null || iso.isEmpty) return null;
    final parts = iso.split('-');
    if (parts.length != 3) return null;
    final r = ContactDate(
      year: int.tryParse(parts[0]),
      month: int.tryParse(parts[1]) ?? 0,
      day: int.tryParse(parts[2]) ?? 0,
    );
    return r.isValid ? r : null;
  }

  String toIso() => '${year?.toString().padLeft(4, '0') ?? ''}-'
      '${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';

  @override
  bool operator ==(Object other) =>
      other is ContactDate && other.year == year && other.month == month && other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() => format();
}

class ContactValue {
  final String value;
  final String type;
  /// 可选自定义标签（Apple/Synology itemN.X-ABLabel / vCard 4.0 LABEL 参数）
  final String? label;
  /// 可选保留参数（避免未知 TYPE/PREF 等在往返中丢失）
  final Map<String, String> params;
  const ContactValue(
    this.value, {
    this.type = 'cell',
    this.label,
    this.params = const {},
  });

  Map<String, Object?> toJson() => {
        'v': value,
        't': type,
        if (label != null && label!.isNotEmpty) 'l': label,
        if (params.isNotEmpty) 'p': params,
      };
  factory ContactValue.fromJson(Map<String, dynamic> j) => ContactValue(
        j['v'] as String? ?? '',
        type: j['t'] as String? ?? 'cell',
        label: j['l'] as String?,
        params: (j['p'] as Map?)?.map((k, v) => MapEntry(k.toString(), v.toString())) ?? const {},
      );
}

class ContactEvent {
  final String label;
  final ContactDate date;
  const ContactEvent({required this.label, required this.date});

  Map<String, Object?> toJson() => {'label': label, 'date': date.toJson()};
  factory ContactEvent.fromJson(Map<String, dynamic> j) => ContactEvent(
        label: j['label'] as String? ?? '纪念日',
        date: ContactDate.fromJson(Map<String, dynamic>.from(j['date'] as Map)),
      );
}

/// 联系人实体：与 vCard 3.0 双向映射；SQLite contacts 表持久化。
/// syncBirthday / syncEvents 为「是否将该联系人的生日/事件同步到日程」开关。
class Contact {
  final int? id;
  final String uid;
  final String displayName;
  final String givenName;
  /// 中间名（vCard N 的第 3 段 / Android StructuredName.MIDDLE_NAME）
  final String middleName;
  final String familyName;
  final String nickname;
  final List<ContactValue> phones;
  final List<ContactValue> emails;
  final String company;
  /// 部门（ORG 第 2 段起，支持 ';' 分隔的多级部门）
  final String department;
  final String title;
  /// 头像：data:image/...;base64,... 或 http(s) URL（同步自 CardDAV PHOTO / 系统通讯录）
  final String avatar;
  final String note;
  final ContactDate? birthday;
  final List<ContactEvent> events;
  /// 动态字段：地址（ADR）、网址（URL）、社交工具（IMPP / X-SKYPE 等）以及一切未知扩展。
  final List<ContactField> extraFields;
  final bool syncBirthday;
  final bool syncEvents;
  final int version;
  final bool deleted;
  final String? nativeId;
  final String? nativeSyncHash;
  /// v0.3.3：系统通讯录（其他账号）缓存的来源 raw contact ID 与账号标识；
  /// 有值即表示该联系人是系统账号缓存，不镜像到「神奇通讯录」、不同步到远程 CardDAV。
  final String? nativeRawId;
  final String? nativeAccountName;
  final String? nativeAccountType;
  /// 所属通讯录（本地 / 系统 / CardDAV 地址簿）ID 列表；同一联系人可归属多个通讯录。
  final List<String> bookIds;
  final DateTime createdAt;
  final DateTime updatedAt;

  const Contact({
    this.id,
    required this.uid,
    required this.displayName,
    this.givenName = '',
    this.middleName = '',
    this.familyName = '',
    this.nickname = '',
    this.phones = const [],
    this.emails = const [],
    this.company = '',
    this.department = '',
    this.title = '',
    this.avatar = '',
    this.note = '',
    this.birthday,
    this.events = const [],
    this.extraFields = const [],
    this.syncBirthday = true,
    this.syncEvents = true,
    this.version = 1,
    this.deleted = false,
    this.nativeId,
    this.nativeSyncHash,
    this.nativeRawId,
    this.nativeAccountName,
    this.nativeAccountType,
    this.bookIds = const [],
    required this.createdAt,
    required this.updatedAt,
  });

  factory Contact.create({
    required String displayName,
    String givenName = '',
    String middleName = '',
    String familyName = '',
    String nickname = '',
    List<ContactValue> phones = const [],
    List<ContactValue> emails = const [],
    String company = '',
    String department = '',
    String title = '',
    String avatar = '',
    String note = '',
    ContactDate? birthday,
    List<ContactEvent> events = const [],
    List<ContactField> extraFields = const [],
    bool syncBirthday = true,
    bool syncEvents = true,
  }) {
    final now = DateTime.now().toUtc();
    return Contact(
      uid: _uuid.v4(),
      displayName: displayName,
      givenName: givenName,
      middleName: middleName,
      familyName: familyName,
      nickname: nickname,
      phones: phones,
      emails: emails,
      company: company,
      department: department,
      title: title,
      avatar: avatar,
      note: note,
      birthday: birthday,
      events: events,
      extraFields: extraFields,
      syncBirthday: syncBirthday,
      syncEvents: syncEvents,
      createdAt: now,
      updatedAt: now,
    );
  }

  String get initials {
    final s = displayName.trim();
    if (s.isEmpty) return '?';
    return s.charactersFirst(2);
  }

  /// 是否为系统通讯录（其他账号）同步缓存联系人。
  bool get isSystemCached => nativeRawId != null && nativeRawId!.isNotEmpty;

  String get primaryPhone => phones.isEmpty ? '' : phones.first.value;

  /// 按生日计算周岁；生日为空、非法、无年份或晚于当前日期时返回 null（界面不显示年龄）。
  int? ageAt(DateTime now) {
    final b = birthday;
    if (b == null || !b.isValid || b.year == null) return null;
    final birth = DateTime(b.year!, b.month, b.day);
    final today = DateTime(now.year, now.month, now.day);
    if (birth.isAfter(today)) return null;
    var age = now.year - b.year!;
    if (now.month < b.month || (now.month == b.month && now.day < b.day)) age--;
    return age < 0 ? null : age;
  }
  String get primaryEmail => emails.isEmpty ? '' : emails.first.value;

  List<ContactField> fieldsOf(String category) =>
      extraFields.where((f) => f.category == category).toList();
  List<ContactField> get addresses => fieldsOf('address');
  List<ContactField> get urls => fieldsOf('url');
  List<ContactField> get socials => fieldsOf('social');
  List<ContactField> get customFields => fieldsOf('other');

  Contact copyWith({
    int? id,
    String? uid,
    String? displayName,
    String? givenName,
    String? middleName,
    String? familyName,
    String? nickname,
    List<ContactValue>? phones,
    List<ContactValue>? emails,
    String? company,
    String? department,
    String? title,
    String? avatar,
    String? note,
    ContactDate? birthday,
    bool clearBirthday = false,
    List<ContactEvent>? events,
    List<ContactField>? extraFields,
    bool? syncBirthday,
    bool? syncEvents,
    int? version,
    bool? deleted,
    String? nativeId,
    bool clearNativeId = false,
    String? nativeSyncHash,
    bool clearNativeSyncHash = false,
    String? nativeRawId,
    bool clearNativeRawId = false,
    String? nativeAccountName,
    bool clearNativeAccountName = false,
    String? nativeAccountType,
    bool clearNativeAccountType = false,
    List<String>? bookIds,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Contact(
      id: id ?? this.id,
      uid: uid ?? this.uid,
      displayName: displayName ?? this.displayName,
      givenName: givenName ?? this.givenName,
      middleName: middleName ?? this.middleName,
      familyName: familyName ?? this.familyName,
      nickname: nickname ?? this.nickname,
      phones: phones ?? this.phones,
      emails: emails ?? this.emails,
      company: company ?? this.company,
      department: department ?? this.department,
      title: title ?? this.title,
      avatar: avatar ?? this.avatar,
      note: note ?? this.note,
      birthday: clearBirthday ? null : (birthday ?? this.birthday),
      events: events ?? this.events,
      extraFields: extraFields ?? this.extraFields,
      syncBirthday: syncBirthday ?? this.syncBirthday,
      syncEvents: syncEvents ?? this.syncEvents,
      version: version ?? this.version,
      deleted: deleted ?? this.deleted,
      nativeId: clearNativeId ? null : (nativeId ?? this.nativeId),
      nativeSyncHash: clearNativeSyncHash ? null : (nativeSyncHash ?? this.nativeSyncHash),
      nativeRawId: clearNativeRawId ? null : (nativeRawId ?? this.nativeRawId),
      nativeAccountName:
          clearNativeAccountName ? null : (nativeAccountName ?? this.nativeAccountName),
      nativeAccountType:
          clearNativeAccountType ? null : (nativeAccountType ?? this.nativeAccountType),
      bookIds: bookIds ?? this.bookIds,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'uid': uid,
        'display_name': displayName,
        'given_name': givenName,
        'middle_name': middleName,
        'family_name': familyName,
        'nickname': nickname,
        'phones': jsonEncode(phones.map((e) => e.toJson()).toList()),
        'emails': jsonEncode(emails.map((e) => e.toJson()).toList()),
        'company': company,
        'department': department,
        'title': title,
        'avatar': avatar,
        'note': note,
        'birthday': birthday == null ? null : jsonEncode(birthday!.toJson()),
        'events': jsonEncode(events.map((e) => e.toJson()).toList()),
        'extra_fields': ContactField.encodeList(extraFields),
        'sync_birthday': syncBirthday ? 1 : 0,
        'sync_events': syncEvents ? 1 : 0,
        'version': version,
        'deleted': deleted ? 1 : 0,
        'native_id': nativeId,
        'native_sync_hash': nativeSyncHash,
        'native_raw_id': nativeRawId,
        'native_account_name': nativeAccountName,
        'native_account_type': nativeAccountType,
        'created_at': createdAt.millisecondsSinceEpoch,
        'updated_at': updatedAt.millisecondsSinceEpoch,
      };

  factory Contact.fromMap(Map<String, Object?> m, {List<String> bookIds = const []}) {
    List<T> decodeList<T>(Object? raw, T Function(Map<String, dynamic>) f) {
      if (raw is! String || raw.isEmpty) return const [];
      try {
        return (jsonDecode(raw) as List).whereType<Map>().map((e) => f(Map<String, dynamic>.from(e))).toList();
      } catch (_) {
        return const [];
      }
    }

    DateTime ms(Object? v) =>
        v == null ? DateTime.now().toUtc() : DateTime.fromMillisecondsSinceEpoch(v as int, isUtc: true);
    ContactDate? birthday;
    final rawBirthday = m['birthday'];
    if (rawBirthday is String && rawBirthday.isNotEmpty) {
      try {
        birthday = ContactDate.fromJson(Map<String, dynamic>.from(jsonDecode(rawBirthday) as Map));
      } catch (_) {
        birthday = null;
      }
    }
    return Contact(
      id: m['id'] as int?,
      uid: m['uid'] as String,
      displayName: m['display_name'] as String? ?? '',
      givenName: m['given_name'] as String? ?? '',
      middleName: m['middle_name'] as String? ?? '',
      familyName: m['family_name'] as String? ?? '',
      nickname: m['nickname'] as String? ?? '',
      phones: decodeList(m['phones'], ContactValue.fromJson),
      emails: decodeList(m['emails'], ContactValue.fromJson),
      company: m['company'] as String? ?? '',
      department: m['department'] as String? ?? '',
      title: m['title'] as String? ?? '',
      avatar: m['avatar'] as String? ?? '',
      note: m['note'] as String? ?? '',
      birthday: birthday,
      events: decodeList(m['events'], ContactEvent.fromJson),
      extraFields: ContactField.decodeList(m['extra_fields']),
      syncBirthday: (m['sync_birthday'] as int? ?? 1) == 1,
      syncEvents: (m['sync_events'] as int? ?? 1) == 1,
      version: m['version'] as int? ?? 1,
      deleted: (m['deleted'] as int? ?? 0) == 1,
      nativeId: m['native_id'] as String?,
      nativeSyncHash: m['native_sync_hash'] as String?,
      nativeRawId: m['native_raw_id'] as String?,
      nativeAccountName: m['native_account_name'] as String?,
      nativeAccountType: m['native_account_type'] as String?,
      bookIds: bookIds,
      createdAt: ms(m['created_at']),
      updatedAt: ms(m['updated_at']),
    );
  }
}

extension on String {
  String charactersFirst(int n) {
    final list = runes.toList();
    return String.fromCharCodes(list.take(n));
  }
}

/// 解析头像 data URL 的 base64 字节；URL 或非法值返回 null。
Uint8List? decodeAvatarBytes(String avatar) {
  final s = avatar.trim();
  final m = RegExp(r'^data:[^;]+;base64,(.*)$', dotAll: true).firstMatch(s);
  if (m == null) return null;
  try {
    return base64Decode(m.group(1)!.replaceAll(RegExp(r'\s+'), ''));
  } catch (_) {
    return null;
  }
}

final _cjkNamePart = RegExp(r'^[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF·•]+$');

/// 根据姓氏 / 中间名 / 名字拼出全名：中文姓名不加空格，英文或其他语言保留空格。
String composeContactFullName(String family, String middle, String given) {
  final parts = [family.trim(), middle.trim(), given.trim()]
      .where((s) => s.isNotEmpty)
      .toList();
  if (parts.isEmpty) return '';
  if (parts.every(_cjkNamePart.hasMatch)) return parts.join('');
  return parts.join(' ');
}

final _cjkDisplayName = RegExp(r'^[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF·•\s]+$');

/// 中文全名展示/保存时去除空格，英文或其他语言保留原有空格。
String displayContactName(String name) {
  final s = name.trim();
  if (s.isEmpty || !_cjkDisplayName.hasMatch(s)) return s;
  return s.replaceAll(RegExp(r'\s+'), '');
}
