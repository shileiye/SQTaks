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
import 'features/console/console_dashboard.dart';
import 'features/content/content_hub_view.dart';
import 'features/settings/settings_view.dart';
import 'shared/widgets/adaptive_scaffold.dart';

/// 应用根组件：MaterialApp + 主题 / 本地化，首页直接进入同步控制台。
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
      title: 'SQTaks · 系统与远程同步中介',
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

/// 主界面壳层：只承载同步控制台、差异审阅、缓存检索与设置四个视图。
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
          if (mounted) ref.read(appViewProvider.notifier).state = v;
        },
        startHidden: DesktopShellService.instance.startHiddenRequested,
      );
      unawaited(ref.read(autoSyncSchedulerProvider).start());
      ref.read(updateControllerProvider.notifier).scheduleAutoCheck();
      unawaited(ref.read(syncControllerProvider.notifier).startSystemAccountWatch().then((_) async {
        // v0.3.4：启动后对账缓存，清理无系统权限/无远程账户支撑的历史脏数据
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

  @override
  Widget build(BuildContext context) {
    ref.watch(dataRefreshBridgeProvider);
    ref.watch(syncStatusMonitorProvider);
    final view = ref.watch(appViewProvider);
    final stats = ref.watch(cacheStatsProvider).value ?? const {};
    final conflicts = stats['conflicts'] ?? 0;

    ref.listen<AsyncValue<Map<String, String>>>(settingsProvider, (prev, next) {
      final v = next.value;
      if (v != null) ref.read(autoSyncSchedulerProvider).applySettings(v);
    });

    final Widget body = switch (view) {
      AppView.console => const ConsoleDashboard(),
      AppView.content => const ContentHubView(),
      AppView.review => const ConflictReviewView(),
      AppView.cache => const CacheBrowseView(),
      AppView.settings => const SettingsView(),
    };

    return AdaptiveScaffold(
      view: view,
      onViewChanged: (v) => ref.read(appViewProvider.notifier).state = v,
      conflictCount: conflicts,
      onSyncNow: () => unawaited(ref.read(syncControllerProvider.notifier).syncAll()),
      child: body,
    );
  }
}
