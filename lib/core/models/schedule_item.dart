import 'package:uuid/uuid.dart';

enum ItemKind { event, task }
enum ItemStatus { todo, inProgress, done, cancelled }

const _uuid = Uuid();

extension ItemKindX on ItemKind {
  String get value => this == ItemKind.event ? 'event' : 'task';
  static ItemKind from(String v) => v == 'task' ? ItemKind.task : ItemKind.event;
}

extension ItemStatusX on ItemStatus {
  String get value => switch (this) {
        ItemStatus.todo => 'todo',
        ItemStatus.inProgress => 'in_progress',
        ItemStatus.done => 'done',
        ItemStatus.cancelled => 'cancelled',
      };
  static ItemStatus from(String v) => switch (v) {
        'in_progress' => ItemStatus.inProgress,
        'done' => ItemStatus.done,
        'cancelled' => ItemStatus.cancelled,
        _ => ItemStatus.todo,
      };
}

/// 日程与任务统一实体，SQLite items 表与 RFC5545 VEVENT/VTODO 共用字段。
class ScheduleItem {
  final int? id;
  final String uid;
  final ItemKind kind;
  final String title;
  final String description;
  final String location;
  final String calendarId;
  final DateTime? startAt;
  final DateTime? endAt;
  final DateTime? dueAt;
  final bool allDay;
  final ItemStatus status;
  final int priority; // 0 无 1 低 2 中 3 高
  final String? rrule;
  final String? parentUid;
  final int sortOrder;
  final String? colorHex;
  final int version;
  final bool deleted;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<int> alarmMinutes;

  const ScheduleItem({
    this.id,
    required this.uid,
    required this.kind,
    required this.title,
    this.description = '',
    this.location = '',
    required this.calendarId,
    this.startAt,
    this.endAt,
    this.dueAt,
    this.allDay = false,
    this.status = ItemStatus.todo,
    this.priority = 0,
    this.rrule,
    this.parentUid,
    this.sortOrder = 0,
    this.colorHex,
    this.version = 1,
    this.deleted = false,
    required this.createdAt,
    required this.updatedAt,
    this.alarmMinutes = const [15],
  });

  factory ScheduleItem.create({
    required ItemKind kind,
    required String title,
    required String calendarId,
    String description = '',
    String location = '',
    DateTime? startAt,
    DateTime? endAt,
    DateTime? dueAt,
    bool allDay = false,
    int priority = 0,
    String? rrule,
    String? parentUid,
    String? colorHex,
    List<int>? alarmMinutes,
  }) {
    final now = DateTime.now().toUtc();
    DateTime? start = startAt;
    DateTime? end = endAt;
    if (allDay && kind == ItemKind.event) {
      // 全天日程统一按「日历日期」存储：开始为当天 UTC 00:00，结束为排他次日 UTC 00:00
      DateTime? dateOf(DateTime? d) {
        if (d == null) return null;
        final utcMidnight = d.isUtc &&
            d.hour == 0 &&
            d.minute == 0 &&
            d.second == 0 &&
            d.millisecond == 0 &&
            d.microsecond == 0;
        if (utcMidnight) return DateTime(d.year, d.month, d.day);
        final l = d.toLocal();
        return DateTime(l.year, l.month, l.day);
      }

      final startDate = dateOf(startAt ?? dueAt);
      if (startDate != null) {
        final endDateRaw = dateOf(endAt);
        var endDate = endDateRaw ?? DateTime(startDate.year, startDate.month, startDate.day + 1);
        if (!endDate.isAfter(startDate)) {
          endDate = DateTime(startDate.year, startDate.month, startDate.day + 1);
        }
        start = DateTime.utc(startDate.year, startDate.month, startDate.day);
        end = DateTime.utc(endDate.year, endDate.month, endDate.day);
      }
    }
    return ScheduleItem(
      uid: _uuid.v4(),
      kind: kind,
      title: title,
      description: description,
      location: location,
      calendarId: calendarId,
      startAt: start?.toUtc(),
      endAt: end?.toUtc(),
      dueAt: dueAt?.toUtc(),
      allDay: allDay,
      priority: priority,
      rrule: rrule,
      parentUid: parentUid,
      colorHex: colorHex,
      createdAt: now,
      updatedAt: now,
      alarmMinutes: alarmMinutes ?? const [15],
    );
  }

  /// 统一用于日程块/任务行的排序时间点。
  DateTime? get effectiveStart => startAt ?? dueAt;

  bool get isTimed => !allDay && (startAt != null || dueAt != null);

  bool get isCompleted => status == ItemStatus.done;

  ScheduleItem copyWith({
    int? id,
    String? uid,
    ItemKind? kind,
    String? title,
    String? description,
    String? location,
    String? calendarId,
    DateTime? startAt,
    bool clearStartAt = false,
    DateTime? endAt,
    bool clearEndAt = false,
    DateTime? dueAt,
    bool clearDueAt = false,
    bool? allDay,
    ItemStatus? status,
    int? priority,
    String? rrule,
    bool clearRrule = false,
    String? parentUid,
    int? sortOrder,
    String? colorHex,
    int? version,
    bool? deleted,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<int>? alarmMinutes,
  }) {
    return ScheduleItem(
      id: id ?? this.id,
      uid: uid ?? this.uid,
      kind: kind ?? this.kind,
      title: title ?? this.title,
      description: description ?? this.description,
      location: location ?? this.location,
      calendarId: calendarId ?? this.calendarId,
      startAt: clearStartAt ? null : (startAt ?? this.startAt),
      endAt: clearEndAt ? null : (endAt ?? this.endAt),
      dueAt: clearDueAt ? null : (dueAt ?? this.dueAt),
      allDay: allDay ?? this.allDay,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      rrule: clearRrule ? null : (rrule ?? this.rrule),
      parentUid: parentUid ?? this.parentUid,
      sortOrder: sortOrder ?? this.sortOrder,
      colorHex: colorHex ?? this.colorHex,
      version: version ?? this.version,
      deleted: deleted ?? this.deleted,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      alarmMinutes: alarmMinutes ?? this.alarmMinutes,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'uid': uid,
        'kind': kind.value,
        'title': title,
        'description': description,
        'location': location,
        'calendar_id': calendarId,
        'start_at': startAt?.millisecondsSinceEpoch,
        'end_at': endAt?.millisecondsSinceEpoch,
        'due_at': dueAt?.millisecondsSinceEpoch,
        'all_day': allDay ? 1 : 0,
        'status': status.value,
        'priority': priority,
        'rrule': rrule,
        'parent_uid': parentUid,
        'sort_order': sortOrder,
        'color_hex': colorHex,
        'version': version,
        'deleted': deleted ? 1 : 0,
        'created_at': createdAt.millisecondsSinceEpoch,
        'updated_at': updatedAt.millisecondsSinceEpoch,
      };

  factory ScheduleItem.fromMap(Map<String, Object?> m) => ScheduleItem(
        id: m['id'] as int?,
        uid: m['uid'] as String,
        kind: ItemKindX.from(m['kind'] as String? ?? 'event'),
        title: m['title'] as String? ?? '',
        description: m['description'] as String? ?? '',
        location: m['location'] as String? ?? '',
        calendarId: m['calendar_id'] as String? ?? 'local_work',
        startAt: _ms(m['start_at']),
        endAt: _ms(m['end_at']),
        dueAt: _ms(m['due_at']),
        allDay: (m['all_day'] as int? ?? 0) == 1,
        status: ItemStatusX.from(m['status'] as String? ?? 'todo'),
        priority: m['priority'] as int? ?? 0,
        rrule: m['rrule'] as String?,
        parentUid: m['parent_uid'] as String?,
        sortOrder: m['sort_order'] as int? ?? 0,
        colorHex: m['color_hex'] as String?,
        version: m['version'] as int? ?? 1,
        deleted: (m['deleted'] as int? ?? 0) == 1,
        createdAt: _ms(m['created_at']) ?? DateTime.now().toUtc(),
        updatedAt: _ms(m['updated_at']) ?? DateTime.now().toUtc(),
      );

  static DateTime? _ms(Object? v) =>
      v == null ? null : DateTime.fromMillisecondsSinceEpoch(v as int, isUtc: true);
}
