import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/models/schedule_item.dart';
import 'core/navigation/navigation_provider.dart';
import 'core/notifications/notification_service.dart';
import 'core/platform/desktop_shell_service.dart';
import 'core/providers/app_providers.dart';
import 'core/theme/app_theme.dart';
import 'core/update/update_controller.dart';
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

class _HomeShellState extends ConsumerState<HomeShell> with WidgetsBindingObserver {
  int _calendarMode = 1; // 默认周视图
  DateTime _anchor = DateTime.now();
  TaskBucket _taskBucket = TaskBucket.today;
  String _query = '';
  DateTime? _lastResumeSync;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      NotificationService.instance.scheduleUpcomingAlarms();
      DesktopShellService.instance.init(
        onNavigate: (v) {
          if (mounted) ref.read(appViewProvider.notifier).state = v;
        },
        startHidden: DesktopShellService.instance.startHiddenRequested,
      );
      // 启动即启用自动同步调度：按设置的间隔定时拉取远端变更并同步到本地
      unawaited(ref.read(autoSyncSchedulerProvider).start());
      // 启动后静默检查更新：发现新版本时在左上角版本号后显示升级图标
      ref.read(updateControllerProvider.notifier).scheduleAutoCheck();
      // v0.0.8：Android 系统账号监听（系统侧联系人/日历变更实时回写 + 离线补同步）
      unawaited(ref.read(syncControllerProvider.notifier).startSystemAccountWatch());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 从托盘/后台恢复：立即读取后台 isolate / SyncAdapter 写入的统一同步状态
      unawaited(ref.read(syncStatusStoreProvider).refreshFromDb());
      final scheduler = ref.read(autoSyncSchedulerProvider);
      unawaited(scheduler.refresh());
      ref.read(syncRevisionProvider.notifier).state++;
      // v0.0.9：恢复后的补同步增加 20 秒节流，避免频繁切换应用时重复全量对账造成卡顿
      final now = DateTime.now();
      final last = _lastResumeSync;
      final due = last == null || now.difference(last) > const Duration(seconds: 20);
      if (scheduler.isEnabled && due) {
        _lastResumeSync = now;
        unawaited(ref.read(syncControllerProvider.notifier).syncAll());
      }
    }
  }

  void _shift(int delta) {
    setState(() {
      _anchor = switch (ref.read(appViewProvider)) {
        AppView.calendar => switch (_calendarMode) {
            0 => DateUtilsX.addDays(_anchor, delta),
            1 => DateUtilsX.addDays(_anchor, 7 * delta),
            2 => _addMonthsClamped(_anchor, delta),
            _ => _addMonthsClamped(_anchor, 12 * delta),
          },
        AppView.timeline => _anchor,
        _ => DateUtilsX.addDays(_anchor, delta),
      };
    });
  }

  /// 按月/年切换时把日期钳制到目标月的最后一天（例如 1/31 → 2/28），避免溢出到下个月。
  DateTime _addMonthsClamped(DateTime d, int deltaMonths) {
    final total = d.year * 12 + (d.month - 1) + deltaMonths;
    final year = total ~/ 12;
    final month = total % 12 + 1;
    final lastDay = DateTime(year, month + 1, 0).day;
    return DateTime(year, month, d.day > lastDay ? lastDay : d.day);
  }

  Future<void> _openEditor({ScheduleItem? item, DateTime? date, ItemKind kind = ItemKind.event}) async {
    // 保存成功后由 ItemActions 递增 syncRevision 统一刷新，避免重复读库
    await showDialog<bool>(
      context: context,
      builder: (_) => ItemEditor(item: item, initialDate: date, initialKind: kind),
    );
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
    // 数据 Provider 通过 invalidate（保留旧值）静默刷新，避免整页回退骨架屏打断操作
    ref.watch(dataRefreshBridgeProvider);
    ref.watch(syncStatusMonitorProvider);
    final view = ref.watch(appViewProvider);
    ref.listen<AsyncValue<Map<String, String>>>(settingsProvider, (prev, next) {
      final v = next.value;
      if (v != null) ref.read(autoSyncSchedulerProvider).applySettings(v);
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

    final Widget body = itemsAsync.hasValue
        ? switch (view) {
        AppView.calendar => CalendarView(
            anchor: _anchor, mode: _calendarMode, items: filtered, weekStart: weekStart,
            compact: compact, onDayTap: _handleDayTap,
            onItemTap: _handleItemTap, onToggleDone: actions.toggleDone, colorOf: colorOf,
            onAnchorChanged: (d) => setState(() => _anchor = d),
            onOpenMonth: (d) => setState(() {
              _anchor = d;
              _calendarMode = 2;
            })),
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
            anchor: DateTime.now(), items: filtered,
            onItemTap: _handleItemTap, onToggleDone: actions.toggleDone,
            onScheduleTask: (item, newStart) async {
              await actions.save(item.copyWith(startAt: newStart.toUtc()));
            },
            colorOf: colorOf),
        AppView.sync => const SyncCenterView(),
        AppView.settings => const SettingsView(),
      }
        : (itemsAsync.hasError && !itemsAsync.isLoading
            ? EmptyState(title: '读取本地数据失败', subtitle: '${itemsAsync.error}')
            : const LoadingSkeleton());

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

    // 日视图保留横向滑动切换上一天/下一天；周/月/年视图由内部纵向无缝滚动接管手势
    Widget content = body;
    if (view == AppView.calendar && compact && _calendarMode == 0) {
      content = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragEnd: (details) {
          final v = details.primaryVelocity ?? 0;
          if (v <= -220) {
            _shift(1);
          } else if (v >= 220) {
            _shift(-1);
          }
        },
        child: body,
      );
    }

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
      onDatePicked: (d) => setState(() => _anchor = d),
      searchQuery: _query,
      onSearchChanged: (q) => setState(() => _query = q),
      child: content,
    );
  }
}
