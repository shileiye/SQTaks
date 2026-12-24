import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/github_update_service.dart';
import 'package:magic_schedule/core/update/update_controller.dart';
import 'package:magic_schedule/core/update/update_models.dart';

class _FakeSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => const {
        'auto_update_check': '0',
        'update_prefer_mirrors': '1',
      };
}

class _FakeUpdateService extends UpdateService {
  _FakeUpdateService() : super();

  final List<UpdateCheckResult> checkQueue = [];
  Future<DownloadOutcome> Function()? onDownload;
  AndroidInstallResult installResult = AndroidInstallResult.started;
  int launchWindowsCalls = 0;
  int openUrlCalls = 0;

  @override
  Future<UpdateCheckResult> checkForUpdate({
    required AppInfo appInfo,
    bool preferMirrors = true,
    String? lastGoodMirrorKey,
    void Function(String mirrorKey)? onGoodMirror,
  }) async {
    if (checkQueue.isEmpty) {
      return const UpdateCheckResult.error('network down');
    }
    return checkQueue.removeAt(0);
  }

  @override
  Future<DownloadOutcome> downloadAsset({
    required UpdateRelease release,
    required UpdateAsset asset,
    required String destinationDir,
    required bool Function() isCancelled,
    required void Function(DownloadProgress progress) onProgress,
    void Function()? onVerifying,
    bool preferMirrors = true,
    String? lastGoodMirrorKey,
    void Function(String mirrorKey)? onGoodMirror,
  }) async {
    final handler = onDownload;
    if (handler != null) return handler();
    final path = '${Directory.systemTemp.path}/sqtaks_test_${DateTime.now().microsecondsSinceEpoch}.zip';
    File(path).writeAsStringSync('zipdata');
    onProgress(DownloadProgress(
      received: 50,
      total: 100,
      bytesPerSecond: 1024,
      currentUrl: 'https://gh-proxy.org/https://github.com/x/app.zip',
      attemptIndex: 0,
      attemptCount: 8,
    ));
    onVerifying?.call();
    onGoodMirror?.call('https://gh-proxy.org/');
    return DownloadOutcome(
      filePath: path,
      asset: asset,
      verified: true,
      verifiedSha256: asset.sha256Hex,
      mirrorKey: 'https://gh-proxy.org/',
      usedUrl: 'https://gh-proxy.org/https://github.com/x/app.zip',
    );
  }

  @override
  Future<AndroidInstallResult> installAndroidApk(String filePath) async => installResult;

  @override
  Future<WindowsApplyPlan> prepareWindowsUpdate({
    required String archivePath,
    required UpdateRelease release,
    required String installDir,
    required String exeName,
    int? currentPid,
    String? workDirOverride,
  }) async {
    return WindowsApplyPlan(
      stagingDir: '/tmp/staging',
      installDir: installDir,
      scriptPath: '/tmp/apply_update.ps1',
      logPath: '/tmp/apply_update.log',
      exePath: '$installDir/$exeName',
      version: release.version.toString(),
    );
  }

  @override
  Future<void> launchWindowsUpdate(WindowsApplyPlan plan) async {
    launchWindowsCalls++;
  }

  @override
  Future<bool> openUrl(String url) async {
    openUrlCalls++;
    return true;
  }
}

const _windowsInfo = AppInfo(version: '0.0.6', buildNumber: '6', platform: UpdatePlatform.windows);
const _androidInfo = AppInfo(version: '0.0.6', buildNumber: '6', platform: UpdatePlatform.android);

UpdateRelease _release() => UpdateRelease(
      version: AppVersion.tryParse('0.0.7')!,
      tagName: 'v0.0.7',
      title: '神奇日程管理 v0.0.7',
      notes: '更新说明',
      releasePageUrl: 'https://github.com/shileiye/SQTaks/releases/tag/v0.0.7',
      assets: const [
        UpdateAsset(
          name: 'SQTaks-v0.0.7-windows-x64.zip',
          url: 'https://github.com/shileiye/SQTaks/releases/download/v0.0.7/SQTaks-v0.0.7-windows-x64.zip',
          size: 100,
          sha256Hex: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        ),
      ],
    );

UpdateAsset _asset() => _release().assets.first;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(ProviderContainer, _FakeUpdateService, List<int>)> makeContainer(AppInfo info) async {
    final fake = _FakeUpdateService();
    final exits = <int>[];
    final container = ProviderContainer(overrides: [
      settingsProvider.overrideWith(_FakeSettings.new),
      appInfoProvider.overrideWith((ref) async => info),
      updateServiceProvider.overrideWithValue(fake),
      updateExitAppProvider.overrideWithValue(() async => exits.add(1)),
    ]);
    addTearDown(container.dispose);
    await container.read(settingsProvider.future);
    return (container, fake, exits);
  }

  test('检查更新：发现新版本 / 已是最新 / 检查失败', () async {
    final (container, fake, _) = await makeContainer(_windowsInfo);
    final controller = container.read(updateControllerProvider.notifier);

    final available = UpdateCheckResult(
      ok: true,
      hasUpdate: true,
      release: _release(),
      asset: _asset(),
      installSupported: true,
    );
    fake.checkQueue.add(available);
    await controller.checkForUpdate();
    var state = container.read(updateControllerProvider);
    expect(state.phase, UpdatePhase.available);
    expect(state.release!.version.toString(), '0.0.7');
    expect(state.asset!.name, 'SQTaks-v0.0.7-windows-x64.zip');

    fake.checkQueue.add(UpdateCheckResult(
      ok: true,
      hasUpdate: false,
      release: _release(),
    ));
    await controller.checkForUpdate();
    state = container.read(updateControllerProvider);
    expect(state.phase, UpdatePhase.upToDate);

    await controller.checkForUpdate(); // 队列空 -> error
    state = container.read(updateControllerProvider);
    expect(state.phase, UpdatePhase.error);
    expect(state.failedStage, UpdateFailureStage.check);
    expect(state.error, contains('network down'));
  });

  test('Windows：下载→校验→准备替换脚本→启动脚本→退出应用', () async {
    final (container, fake, exits) = await makeContainer(_windowsInfo);
    final controller = container.read(updateControllerProvider.notifier);
    fake.checkQueue.add(UpdateCheckResult(
      ok: true,
      hasUpdate: true,
      release: _release(),
      asset: _asset(),
      installSupported: true,
    ));
    await controller.checkForUpdate();
    await controller.downloadAndInstall();
    final state = container.read(updateControllerProvider);
    expect(state.phase, UpdatePhase.installing);
    expect(state.verified, isTrue);
    expect(state.mirrorKey, 'https://gh-proxy.org/');
    expect(fake.launchWindowsCalls, 1);
    expect(exits.length, 1);
    expect(state.message, contains('即将退出并重启'));
  });

  test('Android：下载后调起安装器；缺少权限进入 permissionRequired，授权后重试成功', () async {
    final (container, fake, exits) = await makeContainer(_androidInfo);
    final controller = container.read(updateControllerProvider.notifier);
    final asset = const UpdateAsset(
      name: 'SQTaks-v0.0.7-android.apk',
      url: 'https://github.com/shileiye/SQTaks/releases/download/v0.0.7/SQTaks-v0.0.7-android.apk',
      size: 100,
    );
    fake.checkQueue.add(UpdateCheckResult(
      ok: true,
      hasUpdate: true,
      release: _release(),
      asset: asset,
      installSupported: true,
    ));
    await controller.checkForUpdate();
    fake.installResult = AndroidInstallResult.permissionRequired;
    await controller.downloadAndInstall();
    var state = container.read(updateControllerProvider);
    expect(state.phase, UpdatePhase.permissionRequired);
    expect(state.message, contains('安装未知应用'));
    expect(exits, isEmpty);

    fake.installResult = AndroidInstallResult.started;
    await controller.installDownloaded();
    state = container.read(updateControllerProvider);
    expect(state.phase, UpdatePhase.readyToInstall);
    expect(state.message, contains('系统安装界面'));
  });

  test('取消下载回到可重试状态；下载失败进入 error 并可重试', () async {
    final (container, fake, _) = await makeContainer(_windowsInfo);
    final controller = container.read(updateControllerProvider.notifier);
    fake.checkQueue.add(UpdateCheckResult(
      ok: true,
      hasUpdate: true,
      release: _release(),
      asset: _asset(),
      installSupported: true,
    ));
    await controller.checkForUpdate();

    fake.onDownload = () async {
      throw const DownloadCancelledException();
    };
    await controller.downloadAndInstall();
    var state = container.read(updateControllerProvider);
    expect(state.phase, UpdatePhase.available);
    expect(state.message, '已取消下载');

    fake.onDownload = () async {
      throw const UpdateException('所有下载线路均失败（已尝试 9 条）');
    };
    await controller.downloadAndInstall();
    state = container.read(updateControllerProvider);
    expect(state.phase, UpdatePhase.error);
    expect(state.failedStage, UpdateFailureStage.download);
    expect(state.error, contains('所有下载线路均失败'));
    expect(state.release, isNotNull);
  });

  test('打开release页调用服务；取消下载标记取消状态', () async {
    final (container, fake, _) = await makeContainer(_windowsInfo);
    final controller = container.read(updateControllerProvider.notifier);
    await controller.openReleasePage();
    expect(fake.openUrlCalls, 1);

    fake.checkQueue.add(UpdateCheckResult(
      ok: true,
      hasUpdate: true,
      release: _release(),
      asset: _asset(),
      installSupported: true,
    ));
    await controller.checkForUpdate();
    fake.onDownload = () async {
      final completer = Completer<DownloadOutcome>();
      // 模拟下载进行中：由取消标志触发的异常路径已由 cancelDownload 验证
      Future<void>.delayed(const Duration(milliseconds: 10), () {
        completer.completeError(const DownloadCancelledException());
      });
      // 让控制器先进入 downloading 状态再取消
      Future<void>.delayed(const Duration(milliseconds: 1), controller.cancelDownload);
      return completer.future;
    };
    await controller.downloadAndInstall();
    final state = container.read(updateControllerProvider);
    expect(state.phase, UpdatePhase.available);
    expect(state.message, '已取消下载');
  });
}
