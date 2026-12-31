import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/navigation/navigation_provider.dart';
import 'core/platform/desktop_shell_service.dart';
import 'core/providers/app_providers.dart';
import 'core/sync/cache_reconcile.dart';
import 'core/theme/app_theme.dart';
import 'core/update/update_controller.dart';
import 'features/console/cache_browse_view.dart';
import 'features/console/conflict_review_view.dart';
import 'features/contacts/contacts_view.dart';
import 'features/home/home_page.dart';
import 'features/more/calendars_manage.dart';
import 'features/more/more_page.dart';
import 'features/schedule/schedule_page.dart';
import 'features/settings/settings_view.dart';
import 'features/settings/update_dialog.dart';
import 'features/sync/sources_page.dart';
import 'features/tasks/tasks_view.dart';
import 'shared/widgets/adaptive_scaffold.dart';
import 'shared/widgets/app_shell.dart';

/// 应用根组件：MaterialApp + 单种子色主题（v0.4.0）。
class MagicScheduleApp extends ConsumerWidget {
  const MagicScheduleApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    // v0.4.0：单一种子色 theme_seed；旧 theme_id 自动迁移映射
    final seed = settings['theme_seed'] ??
        (settings['theme_id'] != null
            ? ScheduleColors.legacySeed(settings['theme_id']!)
            : '#2E7D6B');
    final brightness = settings['brightness'] ?? 'system';
    final themeMode = switch (brightness) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };

    return MaterialApp(
      title: '神奇日程 · 系统与远程同步中介',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.buildSeed(seed, false),
      darkTheme: AppTheme.buildSeed(seed, true),
      themeMode: themeMode,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const HomeShell(),
    );
  }
}

/// 主界面壳层：五项一级导航 + 更多下的二级页。
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> with WidgetsBindingObserver {
  DateTime? _lastResumeSync;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      DesktopShellService.instance.init(
        onNavigate: (v) {
          if (!mounted) return;
          ref.read(appViewProvider.notifier).state = v;
          if (v == AppView.more) ref.read(moreRouteProvider.notifier).state = 'settings';
        },
        startHidden: DesktopShellService.instance.startHiddenRequested,
      );
      unawaited(ref.read(autoSyncSchedulerProvider).start());
      ref.read(updateControllerProvider.notifier).scheduleAutoCheck();
      unawaited(ref.read(syncControllerProvider.notifier).startSystemAccountWatch().then((_) async {
        // 启动后对账缓存，清理无系统权限/无远程账户支撑的历史脏数据
        final r = await ref.read(cacheReconcileProvider).reconcile();
        if (r.hasChanges) ref.read(syncRevisionProvider.notifier).state++;
      }).catchError((_) {}));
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
      unawaited(ref.read(syncStatusStoreProvider).refreshFromDb());
      unawaited(ref.read(autoSyncSchedulerProvider).refresh());
      ref.read(syncRevisionProvider.notifier).state++;
      final now = DateTime.now();
      final last = _lastResumeSync;
      if (last == null || now.difference(last) > const Duration(seconds: 20)) {
        _lastResumeSync = now;
        unawaited(ref.read(syncControllerProvider.notifier).syncAll());
      }
    }
  }

  Widget _body(AppView view, String? moreRoute) {
    if (view == AppView.more && moreRoute != null) {
      return switch (moreRoute) {
        'sources' => const MoreSubPage(title: '同步源', subtitle: '系统账号、远程服务与配对', body: SourcesPage()),
        'review' => const MoreSubPage(title: '差异审阅', subtitle: '逐条裁决，不静默覆盖', body: ConflictReviewView()),
        'cache' => const MoreSubPage(title: '缓存检索', subtitle: '只读检索日程、任务与联系人', body: CacheBrowseView()),
        'calendars' => const MoreSubPage(title: '日历分类', subtitle: '同步开关、显示、颜色与排序', body: CalendarsManagePage()),
        'addressbooks' => const MoreSubPage(title: '通讯录分类', subtitle: '通讯录启停、别名与默认写入', body: AddressBooksManagePage()),
        'settings' => const SettingsPage(),
        _ => const MoreHome(),
      };
    }
    return switch (view) {
      AppView.home => const HomePage(),
      AppView.schedule => const SchedulePage(),
      AppView.tasks => const TasksView(),
      AppView.contacts => const ContactsView(),
      AppView.more => const MoreHome(),
    };
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(dataRefreshBridgeProvider);
    ref.watch(syncStatusMonitorProvider);
    final view = ref.watch(appViewProvider);
    final moreRoute = view == AppView.more ? ref.watch(moreRouteProvider) : null;
    final stats = ref.watch(cacheStatsProvider).value ?? const {};
    final conflicts = stats['conflicts'] ?? 0;
    final update = ref.watch(updateControllerProvider);
    final hasUpdate = update.phase == UpdatePhase.available ||
        update.phase == UpdatePhase.readyToInstall;
    final appInfo = ref.watch(appInfoProvider).value;

    ref.listen<AsyncValue<Map<String, String>>>(settingsProvider, (prev, next) {
      final v = next.value;
      if (v != null) ref.read(autoSyncSchedulerProvider).applySettings(v);
    });

    return AppShell(
      view: view,
      onViewChanged: (v) {
        ref.read(appViewProvider.notifier).state = v;
        if (v != AppView.more) ref.read(moreRouteProvider.notifier).state = null;
      },
      conflictCount: conflicts,
      onSyncNow: () => unawaited(ref.read(syncControllerProvider.notifier).syncAll()),
      versionText: appInfo != null ? 'v${appInfo.version}' : null,
      hasUpdate: hasUpdate,
      onTapVersion: () => showUpdateDialog(context),
      child: _body(view, moreRoute),
    );
  }
}
