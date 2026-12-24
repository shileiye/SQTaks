import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/app_database.dart';
import '../models/schedule_item.dart';
import '../notifications/notification_service.dart';
import '../sync/sync_engine.dart';

final dbProvider = Provider<AppDatabase>((ref) => AppDatabase.instance);
final syncEngineProvider = Provider<SyncEngine>((ref) => SyncEngine());

final settingsProvider = AsyncNotifierProvider<SettingsNotifier, Map<String, String>>(SettingsNotifier.new);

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
  ref.watch(settingsProvider);
  return AppDatabase.instance.getCalendars();
});

final visibleCalendarIdsProvider = Provider<List<String>>((ref) {
  final cals = ref.watch(calendarsProvider).value ?? [];
  return cals.where((c) => (c['visible'] as int? ?? 1) == 1).map((c) => c['id'] as String).toList();
});

final itemsProvider = FutureProvider<List<ScheduleItem>>((ref) async {
  ref.watch(settingsProvider);
  return AppDatabase.instance.getItems();
});

final syncAccountsProvider = FutureProvider<List<Map<String, Object?>>>((ref) async {
  ref.watch(settingsProvider);
  return AppDatabase.instance.getSyncAccounts();
});

/// 同步操作控制器：串行执行并刷新相关 Provider。
final syncControllerProvider = NotifierProvider<SyncController, SyncState>(SyncController.new);

class SyncState {
  final bool running;
  final String? message;
  final DateTime? lastRun;
  const SyncState({this.running = false, this.message, this.lastRun});
}

class SyncController extends Notifier<SyncState> {
  @override
  SyncState build() => const SyncState();

  Future<void> syncAll() async {
    if (state.running) return;
    state = SyncState(running: true, message: '正在同步…', lastRun: state.lastRun);
    final result = await ref.read(syncEngineProvider).syncAll();
    state = SyncState(
      running: false,
      message: result.toString(),
      lastRun: DateTime.now(),
    );
    ref.invalidate(itemsProvider);
    ref.invalidate(calendarsProvider);
    ref.invalidate(syncAccountsProvider);
    ref.invalidate(settingsProvider);
  }

  Future<void> syncOne(Map<String, Object?> account) async {
    if (state.running) return;
    state = SyncState(running: true, message: '正在同步 ${account['display_name']}…', lastRun: state.lastRun);
    final result = await ref.read(syncEngineProvider).syncAccount(account);
    state = SyncState(running: false, message: result.toString(), lastRun: DateTime.now());
    ref.invalidate(itemsProvider);
    ref.invalidate(syncAccountsProvider);
    ref.invalidate(settingsProvider);
  }
}

final itemActionsProvider = Provider<ItemActions>((ref) => ItemActions(ref));

class ItemActions {
  final Ref ref;
  ItemActions(this.ref);

  Future<void> save(ScheduleItem item) async {
    await AppDatabase.instance.saveItem(item);
    ref.invalidate(itemsProvider);
    await NotificationService.instance.scheduleUpcomingAlarms();
  }

  Future<void> toggleDone(ScheduleItem item) async {
    await AppDatabase.instance.toggleDone(item);
    ref.invalidate(itemsProvider);
  }

  Future<void> delete(String uid) async {
    await AppDatabase.instance.deleteItem(uid);
    ref.invalidate(itemsProvider);
    await NotificationService.instance.scheduleUpcomingAlarms();
  }

  Future<void> updateSetting(String key, String value) async {
    await AppDatabase.instance.setSetting(key, value);
    ref.invalidate(settingsProvider);
    ref.invalidate(themeIdProvider);
    ref.invalidate(themeModeProvider);
    ref.invalidate(weekStartProvider);
    if (key == 'notifications_enabled' && value == '1') {
      await NotificationService.instance.scheduleUpcomingAlarms();
    }
  }
}
