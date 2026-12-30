import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/schedule_item.dart';
import '../platform/system_account.dart';
import '../utils/date_utils.dart';
import 'dedupe.dart';

/// v0.3.8：日程/任务中继的确定性投影与内容指纹。
///
/// 应用内 SQLite 只是缓存中继：系统日历（Android「神奇日程」账号 / 桌面原生日历）与
/// 远程 CalDAV / WebDAV 是两端真相源，本类集中「缓存条目 ↔ 系统日历事件」的
/// 投影规则（VTODO 任务映射为系统日历事件）与内容哈希，供系统账号同步与桌面原生日历
/// 同步共用，保证同一份内容在三端得到同一个哈希，避免自写回声被误判为「对端修改」。
const String kCalendarTaskProjectionPrefix = 'sqtaks_task_';
const String kCalendarTaskMarker = '[SQTaks任务]';

class CalendarRelayCodec {
  CalendarRelayCodec._();

  static String projectedUid(String uid) =>
      uid.startsWith(kCalendarTaskProjectionPrefix) ? uid : '$kCalendarTaskProjectionPrefix$uid';

  /// 镜像到系统日历时使用的 UID：仅 VTODO 任务加投影前缀，普通日程保持原 UID。
  static String mirroredUid(ScheduleItem i) =>
      i.kind == ItemKind.task ? projectedUid(i.uid) : i.uid;

  static String cacheUid(String uid) => uid.startsWith(kCalendarTaskProjectionPrefix)
      ? uid.substring(kCalendarTaskProjectionPrefix.length)
      : uid;

  static bool isTaskProjectionUid(String uid) => uid.startsWith(kCalendarTaskProjectionPrefix);

  static String taskDescription(ScheduleItem i) =>
      '$kCalendarTaskMarker uid=${i.uid};status=${i.status.value};priority=${i.priority}\n${i.description}';

  static String stripTaskDescription(String desc) {
    if (!desc.startsWith(kCalendarTaskMarker)) return desc;
    final idx = desc.indexOf('\n');
    return idx < 0 ? '' : desc.substring(idx + 1);
  }

  /// 从任务投影描述首行解析状态与优先级（系统侧编辑过元数据时以系统侧为准）。
  static ({ItemStatus? status, int? priority}) parseTaskMeta(String desc) {
    if (!desc.startsWith(kCalendarTaskMarker)) return (status: null, priority: null);
    final idx = desc.indexOf('\n');
    final head = idx < 0 ? desc : desc.substring(0, idx);
    ItemStatus? status;
    int? priority;
    for (final part in head.split(';')) {
      final p = part.trim();
      if (p.startsWith('status=')) {
        final raw = p.substring('status='.length).trim();
        if (raw == 'todo' || raw == 'in_progress' || raw == 'done' || raw == 'cancelled') {
          status = ItemStatusX.from(raw);
        }
      } else if (p.startsWith('priority=')) {
        priority = int.tryParse(p.substring('priority='.length).trim());
      }
    }
    return (status: status, priority: priority);
  }

  static bool isLocalEventToMirror(ScheduleItem i, Set<String> disabledCalendarIds) {
    if (i.kind != ItemKind.event && i.kind != ItemKind.task) return false;
    if (i.deleted) return false;
    if (i.uid.startsWith(kNativeImportUidPrefix) || i.uid.startsWith(kCalendarTaskProjectionPrefix)) {
      return false;
    }
    if (i.calendarId == kNativeImportCalendarId) return false;
    // 已禁用同步的分类不镜像到系统日历（系统侧多余事件由全量对账推送移除）
    if (disabledCalendarIds.contains(i.calendarId)) return false;
    if (i.kind == ItemKind.task) {
      return (i.startAt ?? i.effectiveStart ?? i.dueAt) != null;
    }
    return (i.startAt ?? i.effectiveStart) != null;
  }

  static Map<String, Object?> eventPayload(ScheduleItem i) {
    final isTask = i.kind == ItemKind.task;
    final uid = mirroredUid(i);
    final title = isTask ? '【任务】${i.title}' : i.title;
    final description = isTask ? taskDescription(i) : i.description;
    final allDay = i.allDay;
    final effectiveStart = isTask
        ? (i.startAt ?? i.effectiveStart ?? i.dueAt)
        : (i.startAt ?? i.effectiveStart);
    int? s;
    int? e;
    if (allDay) {
      final sd = DateUtilsX.allDayDate(effectiveStart!);
      s = DateTime.utc(sd.year, sd.month, sd.day).millisecondsSinceEpoch;
      final ed = DateUtilsX.allDayEndExclusive(i);
      e = DateTime.utc(ed.year, ed.month, ed.day).millisecondsSinceEpoch;
    } else {
      final st = effectiveStart!.toUtc();
      s = st.millisecondsSinceEpoch;
      final rawEnd = i.endAt?.toUtc().millisecondsSinceEpoch;
      e = (rawEnd == null || rawEnd <= s) ? s + 3600000 : rawEnd;
    }
    final rrule = i.rrule ?? '';
    return {
      'uid': uid,
      'title': title,
      'description': description,
      'location': i.location,
      'startMs': s,
      'endMs': e,
      'allDay': allDay,
      'rrule': rrule,
      'hash': eventHash(
        title: title,
        description: description,
        location: i.location,
        startMs: s,
        endMs: e,
        allDay: allDay,
        rrule: rrule,
      ),
    };
  }

  static String itemHash(ScheduleItem i) => eventPayload(i)['hash'] as String;

  /// 桌面原生日历（Windows WinRT）不支持全天标记与 RRULE，比对哈希时忽略这两项，
  /// 避免本地全天/重复日程被系统读回后误判为「系统侧修改」而反复覆盖。
  static String desktopItemHash(ScheduleItem i) {
    final p = eventPayload(i);
    return eventHash(
      title: p['title'] as String,
      description: p['description'] as String,
      location: p['location'] as String,
      startMs: p['startMs'] as int,
      endMs: p['endMs'] as int,
      allDay: p['allDay'] as bool,
      rrule: p['rrule'] as String,
      includeAllDay: false,
      includeRRule: false,
    );
  }

  static String canonicalRRule(String rrule) {
    final parts = rrule.trim().toUpperCase().split(';').where((s) => s.isNotEmpty).toList()
      ..sort();
    return parts.join(';');
  }

  /// 内容哈希（与系统日历读回的行做逐字段比对）。
  /// [includeAllDay]/[includeRRule] 供不支持全天与重复规则的桌面原生日历忽略这两项。
  static String eventHash({
    required String title,
    required String description,
    required String location,
    required int startMs,
    required int endMs,
    required bool allDay,
    required String rrule,
    bool includeAllDay = true,
    bool includeRRule = true,
  }) {
    final raw = [
      normalizeTitle(title),
      description.trim(),
      location.trim(),
      startMs.toString(),
      endMs.toString(),
      includeAllDay ? (allDay ? '1' : '0') : '',
      includeRRule ? canonicalRRule(rrule) : '',
    ].join('|');
    return sha256.convert(utf8.encode(raw)).toString();
  }

  static String eventRowHash(
    SystemEventRow r,
    String uid, {
    bool includeAllDay = true,
    bool includeRRule = true,
  }) {
    final start = r.startMs ?? 0;
    final rawEnd = r.endMs;
    final end = (rawEnd != null && rawEnd > start)
        ? rawEnd
        : start + (r.allDay ? 86400000 : 3600000);
    return eventHash(
      title: r.title,
      description: r.description,
      location: r.location,
      startMs: start,
      endMs: end,
      allDay: r.allDay,
      rrule: r.rrule,
      includeAllDay: includeAllDay,
      includeRRule: includeRRule,
    );
  }

  static ScheduleItem itemFromRow(
    SystemEventRow r, {
    required String uid,
    required String calendarId,
    ItemKind kind = ItemKind.event,
    ItemStatus? status,
    int? priority,
    DateTime? createdAt,
    List<int> alarmMinutes = const [15],
  }) {
    final now = DateTime.now().toUtc();
    final startMs = r.startMs ?? 0;
    final rawEnd = r.endMs;
    final endMs = (rawEnd != null && rawEnd > startMs)
        ? rawEnd
        : startMs + (r.allDay ? 86400000 : 3600000);
    final isTask = kind == ItemKind.task;
    var title = r.title.trim().isEmpty ? '未命名日程' : r.title.trim();
    if (isTask && title.startsWith('【任务】')) title = title.substring(4).trim();
    final parsed = isTask ? parseTaskMeta(r.description) : (status: null, priority: null);
    return ScheduleItem(
      uid: uid,
      kind: kind,
      title: title,
      description: isTask ? stripTaskDescription(r.description) : r.description,
      location: r.location,
      calendarId: calendarId,
      startAt: DateTime.fromMillisecondsSinceEpoch(startMs, isUtc: true),
      endAt: DateTime.fromMillisecondsSinceEpoch(endMs, isUtc: true),
      dueAt: isTask ? DateTime.fromMillisecondsSinceEpoch(endMs, isUtc: true) : null,
      allDay: r.allDay,
      status: isTask ? (parsed.status ?? status ?? ItemStatus.todo) : (status ?? ItemStatus.todo),
      priority: isTask ? (parsed.priority ?? priority ?? 0) : (priority ?? 0),
      rrule: r.rrule.trim().isEmpty ? null : r.rrule.trim(),
      createdAt: createdAt ?? now,
      updatedAt: now,
      alarmMinutes: alarmMinutes,
    );
  }
}
