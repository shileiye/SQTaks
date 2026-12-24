import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/models/schedule_item.dart';
import 'core/navigation/navigation_provider.dart';
import 'core/notifications/notification_service.dart';
import 'core/platform/desktop_shell_service.dart';
import 'core/providers/app_providers.dart';
import 'core/theme/app_theme.dart';
import 'core/utils/date_utils.dart';
import 'features/agenda/agenda_view.dart';
import 'features/calendar/calendar_view.dart';
import 'features/contacts/contact_editor.dart';
import 'features/contacts/contacts_view.dart';
import 'features/editor/item_editor.dart';
import 'features/settings/settings_view.dart';
import 'features/sync_center/sync_center.dart';
import 'features/tasks/tasks_view.dart';
import 'features/timeline/timeline_view.dart';
import 'shared/widgets/adaptive_scaffold.dart';
import 'shared/widgets/common.dart';

/// 应用根组件：负责 MaterialApp、三套主题（日间/夜间）与本地化，
/// 保证首页直接进入日历视图。
class MagicScheduleApp extends ConsumerWidget {
  const MagicScheduleApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    final themeId = settings['theme_id'] ?? 'clear_sky';
    final brightness = settings['brightness'] ?? 'system';
    final themeMode = switch (brightness) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };

    return MaterialApp(
      title: '神奇日程管理',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.build(themeId, ThemeMode.light, darkOverride: false),
      darkTheme: AppTheme.build(themeId, ThemeMode.dark, darkOverride: true),
      themeMode: themeMode,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const HomeShell(),
    );
  }
}

/// 主界面壳层：默认展示日历周视图，可切换日程 / 任务 / 时间线 / 同步 / 设置。
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _calendarMode = 1; // 默认周视图
  DateTime _anchor = DateTime.now();
  TaskBucket _taskBucket = TaskBucket.today;
  int _timelineDays = 1;
  String _query = '';
  Timer? _syncTimer;
  int? _syncTimerMinutes;


  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      NotificationService.instance.scheduleUpcomingAlarms();
      DesktopShellService.instance.init(
        onNavigate: (v) {
          if (mounted) ref.read(appViewProvider.notifier).state = v;
        },
        startHidden: DesktopShellService.instance.startHiddenRequested,
      );
      _configureSyncTimer(ref.read(settingsProvider).value ?? const {});
    });
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    super.dispose();
  }

  /// 定时同步/轮询：按同步间隔执行一次双向同步（实时模式下用于轮询远端，定时模式下用于统一同步）。
  void _configureSyncTimer(Map<String, String> settings) {
    final minutes = (int.tryParse(settings['sync_interval_minutes'] ?? '15') ?? 15).clamp(1, 1440);
    // 间隔未变化时不重置计时器，避免频繁设置刷新导致周期同步被不断延后
    if (_syncTimer != null && _syncTimerMinutes == minutes) return;
    _syncTimer?.cancel();
    _syncTimerMinutes = minutes;
    _syncTimer = Timer.periodic(Duration(minutes: minutes), (_) {
      if (!mounted) return;
      final accounts = ref.read(syncAccountsProvider).value ?? const [];
      if (accounts.isEmpty) return;
      unawaited(ref.read(syncControllerProvider.notifier).syncAll());
    });
  }

  void _shift(int delta) {
    setState(() {
      _anchor = switch (ref.read(appViewProvider)) {
        AppView.calendar => switch (_calendarMode) {
            0 => DateUtilsX.addDays(_anchor, delta),
            1 => DateUtilsX.addDays(_anchor, 7 * delta),
            2 => DateTime(_anchor.year, _anchor.month + delta, _anchor.day),
            _ => DateTime(_anchor.year + delta, _anchor.month, _anchor.day),
          },
        AppView.timeline => DateUtilsX.addDays(_anchor, delta * _timelineDays),
        _ => DateUtilsX.addDays(_anchor, delta),
      };
    });
  }

  Future<void> _openEditor({ScheduleItem? item, DateTime? date, ItemKind kind = ItemKind.event}) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => ItemEditor(item: item, initialDate: date, initialKind: kind),
    );
    if (changed == true && mounted) ref.invalidate(itemsProvider);
  }

  Future<void> _handleDayTap(DateTime day) async {
    if (ref.read(appViewProvider) == AppView.calendar && _calendarMode == 2) {
      setState(() {
        _anchor = day;
        _calendarMode = 0;
      });
    } else {
      await _openEditor(date: DateTime(day.year, day.month, day.day, 9));
    }
  }

  Future<void> _handleItemTap(ScheduleItem item) => _openEditor(item: item);

  String _titleText(AppView view) {
    return switch (view) {
      AppView.calendar => switch (_calendarMode) {
          0 => '${DateUtilsX.monthTitle(_anchor)} ${_anchor.day}日',
          1 => formatRange(DateUtilsX.startOfWeek(_anchor),
              DateUtilsX.addDays(DateUtilsX.startOfWeek(_anchor), 6), false),
          2 => DateUtilsX.monthTitle(_anchor),
          _ => '${_anchor.year} 年',
        },
      AppView.contacts => '联系人',
      AppView.agenda => '日程视图',
      AppView.tasks => '任务视图',
      AppView.timeline => '统一时间线',
      AppView.sync => '同步中心',
      AppView.settings => '设置',
    };
  }

  Color _colorOf(ScheduleItem item, ScheduleColors c, List<Map<String, Object?>> cals) {
    if (item.colorHex != null) return c.calendarColor(item.colorHex, 0);
    final idx = cals.indexWhere((cal) => cal['id'] == item.calendarId);
    return c.calendarColor(idx >= 0 ? cals[idx]['color_hex'] as String? : null, idx < 0 ? 0 : idx);
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final view = ref.watch(appViewProvider);
    ref.listen<AsyncValue<Map<String, String>>>(settingsProvider, (prev, next) {
      final v = next.value;
      if (v != null) _configureSyncTimer(v);
    });
    final itemsAsync = ref.watch(itemsProvider);
    final cals = ref.watch(calendarsProvider).value ?? [];
    final weekStart = ref.watch(weekStartProvider).value ?? 1;
    final visibleIds = ref.watch(visibleCalendarIdsProvider).toSet();
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 600;

    final items = itemsAsync.value ?? [];
    // 清单禁用（未勾选）后，日历/日程/任务/时间线/今日聚焦均不显示对应清单内容
    final visibleItems = items.where((i) => visibleIds.contains(i.calendarId)).toList();
    final filtered = visibleItems.where((i) {
      if (_query.isEmpty) return true;
      return i.title.toLowerCase().contains(_query.toLowerCase()) ||
          i.description.toLowerCase().contains(_query.toLowerCase());
    }).toList();

    Color colorOf(ScheduleItem i) => _colorOf(i, c, cals);
    final actions = ref.read(itemActionsProvider);

    final Widget body = itemsAsync.when(
      loading: () => const LoadingSkeleton(),
      error: (e, _) => EmptyState(title: '读取本地数据失败', subtitle: '$e'),
      data: (_) => switch (view) {
        AppView.calendar => CalendarView(
            anchor: _anchor, mode: _calendarMode, items: filtered, weekStart: weekStart,
            compact: compact, onDayTap: _handleDayTap,
            onItemTap: _handleItemTap, onToggleDone: actions.toggleDone, colorOf: colorOf),
        AppView.contacts => const ContactsView(),
        AppView.agenda => AgendaView(
            anchor: _anchor, items: filtered, query: _query,
            onItemTap: _handleItemTap, onToggleDone: actions.toggleDone,
            colorOf: colorOf, onQuickAdd: () => _openEditor()),
        AppView.tasks => TasksView(
            items: filtered, bucket: _taskBucket, onBucketChanged: (b) => setState(() => _taskBucket = b),
            query: _query, onItemTap: _handleItemTap, onToggleDone: actions.toggleDone,
            colorOf: colorOf, onQuickAdd: () => _openEditor(kind: ItemKind.task)),
        AppView.timeline => TimelineView(
            anchor: _anchor, days: _timelineDays, items: filtered,
            onItemTap: _handleItemTap, onToggleDone: actions.toggleDone,
            onScheduleTask: (item, newStart) async {
              await actions.save(item.copyWith(startAt: newStart.toUtc()));
            },
            colorOf: colorOf),
        AppView.sync => const SyncCenterView(),
        AppView.settings => const SettingsView(),
      },
    );

    final today = DateTime.now();
    final todayItems = itemsOnDay(visibleItems, today);
    final now = DateTime.now();
    final nextEvent = todayItems.firstWhere(
        (i) => i.kind == ItemKind.event && i.startAt != null && i.startAt!.isAfter(now),
        orElse: () => todayItems.firstWhere((i) => i.kind == ItemKind.event,
            orElse: () => visibleItems.isNotEmpty ? visibleItems.first : ScheduleItem.create(
                kind: ItemKind.event, title: '暂无日程', calendarId: 'local_work')));
    final Widget? rightPanel = view == AppView.calendar && width >= 1280
        ? Container(
            padding: const EdgeInsets.all(16),
            color: c.surface,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('今日聚焦', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.text)),
              const SizedBox(height: 4),
              Text('${DateUtilsX.monthTitle(today)} ${today.day}日 周${DateUtilsX.weekdayShort(today.weekday)}',
                  style: TextStyle(fontSize: 11, color: c.textSub)),
              const Divider(height: 20),
              Text('下一场日程', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSub)),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(8)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(nextEvent.title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
                  const SizedBox(height: 3),
                  Text(nextEvent.allDay ? '全天' : DateUtilsX.hm(nextEvent.effectiveStart ?? today),
                      style: TextStyle(fontSize: 11, color: c.primary)),
                ]),
              ),
              const SizedBox(height: 18),
              Text('今日待办 (${todayItems.where((i) => i.kind == ItemKind.task && !i.isCompleted).length})',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSub)),
              const SizedBox(height: 6),
              Expanded(
                child: ListView(
                  children: [
                    for (final t in todayItems.where((i) => i.kind == ItemKind.task))
                      Padding(padding: const EdgeInsets.only(bottom: 6),
                          child: ScheduleTile(item: t, color: colorOf(t),
                              onTap: () => _handleItemTap(t), onToggleDone: () => actions.toggleDone(t))),
                  ],
                ),
              ),
            ]),
          )
        : null;

    return AdaptiveScaffold(
      view: view,
      onViewChanged: (v) => ref.read(appViewProvider.notifier).state = v,
      onQuickAdd: () {
        if (view == AppView.contacts) {
          showContactEditorDialog(context);
        } else {
          _openEditor(kind: view == AppView.tasks ? ItemKind.task : ItemKind.event);
        }
      },
      title: _titleText(view),
      rightPanel: rightPanel,
      calendarMode: view == AppView.calendar ? _calendarMode : null,
      onCalendarModeChanged: (m) => setState(() => _calendarMode = m),
      anchor: _anchor,
      onToday: () => setState(() => _anchor = DateTime.now()),
      onPrev: () => _shift(-1),
      onNext: () => _shift(1),
      searchQuery: _query,
      onSearchChanged: (q) => setState(() => _query = q),
      actions: [
        if (view == AppView.timeline)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: DropdownButton<int>(
              value: _timelineDays,
              underline: const SizedBox.shrink(),
              style: TextStyle(fontSize: 12, color: c.text),
              items: const [
                DropdownMenuItem(value: 1, child: Text('1 日')),
                DropdownMenuItem(value: 3, child: Text('3 日')),
                DropdownMenuItem(value: 7, child: Text('7 日')),
              ],
              onChanged: (v) => setState(() => _timelineDays = v ?? 1),
            ),
          ),
      ],
      child: body,
    );
  }
}
