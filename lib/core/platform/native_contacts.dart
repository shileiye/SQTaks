import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import '../models/contact.dart';

/// 系统通讯录中的联系人载荷（Android ContactsContract / iOS Contacts）。
class NativeContactPayload {
  final String id;
  final String displayName;
  final String givenName;
  final String middleName;
  final String familyName;
  final String nickname;
  final List<ContactValue> phones;
  final List<ContactValue> emails;
  final String company;
  /// 部门（Android Organization.DEPARTMENT）
  final String department;
  final String title;
  /// 地址 / 网址 / 社交工具 / 其它本机联系人动态字段
  final List<ContactField> extraFields;
  final String avatar;
  final String note;
  final ContactDate? birthday;
  final int? updatedAt;

  const NativeContactPayload({
    required this.id,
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
    this.extraFields = const [],
    this.avatar = '',
    this.note = '',
    this.birthday,
    this.updatedAt,
  });

  factory NativeContactPayload.fromMap(Map<Object?, Object?> raw) {
    List<ContactValue> values(Object? v, String defaultType) {
      if (v is! List) return const [];
      return v
          .whereType<Map>()
          .map((e) => ContactValue(
                e['value']?.toString() ?? '',
                type: e['type']?.toString() ?? defaultType,
                label: e['label']?.toString(),
              ))
          .where((e) => e.value.trim().isNotEmpty)
          .toList();
    }

    final birthdayRaw = raw['birthday']?.toString();
    final extra = <ContactField>[];
    if (raw['extraFields'] is List) {
      for (final item in raw['extraFields'] as List) {
        if (item is! Map) continue;
        final key = ContactField.normalizeKey(item['key']?.toString() ?? '');
        if (key.isEmpty) continue;
        final comps = (item['components'] as List?)
            ?.map((e) => e?.toString() ?? '')
            .toList();
        extra.add(ContactField(
          key: key,
          value: item['value']?.toString() ?? '',
          components: comps,
          type: item['type']?.toString(),
          label: item['label']?.toString(),
        ));
      }
    }
    return NativeContactPayload(
      id: raw['id']?.toString() ?? '',
      displayName: raw['displayName']?.toString() ?? '',
      givenName: raw['givenName']?.toString() ?? '',
      middleName: raw['middleName']?.toString() ?? '',
      familyName: raw['familyName']?.toString() ?? '',
      nickname: raw['nickname']?.toString() ?? '',
      phones: values(raw['phones'], 'cell'),
      emails: values(raw['emails'], 'home'),
      company: raw['company']?.toString() ?? '',
      department: raw['department']?.toString() ?? '',
      title: raw['title']?.toString() ?? '',
      extraFields: extra,
      avatar: raw['avatar']?.toString() ?? '',
      note: raw['note']?.toString() ?? '',
      birthday: ContactDate.parseVCard(birthdayRaw),
      updatedAt: (raw['updatedAt'] as num?)?.toInt(),
    );
  }

  /// 转为联系人实体（用于综合特征匹配/比较）。
  Contact toContact() => Contact(
        uid: 'native_$id',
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
        extraFields: extraFields,
        createdAt: DateTime.now().toUtc(),
        updatedAt: updatedAt == null
            ? DateTime.now().toUtc()
            : DateTime.fromMillisecondsSinceEpoch(updatedAt!, isUtc: true),
      );
}

/// 系统通讯录桥接接口，便于单元测试注入。
abstract class ContactsBridge {
  bool get isSupported;
  Future<bool> requestPermission();
  Future<List<NativeContactPayload>> fetchContacts();
  Future<String?> upsertContact(Contact contact);
}

/// 通过既有 MethodChannel `com.magicschedule/native_calendar` 访问系统通讯录。
class NativeContactsBridge implements ContactsBridge {
  NativeContactsBridge._();
  static final NativeContactsBridge instance = NativeContactsBridge._();
  static const _channel = MethodChannel('com.magicschedule/native_calendar');

  @override
  bool get isSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  Future<bool> requestPermission() async {
    if (!isSupported) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('requestContactsPermission');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<NativeContactPayload>> fetchContacts() async {
    if (!isSupported) return const [];
    try {
      final raw = await _channel.invokeListMethod<Map<Object?, Object?>>('fetchContacts');
      if (raw == null) return const [];
      return raw.map(NativeContactPayload.fromMap).toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<String?> upsertContact(Contact contact) async {
    if (!isSupported) return null;
    try {
      final id = await _channel.invokeMethod<String>('upsertContact', {
        'nativeId': contact.nativeId,
        'displayName': contact.displayName,
        'givenName': contact.givenName,
        'middleName': contact.middleName,
        'familyName': contact.familyName,
        'nickname': contact.nickname,
        'phones': [
          for (final p in contact.phones)
            {
              'value': p.value,
              'type': p.type,
              if (p.label != null && p.label!.isNotEmpty) 'label': p.label,
            },
        ],
        'emails': [
          for (final e in contact.emails)
            {
              'value': e.value,
              'type': e.type,
              if (e.label != null && e.label!.isNotEmpty) 'label': e.label,
            },
        ],
        'company': contact.company,
        'department': contact.department,
        'title': contact.title,
        'avatar': contact.avatar,
        'extraFields': [
          for (final f in contact.extraFields)
            {
              'key': f.key,
              'value': f.rawValue,
              if (f.components != null) 'components': f.components,
              if (f.type != null && f.type!.isNotEmpty) 'type': f.type,
              if (f.label != null && f.label!.isNotEmpty) 'label': f.label,
            },
        ],
        'note': contact.note,
        'birthday': contact.birthday?.toVCard4Date(),
      });
      return (id == null || id.isEmpty) ? null : id;
    } catch (_) {
      return null;
    }
  }
}
