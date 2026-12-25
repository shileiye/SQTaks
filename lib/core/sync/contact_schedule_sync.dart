import '../database/app_database.dart';
import '../models/contact.dart';
import '../models/schedule_item.dart';

/// 联系人 → 日程 同步器：把开启开关的联系人生日/事件生成为「生日与纪念日」日历中的
/// 每年全天重复事件，采用确定性 UID，保证多端幂等与可整体撤销。
///
/// 语义约定（与调研结论一致）：
/// - 关闭开关 = 删除由本应用生成的事件（联系人数据保留）；
/// - 删除联系人或删除事件 = 同时移除对应生成事件；删除生成事件不会回写联系人；
/// - 仅单向「联系人 → 日程」，在日程中修改生成事件不会改写联系人；
/// - 2 月 29 日在平年按 3 月 1 日发生（与 RRULE 展开一致）；
/// - 无完整年月日的日期不生成事件。
class ContactScheduleSync {
  static const String birthdayCalendarId = 'local_birthday';
  static const String bdayPrefix = 'contact_bday_';
  static const String eventPrefix = 'contact_evt_';

  /// 固定闰年锚点：派生事件只存一条「每年重复」规则，不随自然年改写 startAt，
  /// 避免跨年时全量重写生日事件（也就不会触发系统/远端的无谓回写环）。
  static const int anchorYear = 2024;

  static bool isGeneratedUid(String uid) =>
      uid.startsWith(bdayPrefix) || uid.startsWith(eventPrefix);

  /// 供系统日历镜像使用的锚定 RRULE：显式指定月/日，避免 ROM 对 2/29 与 31 号的漂移。
  /// 2/29 按 RFC5545 仅在闰年发生，避免平年额外堆叠 3/1 事件。
  static String systemCalendarRRule(ContactDate date) =>
      'FREQ=YEARLY;BYMONTH=${date.month};BYMONTHDAY=${date.day}';

  /// 生成「标题 + 月日 + 年度重复」指纹，用于系统其他日历只读导入时识别
  /// 与本地派生生日/纪念日重复的事件（不比较 DTSTART 年份）。
  static String? derivedFingerprint(String title, DateTime date, {bool allDay = true, String? rrule}) {
    if (!allDay) return null;
    if (rrule != null && rrule.isNotEmpty && !rrule.toUpperCase().contains('YEARLY')) {
      return null;
    }
    final normalized = title.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
    if (normalized.isEmpty) return null;
    return '$normalized|${date.month}/${date.day}|yearly';
  }

  static List<ScheduleItem> desiredItems(Contact contact) {
    if (contact.deleted || contact.displayName.trim().isEmpty) return const [];
    final out = <ScheduleItem>[];
    final year = anchorYear;
    if (contact.syncBirthday && contact.birthday != null && contact.birthday!.isValid) {
      out.add(_build(
        uid: '$bdayPrefix${contact.uid}',
        title: '${contact.displayName}的生日',
        description: '来自联系人「${contact.displayName}」的生日，每年自动重复；'
            '在联系人中关闭「生日同步到日程」即可移除。',
        date: contact.birthday!,
        year: year,
      ));
    }
    if (contact.syncEvents) {
      for (var i = 0; i < contact.events.length; i++) {
        final ev = contact.events[i];
        if (!ev.date.isValid) continue;
        final label = ev.label.trim().isEmpty ? '纪念日' : ev.label.trim();
        out.add(_build(
          uid: '$eventPrefix${contact.uid}_$i',
          title: '${contact.displayName} · $label',
          description: '来自联系人「${contact.displayName}」的$label，每年自动重复；'
              '在联系人中关闭「事件同步到日程」即可移除。',
          date: ev.date,
          year: year,
        ));
      }
    }
    return out;
  }

  static ScheduleItem _build({
    required String uid,
    required String title,
    required String description,
    required ContactDate date,
    required int year,
  }) {
    final localDay = date.occurrenceIn(year);
    final startUtc = DateTime.utc(localDay.year, localDay.month, localDay.day);
    // 全天日程结束采用排他次日 00:00（与 CalDAV DTEND 语义一致）
    final endUtc = startUtc.add(const Duration(days: 1));
    final now = DateTime.now().toUtc();
    return ScheduleItem(
      uid: uid,
      kind: ItemKind.event,
      title: title,
      description: description,
      calendarId: birthdayCalendarId,
      startAt: startUtc,
      endAt: endUtc,
      allDay: true,
      rrule: 'FREQ=YEARLY',
      alarmMinutes: const [],
      createdAt: now,
      updatedAt: now,
    );
  }

  /// 全量对账：生成/更新/移除派生事件，返回变更条数。
  static Future<int> reconcile() async {
    final db = AppDatabase.instance;
    final contacts = await db.getContacts();
    // 已停用（禁用同步且不显示）的远程通讯录中的联系人暂不生成日程事件；重新启用后自动恢复
    final enabledBooks = await db.getEnabledAddressBookIds();
    final desired = <String, ScheduleItem>{};
    for (final c in contacts) {
      if (c.bookIds.isNotEmpty && !c.bookIds.any(enabledBooks.contains)) continue;
      for (final item in desiredItems(c)) {
        desired[item.uid] = item;
      }
    }
    final all = await db.getItems(includeDeleted: true);
    var changed = 0;
    for (final existing in all) {
      if (!isGeneratedUid(existing.uid)) continue;
      final want = desired.remove(existing.uid);
      if (want == null) {
        if (!existing.deleted) {
          await db.deleteItem(existing.uid);
          changed++;
        }
        continue;
      }
      final same = !existing.deleted &&
          existing.title == want.title &&
          existing.description == want.description &&
          existing.calendarId == want.calendarId &&
          existing.startAt == want.startAt &&
          existing.endAt == want.endAt &&
          existing.allDay == want.allDay &&
          existing.rrule == want.rrule;
      if (!same) {
        await db.saveItem(want.copyWith(
          id: existing.id,
          version: existing.version,
          createdAt: existing.createdAt,
          updatedAt: DateTime.now().toUtc(),
        ), bumpVersion: false);
        changed++;
      }
    }
    for (final item in desired.values) {
      await db.saveItem(item, bumpVersion: false);
      changed++;
    }
    return changed;
  }
}
