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
}
