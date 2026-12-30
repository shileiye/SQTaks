import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;

import '../models/schedule_item.dart';

/// v0.3.0：同步落点（目标）判定。
///
/// V2 起应用不独立持有业务数据：任何新建/修改都必须有可双向同步的落点——
/// - 系统侧：Android 系统账号（「神奇日程」账号）或 Windows/macOS 原生日历；
/// - 远端侧：CalDAV 日历分类（日程/任务）或 CardDAV 通讯录。
///
/// 本类集中这些规则，供编辑器、内容页与控制台共用。
class SyncTargets {
  SyncTargets._();

  /// 系统侧是否可作为日程/任务落点。
  static bool systemCalendarAvailable(List<Map<String, Object?>> accounts) {
    if (kIsWeb) return false;
    if (Platform.isAndroid) {
      return accounts.any(
          (a) => a['protocol'] == 'native' && (a['enabled'] as int? ?? 1) == 1);
    }
    // 桌面端（Windows / macOS）通过原生日历桥接直接写入系统日历
    return Platform.isWindows || Platform.isMacOS;
  }

  /// 系统通讯录是否可作为联系人落点（仅 Android 系统账号；桌面端无系统通讯录通道）。
  static bool systemContactsAvailable(List<Map<String, Object?>> accounts) {
    if (kIsWeb) return false;
    if (Platform.isAndroid) {
      return accounts.any(
          (a) => a['protocol'] == 'native' && (a['enabled'] as int? ?? 1) == 1);
    }
    return false;
  }

  /// 某个日历分类是否可作为新建日程/任务的落点。
  /// - CalDAV 分类：需启用同步且已绑定远程集合（external_url）；
  /// - 内置本地分类（我的日程 / 我的任务 / 生日与纪念日）：仅在系统侧可用时作为「系统落点」；
  /// - 系统其他日历只读导入分类不可作为落点。
  static bool calendarUsable(
      Map<String, Object?> cal, List<Map<String, Object?>> accounts) {
    if ((cal['sync_enabled'] as int? ?? 1) != 1) return false;
    final source = cal['source_type'] as String? ?? 'local';
    final url = (cal['external_url'] as String? ?? '').trim();
    if (source == 'caldav') return url.isNotEmpty;
    if (source == 'native_import') return false;
    return systemCalendarAvailable(accounts);
  }

  /// 可用的日程/任务分类（按类型过滤）。
  static List<Map<String, Object?>> usableCalendars(
      List<Map<String, Object?>> calendars,
      List<Map<String, Object?>> accounts,
      ItemKind kind) {
    return calendars
        .where((c) => c['kind'] == kind.value && calendarUsable(c, accounts))
        .toList();
  }

  /// 可写入的联系人通讯录：启用且可写的 CardDAV 通讯录（本地/系统通讯录不作为编辑落点）。
  static List<Map<String, Object?>> usableContactBooks(
      List<Map<String, Object?>> books) {
    return books
        .where((b) =>
            b['kind'] == 'carddav' &&
            (b['enabled'] as int? ?? 1) == 1 &&
            (b['read_only'] as int? ?? 0) != 1)
        .toList();
  }

  /// 是否存在至少一个联系人落点（系统通讯录或可写 CardDAV 通讯录）。
  static bool hasContactTarget(
      List<Map<String, Object?>> books, List<Map<String, Object?>> accounts) {
    return systemContactsAvailable(accounts) || usableContactBooks(books).isNotEmpty;
  }

  /// v0.3.8：可用的远程 CalDAV 日程/任务分类（启用同步、已绑定远程集合、所属账户启用）。
  static List<Map<String, Object?>> usableRemoteCalendars(
    List<Map<String, Object?>> calendars,
    List<Map<String, Object?>> accounts,
    ItemKind kind,
  ) {
    final enabledAccountIds = accounts
        .where((a) => (a['enabled'] as int? ?? 1) == 1 && a['protocol'] != 'native')
        .map((a) => a['id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet();
    return calendars.where((c) {
      if (c['kind'] != kind.value) return false;
      if ((c['sync_enabled'] as int? ?? 1) != 1) return false;
      if (c['source_type'] != 'caldav') return false;
      if ((c['external_url'] as String? ?? '').trim().isEmpty) return false;
      final acc = c['source_account']?.toString() ?? '';
      if (accounts.isNotEmpty && acc.isNotEmpty && !enabledAccountIds.contains(acc)) return false;
      return true;
    }).toList();
  }

  /// v0.3.8：默认远程日历分类（与联系人默认远程通讯录 `defaultRemoteBook` 语义一致）。
  /// 优先取设置项指向的分类；否则回退到首个启用且已绑定远程集合的 CalDAV 分类；
  /// 没有任何远程分类时返回 null（此时由内置系统桶 local_work / tasks_work 兜底）。
  static const String defaultEventCalendarSettingKey = 'default_event_calendar_id';
  static const String defaultTaskCalendarSettingKey = 'default_task_calendar_id';

  static Map<String, Object?>? defaultRemoteCalendar(
    Map<String, String> settings,
    List<Map<String, Object?>> calendars,
    List<Map<String, Object?>> accounts,
    ItemKind kind,
  ) {
    final usable = usableRemoteCalendars(calendars, accounts, kind);
    if (usable.isEmpty) return null;
    final key = kind == ItemKind.task
        ? defaultTaskCalendarSettingKey
        : defaultEventCalendarSettingKey;
    final wanted = (settings[key] ?? '').trim();
    if (wanted.isNotEmpty) {
      for (final c in usable) {
        if (c['id'] == wanted) return c;
      }
    }
    return usable.first;
  }

  /// v0.3.1：设置项「默认写入通讯录」的 key。
  static const String defaultContactBookSettingKey = 'default_contact_book_id';

  /// v0.3.1：系统通讯录新建联系人默认写入的远程 CardDAV 通讯录。
  ///
  /// 优先取设置项 [defaultContactBookSettingKey] 指向的通讯录；若该通讯录不存在、
  /// 已停用、只读或不是 CardDAV，则回退到第一个启用且可写的 CardDAV 通讯录；
  /// 一个都没有时返回 null（仅保留系统 + 缓存，不推远端）。
  static String? defaultRemoteBook(
      Map<String, String> settings, List<Map<String, Object?>> books) {
    final usable = usableContactBooks(books);
    if (usable.isEmpty) return null;
    final wanted = (settings[defaultContactBookSettingKey] ?? '').trim();
    if (wanted.isNotEmpty) {
      for (final b in usable) {
        if (b['id'] == wanted) return wanted;
      }
    }
    return usable.first['id'] as String?;
  }
}
