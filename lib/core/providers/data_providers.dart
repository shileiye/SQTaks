import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/app_database.dart';
import '../models/contact.dart';
import '../models/contact_type_mapping.dart';
import '../models/schedule_item.dart';

/// 只读数据 Provider：业务数据与配置统一从 SQLite 读取，由 syncRevisionProvider 驱动刷新。
final syncRevisionProvider = StateProvider<int>((ref) => 0);

final settingsProvider = AsyncNotifierProvider<SettingsNotifier, Map<String, String>>(SettingsNotifier.new);

/// v0.2.0：统一设置写入入口（取代旧 itemActionsProvider.updateSetting）。
Future<void> updateAppSetting(WidgetRef ref, String key, String value) async {
  await AppDatabase.instance.setSetting(key, value);
  ref.invalidate(settingsProvider);
  ref.invalidate(themeIdProvider);
  ref.invalidate(themeModeProvider);
}

class SettingsNotifier extends AsyncNotifier<Map<String, String>> {
  @override
  Future<Map<String, String>> build() => AppDatabase.instance.allSettings();
}

final themeIdProvider = FutureProvider<String>((ref) async =>
    AppDatabase.instance.getSetting('theme_id', 'clear_sky'));

final themeModeProvider = FutureProvider<String>((ref) async =>
    AppDatabase.instance.getSetting('brightness', 'system'));

final weekStartProvider = FutureProvider<int>((ref) async =>
    int.tryParse(await AppDatabase.instance.getSetting('week_start', '1')) ?? 1);

final calendarsProvider = FutureProvider<List<Map<String, Object?>>>((ref) async {
  return AppDatabase.instance.getCalendars();
});

/// 数据刷新桥接：内容 revision 变化时通过 invalidate（refresh 语义）刷新数据 Provider，
/// 保留旧值直到新数据返回，避免整页回退到骨架屏打断用户操作。
final dataRefreshBridgeProvider = Provider<void>((ref) {
  ref.listen<int>(syncRevisionProvider, (prev, next) {
    if (prev == next) return;
    ref.invalidate(calendarsProvider);
    ref.invalidate(itemsProvider);
    ref.invalidate(contactsProvider);
    ref.invalidate(addressBooksProvider);
    ref.invalidate(syncAccountsProvider);
  });
});

/// 可见日历分类：隐藏或已禁用同步的分类都不显示（缓存保留，重新启用后恢复）。
final visibleCalendarIdsProvider = Provider<List<String>>((ref) {
  final cals = ref.watch(calendarsProvider).value ?? [];
  return cals
      .where((c) =>
          (c['visible'] as int? ?? 1) == 1 && (c['sync_enabled'] as int? ?? 1) == 1)
      .map((c) => c['id'] as String)
      .toList();
});

/// 启用同步的日历分类 ID 集合（含隐藏分类）。
final enabledCalendarIdsProvider = Provider<Set<String>>((ref) {
  final cals = ref.watch(calendarsProvider).value ?? [];
  return cals
      .where((c) => (c['sync_enabled'] as int? ?? 1) == 1)
      .map((c) => c['id'] as String)
      .toSet();
});

final itemsProvider = FutureProvider<List<ScheduleItem>>((ref) async {
  return AppDatabase.instance.getItems();
});

final contactsProvider = FutureProvider<List<Contact>>((ref) async {
  return AppDatabase.instance.getContacts();
});

/// 通讯录（本地 / 系统 / CardDAV 地址簿）列表，含别名、只读标记与启用状态。
final addressBooksProvider = FutureProvider<List<Map<String, Object?>>>((ref) async {
  return AppDatabase.instance.getAddressBooks();
});

/// 可见通讯录：已禁用的远程通讯录不同步、不显示（仅在同步中心管理开关）。
final visibleAddressBooksProvider = Provider<List<Map<String, Object?>>>((ref) {
  final books = ref.watch(addressBooksProvider).value ?? const <Map<String, Object?>>[];
  return books.where((b) => (b['enabled'] as int? ?? 1) == 1).toList();
});

/// 可见联系人：仅属于已禁用通讯录的联系人不显示；仍属于任一启用通讯录（或无归属）的正常显示。
final visibleContactsProvider = Provider<List<Contact>>((ref) {
  final contacts = ref.watch(contactsProvider).value ?? const <Contact>[];
  final books = ref.watch(addressBooksProvider).value;
  if (books == null) return contacts;
  final enabled = books
      .where((b) => (b['enabled'] as int? ?? 1) == 1)
      .map((b) => b['id'] as String)
      .toSet();
  return contacts.where((c) => c.bookIds.isEmpty || c.bookIds.any(enabled.contains)).toList();
});

/// 联系人字段类型映射（原始值 → 显示文字），设置项变更后自动刷新。
final contactTypeMappingsProvider = FutureProvider<ContactTypeMappings>((ref) async {
  final raw = await AppDatabase.instance.getSetting('contact_type_mappings', '');
  return ContactTypeMappings.decode(raw);
});

final syncAccountsProvider = FutureProvider<List<Map<String, Object?>>>((ref) async {
  return AppDatabase.instance.getSyncAccounts();
});

/// 待裁决差异队列（系统与远端同时修改同一条时由控制台逐条审阅）。
final pendingConflictsProvider = FutureProvider<List<Map<String, Object?>>>((ref) async {
  ref.watch(syncRevisionProvider);
  return AppDatabase.instance.getPendingConflicts();
});

/// 缓存统计（只读索引，供同步控制台展示）。
final cacheStatsProvider = FutureProvider<Map<String, int>>((ref) async {
  ref.watch(syncRevisionProvider);
  final items = await AppDatabase.instance.getItems();
  final contacts = await AppDatabase.instance.getContacts();
  final conflicts = await AppDatabase.instance.getPendingConflicts();
  return {
    'events': items.where((i) => i.kind == ItemKind.event && !i.deleted).length,
    'tasks': items.where((i) => i.kind == ItemKind.task && !i.deleted).length,
    'contacts': contacts.where((c) => !c.deleted).length,
    'conflicts': conflicts.length,
  };
});

