import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/contact.dart';
import '../models/schedule_item.dart';

/// 日程/任务内容指纹（去重辅助值）：
/// sha256(kind | 归一化标题 | 开始或截止时间(UTC 分钟) | 截止时间(UTC 分钟) | allDay | rrule | 升序提醒分钟)
///
/// 说明：`uid` 仍是条目唯一身份；指纹只用于首次同步/跨客户端不同 UID 时的兜底判重，
/// 命中后按 `updatedAt` 保留最新内容。
String itemFingerprint(ScheduleItem item) {
  final startOrDue = item.startAt ?? item.dueAt;
  final startMin = startOrDue == null
      ? ''
      : (startOrDue.toUtc().millisecondsSinceEpoch ~/ 60000).toString();
  final dueMin = item.dueAt == null
      ? ''
      : (item.dueAt!.toUtc().millisecondsSinceEpoch ~/ 60000).toString();
  final alarms = [...item.alarmMinutes]..sort();
  final raw = [
    item.kind.value,
    normalizeTitle(item.title),
    startMin,
    dueMin,
    item.allDay ? '1' : '0',
    (item.rrule ?? '').trim().toUpperCase(),
    alarms.join(','),
  ].join('|');
  return sha256.convert(utf8.encode(raw)).toString();
}

String normalizeTitle(String s) =>
    s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// 联系人综合特征匹配：电话（仅数字且≥5位）相同、邮箱（小写）相同，
/// 或姓名相同且双方均没有电话/邮箱。姓名归一化会去除空白与常见标点。
String normalizePhone(String s) => s.replaceAll(RegExp(r'[^0-9]'), '');

String normalizeEmail(String s) => s.trim().toLowerCase();

String normalizeContactName(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[\s·•.,，。_\-()（）]'), '');

bool contactMatches(Contact a, Contact b) {
  if (a.uid == b.uid) return true;
  final phonesA = a.phones
      .map((p) => normalizePhone(p.value))
      .where((p) => p.length >= 5)
      .toSet();
  final phonesB = b.phones
      .map((p) => normalizePhone(p.value))
      .where((p) => p.length >= 5)
      .toSet();
  if (_phonesOverlap(phonesA, phonesB)) return true;
  final emailsA =
      a.emails.map((e) => normalizeEmail(e.value)).where((e) => e.isNotEmpty).toSet();
  final emailsB =
      b.emails.map((e) => normalizeEmail(e.value)).where((e) => e.isNotEmpty).toSet();
  if (emailsA.isNotEmpty && emailsB.isNotEmpty && emailsA.intersection(emailsB).isNotEmpty) {
    return true;
  }
  final nameA = normalizeContactName(a.displayName);
  final nameB = normalizeContactName(b.displayName);
  if (nameA.isNotEmpty &&
      nameA == nameB &&
      phonesA.isEmpty &&
      phonesB.isEmpty &&
      emailsA.isEmpty &&
      emailsB.isEmpty) {
    return true;
  }
  return false;
}

/// 两个联系人在同步字段上是否完全一致（不含同步开关与本地元数据）。
bool sameContactContent(Contact a, Contact b) {
  if (a.displayName != b.displayName) return false;
  if (a.givenName != b.givenName ||
      a.middleName != b.middleName ||
      a.familyName != b.familyName) {
    return false;
  }
  if (a.nickname != b.nickname) return false;
  if (a.company != b.company || a.department != b.department || a.title != b.title) return false;
  if (a.avatar != b.avatar || a.note != b.note) return false;
  if ((a.birthday?.toIso() ?? '') != (b.birthday?.toIso() ?? '')) return false;
  if (a.events.length != b.events.length) return false;
  for (var i = 0; i < a.events.length; i++) {
    if (a.events[i].label != b.events[i].label ||
        a.events[i].date.toIso() != b.events[i].date.toIso()) {
      return false;
    }
  }
  if (!_sameFields(a.extraFields, b.extraFields)) return false;
  return _sameValues(a.phones, b.phones) && _sameValues(a.emails, b.emails);
}

bool _sameValues(List<ContactValue> a, List<ContactValue> b) {
  final sa = a
      .where((e) => e.value.trim().isNotEmpty)
      .map((e) => '${e.type}|${e.value.trim()}|${e.label ?? ''}|${_paramsKey(e.params)}')
      .toSet();
  final sb = b
      .where((e) => e.value.trim().isNotEmpty)
      .map((e) => '${e.type}|${e.value.trim()}|${e.label ?? ''}|${_paramsKey(e.params)}')
      .toSet();
  return sa.length == sb.length && sa.containsAll(sb);
}

bool _sameFields(List<ContactField> a, List<ContactField> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].fingerprint != b[i].fingerprint) return false;
  }
  return true;
}

String _paramsKey(Map<String, String> params) {
  final entries = params.entries.map((e) => '${e.key}=${e.value}').toList()..sort();
  return entries.join('&');
}

bool _phonesOverlap(Set<String> a, Set<String> b) {
  for (final x in a) {
    for (final y in b) {
      if (x == y) return true;
      // 兼容国家码前缀（如 +86 138... 与 138...），过短号码不做包含匹配以免误判
      if (x.length >= 7 && y.length >= 7 && (x.endsWith(y) || y.endsWith(x))) return true;
    }
  }
  return false;
}
