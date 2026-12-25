import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/app_database.dart';
import '../platform/desktop_shell_service.dart';
import '../providers/app_providers.dart';
import 'app_version.dart';
import 'github_update_service.dart';
import 'update_mirrors.dart';
import 'update_models.dart';
import 'update_routes.dart';

enum UpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  speedTesting,
  downloading,
  verifying,
  readyToInstall,
  permissionRequired,
  installing,
  error,
}

enum UpdateFailureStage { check, download, install }

class UpdateState {
  final UpdatePhase phase;
  final UpdateRelease? release;
  final UpdateAsset? asset;
  final String? error;
  final DownloadProgress? progress;
  final String? downloadedPath;
  final String? mirrorKey;
  final bool verified;
  final String? message;
  final DateTime? lastCheckedAt;
  final UpdateFailureStage? failedStage;
  final int attemptsCount;

  /// 各检测线路的失败原因（形如 `host: 原因`），用于失败时的诊断提示。
  final List<String> attempts;

  /// v0.1.1：自动测速过程与结果（逐线路状态、速率、延迟）。
  final List<RouteSpeedResult> routeResults;

  /// v0.1.1：本轮测速选中的最快线路 key（或指定线路）。
  final String? selectedRouteKey;

  const UpdateState({
    this.phase = UpdatePhase.idle,
    this.release,
    this.asset,
    this.error,
    this.progress,
    this.downloadedPath,
    this.mirrorKey,
    this.verified = false,
    this.message,
    this.lastCheckedAt,
    this.failedStage,
    this.attemptsCount = 0,
    this.attempts = const [],
    this.routeResults = const [],
    this.selectedRouteKey,
  });

  /// 首个失败线路的简短原因（≤120 字符），供失败状态面板展示。
  String get diagnosticText {
    if (attempts.isEmpty) return '';
    final first = attempts.first;
    return first.length > 120 ? '${first.substring(0, 120)}…' : first;
  }

  bool get busy =>
      phase == UpdatePhase.checking ||
      phase == UpdatePhase.speedTesting ||
      phase == UpdatePhase.downloading ||
      phase == UpdatePhase.verifying ||
      phase == UpdatePhase.installing;

  UpdateState copyWith({
    UpdatePhase? phase,
    UpdateRelease? release,
    UpdateAsset? asset,
    bool clearRelease = false,
    bool clearAsset = false,
    String? error,
    bool clearError = false,
    DownloadProgress? progress,
    bool clearProgress = false,
    String? downloadedPath,
    bool clearDownloadedPath = false,
    String? mirrorKey,
    bool? verified,
    String? message,
    bool clearMessage = false,
    DateTime? lastCheckedAt,
    UpdateFailureStage? failedStage,
    bool clearFailedStage = false,
    int? attemptsCount,
    List<String>? attempts,
    List<RouteSpeedResult>? routeResults,
    bool clearRouteResults = false,
    String? selectedRouteKey,
    bool clearSelectedRouteKey = false,
  }) {
    return UpdateState(
      phase: phase ?? this.phase,
      release: clearRelease ? null : (release ?? this.release),
      asset: clearAsset ? null : (asset ?? this.asset),
      error: clearError ? null : (error ?? this.error),
      progress: clearProgress ? null : (progress ?? this.progress),
      downloadedPath: clearDownloadedPath ? null : (downloadedPath ?? this.downloadedPath),
      mirrorKey: mirrorKey ?? this.mirrorKey,
      verified: verified ?? this.verified,
      message: clearMessage ? null : (message ?? this.message),
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      failedStage: clearFailedStage ? null : (failedStage ?? this.failedStage),
      attemptsCount: attemptsCount ?? this.attemptsCount,
      attempts: attempts ?? this.attempts,
      routeResults: clearRouteResults ? const [] : (routeResults ?? this.routeResults),
      selectedRouteKey:
          clearSelectedRouteKey ? null : (selectedRouteKey ?? this.selectedRouteKey),
    );
  }
}

final updateServiceProvider = Provider<UpdateService>((ref) {
  final service = UpdateService();
  ref.onDispose(service.dispose);
  return service;
});

final appInfoProvider = FutureProvider<AppInfo>((ref) async => AppInfoService.load());

/// 应用退出动作：Windows 应用更新后由替换脚本重启，默认走桌面壳层退出以清理托盘与窗口。
final updateExitAppProvider = Provider<Future<void> Function()>((ref) => () async {
      await DesktopShellService.instance.quit();
    });

final updateControllerProvider =
    NotifierProvider<UpdateController, UpdateState>(UpdateController.new);

class UpdateController extends Notifier<UpdateState> {
  Timer? _autoTimer;
  bool _autoScheduled = false;
  bool _cancelled = false;
  bool _checking = false;
  String? _lastGoodMirrorKey;

  @override
  UpdateState build() {
    ref.onDispose(() => _autoTimer?.cancel());
    return const UpdateState();
  }

  Future<AppInfo> _loadAppInfo() async {
    try {
      return await ref.read(appInfoProvider.future);
    } catch (_) {
      return AppInfoService.load();
    }
  }

  Future<Map<String, String>> _settings() async {
    final loaded = ref.read(settingsProvider).value;
    if (loaded != null && loaded.isNotEmpty) return loaded;
    try {
      return await AppDatabase.instance.allSettings();
    } catch (_) {
      return loaded ?? const {};
    }
  }

  Future<void> _saveGoodMirror(String key) async {
    _lastGoodMirrorKey = key;
    try {
      await AppDatabase.instance.setSetting('update_last_good_mirror', key);
    } catch (_) {}
  }

  /// 将设置中的线路策略下发给服务（版本检查不测速，下载时由服务并发测速）。
  void _configureRoutes(UpdateService service, Map<String, String> settings,
      {required bool enableSpeedTest}) {
    final mode = settings['update_route_mode'] ?? 'auto';
    final custom = settings['update_custom_route'];
    final prefer = (settings['update_prefer_mirrors'] ?? '1') != '0';
    service.configureRoutes(
      mode: mode,
      customPrefix: custom,
      preferMirrors: prefer,
      enableSpeedTest: enableSpeedTest,
    );
  }

  static String _routeLabel(String? key, {String? customPrefix}) =>
      routeLabelForKey(key, customPrefix: customPrefix);

  String? _activeCustomPrefix;

  void _onRouteTest(RouteSpeedResult result) {
    if (_cancelled) return;
    final list = List<RouteSpeedResult>.of(state.routeResults);
    final idx = list.indexWhere((e) => e.route.key == result.route.key);
    if (idx >= 0) {
      list[idx] = result;
    } else {
      list.add(result);
    }
    final testingNow = list.any((e) => e.status == RouteProbeStatus.testing);
    final doneCount = list.where((e) => e.status != RouteProbeStatus.testing).length;
    final selectedKey = result.selected ? result.route.key : state.selectedRouteKey;
    String? msg;
    if (testingNow) {
      msg = '正在测速线路 $doneCount/${list.length}…';
    } else if (selectedKey != null) {
      msg = '已选择线路：${_routeLabel(selectedKey, customPrefix: _activeCustomPrefix)}';
    }
    state = state.copyWith(
      phase: testingNow
          ? UpdatePhase.speedTesting
          : (state.phase == UpdatePhase.speedTesting ? UpdatePhase.downloading : state.phase),
      routeResults: list,
      selectedRouteKey: selectedKey,
      message: msg,
    );
  }

  /// 打开设置页后延迟自动检查（仅在 idle 状态触发一次）。
  void scheduleAutoCheck({Duration delay = const Duration(milliseconds: 1500)}) {
    if (_autoScheduled) return;
    _autoScheduled = true;
    _autoTimer?.cancel();
    _autoTimer = Timer(delay, () async {
      final settings = await _settings();
      if ((settings['auto_update_check'] ?? '1') == '0') return;
      if (state.phase == UpdatePhase.idle) {
        await checkForUpdate(silent: true);
      }
    });
  }

  Future<void> checkForUpdate({bool silent = false}) async {
    if (_checking || state.busy) return;
    _checking = true;
    state = state.copyWith(
      phase: UpdatePhase.checking,
      clearError: true,
      clearFailedStage: true,
      clearProgress: true,
      clearMessage: true,
    );
    try {
      final info = await _loadAppInfo();
      final settings = await _settings();
      final prefer = (settings['update_prefer_mirrors'] ?? '1') != '0';
      _activeCustomPrefix = normalizeCustomRoutePrefix(settings['update_custom_route'] ?? '');
      final service = ref.read(updateServiceProvider);
      _configureRoutes(service, settings, enableSpeedTest: false);
      final result = await service.checkForUpdate(
        appInfo: info,
        preferMirrors: prefer,
        lastGoodMirrorKey: _lastGoodMirrorKey ?? settings['update_last_good_mirror'],
        onGoodMirror: (key) => unawaited(_saveGoodMirror(key)),
      );
      final now = DateTime.now();
      if (!result.ok) {
        state = UpdateState(
          phase: UpdatePhase.error,
          error: result.error ?? '检查更新失败',
          lastCheckedAt: now,
          failedStage: UpdateFailureStage.check,
          attemptsCount: result.attempts.length,
          attempts: result.attempts,
        );
        return;
      }
      if (!result.hasUpdate) {
        state = UpdateState(
          phase: UpdatePhase.upToDate,
          release: result.release,
          lastCheckedAt: now,
          attemptsCount: result.attempts.length,
        );
      } else {
        state = UpdateState(
          phase: UpdatePhase.available,
          release: result.release,
          asset: result.asset,
          lastCheckedAt: now,
          attemptsCount: result.attempts.length,
        );
      }
    } catch (e) {
      state = UpdateState(
        phase: UpdatePhase.error,
        error: '检查更新失败：${_friendly(e)}',
        lastCheckedAt: DateTime.now(),
        failedStage: UpdateFailureStage.check,
      );
    } finally {
      _checking = false;
    }
  }

  /// 一键下载并安装：Windows 下载校验后准备替换脚本并重启；Android 下载校验后调起系统安装器。
  Future<void> downloadAndInstall() async {
    final release = state.release;
    final asset = state.asset;
    if (release == null || asset == null) return;
    if (state.phase == UpdatePhase.downloading || state.phase == UpdatePhase.verifying) return;
    _cancelled = false;
    final info = await _loadAppInfo();
    final settings = await _settings();
    final prefer = (settings['update_prefer_mirrors'] ?? '1') != '0';
    _activeCustomPrefix = normalizeCustomRoutePrefix(settings['update_custom_route'] ?? '');
    state = state.copyWith(
      phase: UpdatePhase.downloading,
      clearError: true,
      clearFailedStage: true,
      clearMessage: true,
      clearDownloadedPath: true,
      clearProgress: true,
      clearRouteResults: true,
      clearSelectedRouteKey: true,
      verified: false,
    );
    try {
      final service = ref.read(updateServiceProvider);
      _configureRoutes(service, settings, enableSpeedTest: true);
      service.onRouteTest = _onRouteTest;
      String tempRoot;
      try {
        tempRoot = (await getTemporaryDirectory()).path;
      } catch (_) {
        tempRoot = Directory.systemTemp.path;
      }
      final destDir = p.join(
        tempRoot,
        'sqtaks_downloads',
        '${release.tagName}_${info.platform.key}',
      );
      DownloadOutcome outcome;
      try {
        outcome = await service.downloadAsset(
          release: release,
          asset: asset,
          destinationDir: destDir,
          isCancelled: () => _cancelled,
          onProgress: (progress) {
            if (_cancelled) return;
            state = state.copyWith(phase: UpdatePhase.downloading, progress: progress);
          },
          onVerifying: () {
            if (_cancelled) return;
            state = state.copyWith(phase: UpdatePhase.verifying, message: '正在校验安装包 SHA-256…');
          },
          preferMirrors: prefer,
          lastGoodMirrorKey: _lastGoodMirrorKey ?? settings['update_last_good_mirror'],
          onGoodMirror: (key) => unawaited(_saveGoodMirror(key)),
        );
      } finally {
        service.onRouteTest = null;
      }
      if (_cancelled) {
        state = state.copyWith(
          phase: UpdatePhase.available,
          clearProgress: true,
          message: '已取消下载',
        );
        return;
      }
      state = state.copyWith(
        phase: UpdatePhase.readyToInstall,
        downloadedPath: outcome.filePath,
        mirrorKey: outcome.mirrorKey,
        verified: outcome.verified,
        clearProgress: true,
        message: outcome.verified
            ? '安装包已下载并通过 SHA-256 校验'
            : '安装包已下载（该发行版未提供校验摘要）',
      );
      await _startInstall(info, release, outcome.filePath);
    } on DownloadCancelledException {
      state = state.copyWith(
        phase: UpdatePhase.available,
        clearProgress: true,
        message: '已取消下载',
      );
    } catch (e) {
      state = state.copyWith(
        phase: UpdatePhase.error,
        error: '下载失败：${_friendly(e)}',
        failedStage: UpdateFailureStage.download,
        clearProgress: true,
      );
    }
  }

  Future<void> _startInstall(AppInfo info, UpdateRelease release, String path) async {
    if (info.platform == UpdatePlatform.windows) {
      state = state.copyWith(
        phase: UpdatePhase.installing,
        clearError: true,
        clearFailedStage: true,
        message: '正在准备替换安装并重启…',
      );
      try {
        final service = ref.read(updateServiceProvider);
        final exe = Platform.resolvedExecutable;
        final installDir = p.dirname(exe);
        final plan = await service.prepareWindowsUpdate(
          archivePath: path,
          release: release,
          installDir: installDir,
          exeName: p.basename(exe),
        );
        await service.launchWindowsUpdate(plan);
        state = state.copyWith(
          phase: UpdatePhase.installing,
          message: '即将退出并重启完成更新…',
        );
        await ref.read(updateExitAppProvider)();
      } catch (e) {
        state = state.copyWith(
          phase: UpdatePhase.error,
          error: '安装失败：${_friendly(e)}',
          failedStage: UpdateFailureStage.install,
        );
      }
    } else if (info.platform == UpdatePlatform.android) {
      await _installAndroid(path);
    } else {
      state = state.copyWith(
        phase: UpdatePhase.readyToInstall,
        message: state.verified ? '安装包已下载并校验，请按提示完成安装' : '安装包已下载，请按提示完成安装',
      );
    }
  }

  Future<void> _installAndroid(String path) async {
    state = state.copyWith(
      phase: UpdatePhase.installing,
      clearError: true,
      clearFailedStage: true,
      message: '正在调起系统安装程序…',
    );
    final service = ref.read(updateServiceProvider);
    final result = await service.installAndroidApk(path);
    switch (result) {
      case AndroidInstallResult.started:
        state = state.copyWith(
          phase: UpdatePhase.readyToInstall,
          message: '已打开系统安装界面，请确认安装新版本',
        );
      case AndroidInstallResult.permissionRequired:
        state = state.copyWith(
          phase: UpdatePhase.permissionRequired,
          message: '需要允许本应用安装未知应用，授权后请点击「重新安装」',
        );
      case AndroidInstallResult.failed:
        state = state.copyWith(
          phase: UpdatePhase.error,
          error: '无法调起系统安装程序，请确认已允许安装未知应用，或前往发行页手动下载',
          failedStage: UpdateFailureStage.install,
        );
    }
  }

  /// 已下载文件存在时直接重试安装，否则重新下载。
  Future<void> installDownloaded() async {
    final path = state.downloadedPath;
    final release = state.release;
    if (path == null || release == null || !File(path).existsSync()) {
      await downloadAndInstall();
      return;
    }
    final info = await _loadAppInfo();
    if (info.platform == UpdatePlatform.windows) {
      await _startInstall(info, release, path);
    } else if (info.platform == UpdatePlatform.android) {
      await _installAndroid(path);
    } else {
      final service = ref.read(updateServiceProvider);
      final opened = await service.openDownloadedLocation(path);
      state = state.copyWith(
        phase: UpdatePhase.readyToInstall,
        message: opened ? '已打开下载文件所在位置' : '已下载到：$path',
      );
    }
  }

  Future<void> retry() async {
    if (state.failedStage == UpdateFailureStage.install ||
        state.failedStage == UpdateFailureStage.download) {
      final path = state.downloadedPath;
      if (path != null && File(path).existsSync()) {
        await installDownloaded();
      } else if (state.release != null && state.asset != null) {
        await downloadAndInstall();
      } else {
        await checkForUpdate();
      }
    } else {
      await checkForUpdate();
    }
  }

  void cancelDownload() {
    if (state.phase == UpdatePhase.speedTesting ||
        state.phase == UpdatePhase.downloading ||
        state.phase == UpdatePhase.verifying) {
      _cancelled = true;
      state = state.copyWith(message: '正在取消下载…');
    }
  }

  Future<void> openReleasePage() async {
    final url = state.release?.releasePageUrl ?? kReleasePageLatest;
    await ref.read(updateServiceProvider).openUrl(url);
  }

  Future<void> openDownloadLocation() async {
    final path = state.downloadedPath;
    if (path == null) return;
    await ref.read(updateServiceProvider).openDownloadedLocation(path);
  }

  Future<void> openInstallPermissionSettings() async {
    final ok = await ref.read(updateServiceProvider).openAndroidInstallPermissionSettings();
    if (ok) {
      state = state.copyWith(message: '已打开授权页面，开启「允许安装未知应用」后返回并点击「重新安装」');
    }
  }

  String _friendly(Object e) {
    final s = e.toString();
    if (s.startsWith('Exception: ')) return s.substring('Exception: '.length);
    return s.length > 200 ? '${s.substring(0, 200)}…' : s;
  }
}
