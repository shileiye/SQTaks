import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../models/schedule_item.dart';
import 'date_utils.dart';

/// RFC5545 iCalendar 序列化和解析：支持 VEVENT / VTODO / VALARM / RRULE / TZID。
/// 用于 WebDAV 文件同步与 CalDAV 资源读写。
class ICalCodec {
  static bool _tzLoaded = false;

  static String encodeCalendar(List<ScheduleItem> items, {String name = '神奇日程管理'}) {
    final buf = StringBuffer()
      ..writeln('BEGIN:VCALENDAR')
      ..writeln('VERSION:2.0')
      ..writeln('PRODID:-//MagicSchedule//v0.0.1//ZH')
      ..writeln('CALSCALE:GREGORIAN')
      ..writeln('X-WR-CALNAME:${_escape(name)}');
    for (final item in items) {
      buf.write(_encodeItem(item));
    }
    return (buf..writeln('END:VCALENDAR')).toString();
  }

  static String _encodeItem(ScheduleItem item) {
    final isEvent = item.kind == ItemKind.event;
    final buf = StringBuffer()
      ..writeln('BEGIN:${isEvent ? 'VEVENT' : 'VTODO'}')
      ..writeln('UID:${item.uid}')
      ..writeln('DTSTAMP:${_utcStamp(item.createdAt)}')
      ..writeln('LAST-MODIFIED:${_utcStamp(item.updatedAt)}')
      ..writeln('SUMMARY:${_escape(item.title)}')
      ..writeln('DESCRIPTION:${_escape(item.description)}');
    if (item.location.isNotEmpty) buf.writeln('LOCATION:${_escape(item.location)}');
    if (isEvent) {
      if (item.startAt != null) {
        buf.writeln(item.allDay
            ? 'DTSTART;VALUE=DATE:${_dateStamp(DateUtilsX.allDayDate(item.startAt!))}'
            : 'DTSTART:${_utcStamp(item.startAt!)}');
      }
      if (item.allDay && item.startAt != null) {
        // RFC5545：全天 DTEND 为排他日期；内部 endAt 同样采用排他语义
        buf.writeln('DTEND;VALUE=DATE:${_dateStamp(DateUtilsX.allDayEndExclusive(item))}');
      } else if (item.endAt != null) {
        buf.writeln('DTEND:${_utcStamp(item.endAt!)}');
      }
      buf.writeln('STATUS:${item.status == ItemStatus.cancelled ? 'CANCELLED' : 'CONFIRMED'}');
    } else {
      if (item.dueAt != null) buf.writeln('DUE:${_utcStamp(item.dueAt!)}');
      if (item.startAt != null) buf.writeln('DTSTART:${_utcStamp(item.startAt!)}');
      buf.writeln('STATUS:${item.status == ItemStatus.done ? 'COMPLETED' : 'NEEDS-ACTION'}');
      buf.writeln('PRIORITY:${_priorityToIcal(item.priority)}');
      if (item.status == ItemStatus.done) {
        buf.writeln('COMPLETED:${_utcStamp(item.updatedAt)}');
      }
    }
    if (item.rrule != null && item.rrule!.isNotEmpty) buf.writeln('RRULE:${item.rrule}');
    if (item.parentUid != null) buf.writeln('RELATED-TO:${item.parentUid}');
    for (final m in item.alarmMinutes) {
      buf
        ..writeln('BEGIN:VALARM')
        ..writeln('ACTION:DISPLAY')
        ..writeln('DESCRIPTION:${_escape(item.title)}')
        ..writeln('TRIGGER:-PT${m}M')
        ..writeln('END:VALARM');
    }
    return (buf..writeln('END:${isEvent ? 'VEVENT' : 'VTODO'}')).toString();
  }

  static List<ScheduleItem> decodeCalendar(String source, {String fallbackCalendar = 'local_work'}) {
    // 展开 RFC5545 折行（CRLF + 空格/TAB）
    final lines = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
        .split('\n')
        .fold<List<String>>([], (acc, line) {
      if ((line.startsWith(' ') || line.startsWith('\t')) && acc.isNotEmpty) {
        acc[acc.length - 1] += line.substring(1);
      } else if (line.isNotEmpty) {
        acc.add(line);
      }
      return acc;
    });
    final items = <ScheduleItem>[];
    String? component;
    final props = <String, String>{};
    final alarms = <int>[];
    void flush() {
      if (component != 'VEVENT' && component != 'VTODO') return;
      final uid = props['UID'];
      final summary = _unescape(props['SUMMARY'] ?? '未命名');
      if (uid == null || uid.isEmpty) return;
      final kind = component == 'VEVENT' ? ItemKind.event : ItemKind.task;
      final allDay = props['_allDay'] == '1';
      final start = _parseDate(props['DTSTART'], props['DTSTART_PARAMS']);
      final end = _parseDate(props['DTEND'], props['DTEND_PARAMS']);
      final due = _parseDate(props['DUE'], props['DUE_PARAMS']);
      final statusRaw = props['STATUS'] ?? '';
      final status = statusRaw == 'COMPLETED'
          ? ItemStatus.done
          : statusRaw == 'CANCELLED'
              ? ItemStatus.cancelled
              : ItemStatus.todo;
      final calId = kind == ItemKind.event ? fallbackCalendar : 'tasks_work';
      final now = DateTime.now().toUtc();
      items.add(ScheduleItem(
        uid: uid,
        kind: kind,
        title: summary,
        description: _unescape(props['DESCRIPTION'] ?? ''),
        location: _unescape(props['LOCATION'] ?? ''),
        calendarId: calId,
        startAt: start,
        endAt: end ?? (start != null && allDay ? start.add(const Duration(days: 1)) : null),
        dueAt: due,
        allDay: allDay,
        status: status,
        priority: _priorityFromIcal(props['PRIORITY']),
        rrule: props['RRULE'],
        parentUid: props['RELATED-TO'],
        createdAt: _parseDate(props['DTSTAMP'], props['DTSTAMP_PARAMS']) ?? now,
        updatedAt: _parseDate(props['LAST-MODIFIED'], props['LAST-MODIFIED_PARAMS']) ??
            _parseDate(props['DTSTAMP'], props['DTSTAMP_PARAMS']) ??
            now,
        alarmMinutes: alarms.isEmpty ? const [] : List.unmodifiable(alarms),
      ));
    }
    for (final line in lines) {
      final idx = line.indexOf(':');
      if (idx < 0) continue;
      final left = line.substring(0, idx);
      final value = line.substring(idx + 1);
      final name = left.split(';').first.toUpperCase();
      if (name == 'BEGIN') {
        if (value == 'VEVENT' || value == 'VTODO') {
          component = value;
          props.clear();
          alarms.clear();
        } else if (value == 'VALARM') {
          props['_inAlarm'] = '1';
        }
      } else if (name == 'END') {
        if (value == 'VALARM') props.remove('_inAlarm');
        if (value == component) {
          flush();
          component = null;
        }
      } else if (name == 'TRIGGER' && props.containsKey('_inAlarm')) {
        final m = RegExp(r'-PT(\d+)M').firstMatch(value);
        if (m != null) alarms.add(int.parse(m.group(1)!));
        final h = RegExp(r'-PT(\d+)H').firstMatch(value);
        if (h != null) alarms.add(int.parse(h.group(1)!) * 60);
      } else if (component != null && !props.containsKey('_inAlarm')) {
        if (name == 'DTSTART' && left.toUpperCase().contains('VALUE=DATE')) {
          props['_allDay'] = '1';
        }
        if (left.contains(';')) props['${name}_PARAMS'] = left;
        props[name] = value;
      }
    }
    return items;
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

  static String _dateStamp(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}';

  static DateTime? _parseDate(String? raw, [String? params]) {
    if (raw == null || raw.isEmpty) return null;
    final s = raw.trim();
    final dateOnly = RegExp(r'^(\d{4})(\d{2})(\d{2})$').firstMatch(s);
    if (dateOnly != null) {
      return DateTime.utc(
        int.parse(dateOnly.group(1)!), int.parse(dateOnly.group(2)!), int.parse(dateOnly.group(3)!));
    }
    final full = RegExp(r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z?$').firstMatch(s);
    if (full == null) return null;
    final year = int.parse(full.group(1)!);
    final month = int.parse(full.group(2)!);
    final day = int.parse(full.group(3)!);
    final hour = int.parse(full.group(4)!);
    final minute = int.parse(full.group(5)!);
    final second = int.parse(full.group(6)!);
    if (s.endsWith('Z')) {
      return DateTime.utc(year, month, day, hour, minute, second);
    }
    final tzidMatch = RegExp(r'TZID=([^;]+)', caseSensitive: false).firstMatch(params ?? '');
    if (tzidMatch != null) {
      final tzid = tzidMatch.group(1)!.replaceAll('"', '').trim();
      if (!_tzLoaded) {
        tzdata.initializeTimeZones();
        _tzLoaded = true;
      }
      try {
        final location = tz.getLocation(tzid);
        return tz.TZDateTime(location, year, month, day, hour, minute, second).toUtc();
      } catch (_) {
        // 未知 TZID 时按本地时区解释
      }
    }
    // 浮动时间（无 Z 且无 TZID）按本地时区解释并转为 UTC
    return DateTime(year, month, day, hour, minute, second).toUtc();
  }

  static String _escape(String s) => s.replaceAll('\\', '\\\\').replaceAll('\n', '\\n').replaceAll(',', '\\,').replaceAll(';', '\\;');
  static String _unescape(String s) => s.replaceAll('\\n', '\n').replaceAll('\\N', '\n')
      .replaceAll('\\,', ',').replaceAll('\\;', ';').replaceAll('\\\\', '\\');
  static int _priorityToIcal(int p) => switch (p) { 3 => 1, 2 => 5, 1 => 9, _ => 0 };
  static int _priorityFromIcal(String? raw) {
    final p = int.tryParse(raw ?? '0') ?? 0;
    if (p == 0) return 0;
    if (p <= 2) return 3;
    if (p <= 6) return 2;
    return 1;
  }
}
