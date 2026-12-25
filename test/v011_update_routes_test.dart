import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/github_update_service.dart';
import 'package:magic_schedule/core/update/update_controller.dart';
import 'package:magic_schedule/core/update/update_mirrors.dart';
import 'package:magic_schedule/core/update/update_models.dart';
import 'package:magic_schedule/core/update/update_routes.dart';

class _FakeHttpClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;
  final List<http.BaseRequest> requests = [];
  _FakeHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return handler(request);
  }
}

http.StreamedResponse _bytesResponse(
  List<int> bytes, {
  int status = 200,
  Duration chunkDelay = Duration.zero,
  int chunkSize = 8,
}) {
  Stream<List<int>> stream;
  if (chunkDelay == Duration.zero) {
    stream = Stream.value(bytes);
  } else {
    final controller = StreamController<List<int>>();
    Future<void>(() async {
      for (var i = 0; i < bytes.length; i += chunkSize) {
        await Future<void>.delayed(chunkDelay);
        final end = i + chunkSize > bytes.length ? bytes.length : i + chunkSize;
        controller.add(bytes.sublist(i, end));
      }
      await controller.close();
    });
    stream = controller.stream;
  }
  return http.StreamedResponse(stream, status, contentLength: bytes.length);
}

UpdateRelease _release(String fileName, List<int> bytes, String sha) => UpdateRelease(
      version: AppVersion.tryParse('0.1.2')!,
      tagName: 'v0.1.2',
      title: 'v0.1.2',
      notes: '',
      releasePageUrl: 'https://github.com/shileiye/SQTaks/releases/tag/v0.1.2',
      assets: [
        UpdateAsset(
          name: fileName,
          url: 'https://github.com/shileiye/SQTaks/releases/download/v0.1.2/$fileName',
          size: bytes.length,
          sha256Hex: sha,
        ),
      ],
    );

class _FakeSettings extends SettingsNotifier {
  _FakeSettings(this.values);
  final Map<String, String> values;
  @override
  Future<Map<String, String>> build() async => values;
}

void main() {
  group('v0.1.1 更新线路模型与自定义前缀校验', () {
    test('内置线路包含镜像与直连，自定义线路校验/规范化', () {
      final builtin = builtinRoutes();
      expect(builtin.length, kAssetMirrorPrefixes.length + 1);
      expect(builtin.last.isDirect, isTrue);
      expect(builtin.first.prefix, kAssetMirrorPrefixes.first);

      expect(normalizeCustomRoutePrefix('mirror.example.com'), 'https://mirror.example.com/');
      expect(normalizeCustomRoutePrefix(' https://mirror.example.com/api '), 'https://mirror.example.com/api/');
      expect(normalizeCustomRoutePrefix('http://127.0.0.1:8080/'), 'http://127.0.0.1:8080/');
      expect(normalizeCustomRoutePrefix('ftp://mirror.example.com'), isNull);
      expect(normalizeCustomRoutePrefix('https://mirror.example.com/?a=1'), isNull);
      expect(normalizeCustomRoutePrefix('not a url'), isNull);
      expect(normalizeCustomRoutePrefix(''), isNull);
    });

    test('设置解析：自动/直连/指定镜像/自定义/无效回退，摘要文案正确', () {
      final auto = UpdateRouteSelection.fromSettings(const {});
      expect(auto.isAuto, isTrue);
      expect(auto.summaryLabel, '自动测速（最快）');
      expect(auto.autoRoutes.first.isDirect, isFalse);
      expect(auto.autoRoutes.last.isDirect, isTrue);

      final direct = UpdateRouteSelection.fromSettings(const {'update_route_mode': 'direct'});
      expect(direct.explicitRoute?.isDirect, isTrue);
      expect(direct.summaryLabel, '指定线路 · GitHub 直连');

      final mirror = UpdateRouteSelection.fromSettings({
        'update_route_mode': kAssetMirrorPrefixes[1],
      });
      expect(mirror.explicitRoute?.prefix, kAssetMirrorPrefixes[1]);
      expect(mirror.summaryLabel, contains('指定线路'));

      final custom = UpdateRouteSelection.fromSettings({
        'update_route_mode': 'custom',
        'update_custom_route': 'https://mirror.example.com/',
      });
      expect(custom.explicitRoute?.kind, UpdateRouteKind.custom);
      expect(custom.summaryLabel, contains('自定义线路'));
      expect(custom.summaryLabel, contains('mirror.example.com'));

      final autoWithCustom = UpdateRouteSelection.fromSettings({
        'update_route_mode': 'auto',
        'update_custom_route': 'mirror.example.com',
      });
      expect(autoWithCustom.autoRoutes.any((r) => r.kind == UpdateRouteKind.custom), isTrue);

      final invalid = UpdateRouteSelection.fromSettings({
        'update_route_mode': 'custom',
        'update_custom_route': 'ftp://bad',
      });
      expect(invalid.isAuto, isTrue, reason: '自定义地址无效时回退自动测速');
    });

    test('线路名称解析', () {
      expect(routeLabelForKey('direct'), 'GitHub 直连');
      expect(routeLabelForKey('custom'), '自定义线路');
      expect(routeLabelForKey(kAssetMirrorPrefixes.first), isNotEmpty);
    });
  });

  group('v0.1.1 下载前并发测速并选择最快线路', () {
    final assetBytes = List<int>.generate(2048, (i) => i % 251);
    final sha = sha256.convert(assetBytes).toString();
    final fastest = kAssetMirrorPrefixes[0];
    final second = kAssetMirrorPrefixes[1];
    final slow = kAssetMirrorPrefixes[2];

    test('测速全部线路：事件完整，最快线路用于下载', () async {
      final client = _FakeHttpClient((req) async {
        final url = req.url.toString();
        final isProbe = req.headers['Range'] != null;
        if (url.startsWith(fastest)) {
          return isProbe
              ? _bytesResponse(assetBytes.sublist(0, 128), chunkDelay: const Duration(milliseconds: 1))
              : _bytesResponse(assetBytes);
        }
        if (url.startsWith(second)) {
          return isProbe
              ? _bytesResponse(assetBytes.sublist(0, 128), chunkDelay: const Duration(milliseconds: 6))
              : _bytesResponse(assetBytes);
        }
        if (url.startsWith(slow)) {
          return isProbe
              ? _bytesResponse(assetBytes.sublist(0, 128), chunkDelay: const Duration(milliseconds: 18))
              : _bytesResponse(assetBytes);
        }
        return _bytesResponse(const [], status: 503);
      });
      final events = <RouteSpeedResult>[];
      final service = UpdateService(
        client: client,
        speedTestBytes: 128,
        speedTestTimeout: const Duration(seconds: 2),
      );
      addTearDown(service.dispose);
      service.onRouteTest = events.add;
      service.configureRoutes(mode: 'auto', enableSpeedTest: true);
      final temp = Directory.systemTemp.createTempSync('sqtaks_v011_dl_');
      addTearDown(() {
        try {
          temp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final outcome = await service.downloadAsset(
        release: _release('SQTaks-v0.1.2-windows-x64.zip', assetBytes, sha),
        asset: _release('SQTaks-v0.1.2-windows-x64.zip', assetBytes, sha).assets.first,
        destinationDir: temp.path,
        isCancelled: () => false,
        onProgress: (_) {},
      );
      expect(outcome.mirrorKey, fastest);
      expect(outcome.verified, isTrue);
      expect(File(outcome.filePath).lengthSync(), assetBytes.length);

      expect(events.any((e) => e.status == RouteProbeStatus.testing), isTrue);
      final selected = events.where((e) => e.selected).toList();
      expect(selected.length, 1);
      expect(selected.first.route.prefix, fastest);
      final okEvents = events.where((e) => e.status == RouteProbeStatus.success).toList();
      expect(okEvents.map((e) => e.route.prefix), containsAll([fastest, second, slow]));
      final fastestSpeed = okEvents.firstWhere((e) => e.route.prefix == fastest).speedBytesPerSecond!;
      final slowSpeed = okEvents.firstWhere((e) => e.route.prefix == slow).speedBytesPerSecond!;
      expect(fastestSpeed, greaterThan(slowSpeed));
      expect(events.any((e) => e.status == RouteProbeStatus.failed), isTrue);
      // 每条线路都收到过带 Range 的测速请求
      expect(client.requests.where((r) => r.headers['Range'] != null).length,
          greaterThanOrEqualTo(kAssetMirrorPrefixes.length + 1));
    });

    test('最快线路测速成功后下载失败：按速度顺序自动切换次快线路', () async {
      final client = _FakeHttpClient((req) async {
        final url = req.url.toString();
        final isProbe = req.headers['Range'] != null;
        if (url.startsWith(fastest)) {
          if (!isProbe) return _bytesResponse(const [], status: 500);
          return _bytesResponse(assetBytes.sublist(0, 128), chunkDelay: const Duration(milliseconds: 1));
        }
        if (url.startsWith(second)) {
          return isProbe
              ? _bytesResponse(assetBytes.sublist(0, 128), chunkDelay: const Duration(milliseconds: 5))
              : _bytesResponse(assetBytes);
        }
        return _bytesResponse(const [], status: 503);
      });
      final service = UpdateService(
        client: client,
        speedTestBytes: 128,
        speedTestTimeout: const Duration(seconds: 2),
      );
      addTearDown(service.dispose);
      service.configureRoutes(mode: 'auto', enableSpeedTest: true);
      final temp = Directory.systemTemp.createTempSync('sqtaks_v011_fb_');
      addTearDown(() {
        try {
          temp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final asset = UpdateAsset(
        name: 'SQTaks-v0.1.2-windows-x64.zip',
        url: 'https://github.com/shileiye/SQTaks/releases/download/v0.1.2/SQTaks-v0.1.2-windows-x64.zip',
        size: assetBytes.length,
        sha256Hex: sha,
      );
      final outcome = await service.downloadAsset(
        release: _release(asset.name, assetBytes, sha),
        asset: asset,
        destinationDir: temp.path,
        isCancelled: () => false,
        onProgress: (_) {},
      );
      expect(outcome.mirrorKey, second);
      expect(File(outcome.filePath).existsSync(), isTrue);
    });

    test('用户指定自定义线路：只走该线路、不触发测速事件', () async {
      const custom = 'https://mirror.example.com/';
      final client = _FakeHttpClient((req) async {
        if (req.url.toString().startsWith(custom)) return _bytesResponse(assetBytes);
        return _bytesResponse(const [], status: 500);
      });
      final events = <RouteSpeedResult>[];
      final service = UpdateService(client: client, speedTestBytes: 128);
      addTearDown(service.dispose);
      service.onRouteTest = events.add;
      service.configureRoutes(
        mode: 'custom',
        customPrefix: 'mirror.example.com',
        enableSpeedTest: true,
      );
      expect(service.routeSelection.summaryLabel, contains('mirror.example.com'));
      final temp = Directory.systemTemp.createTempSync('sqtaks_v011_custom_');
      addTearDown(() {
        try {
          temp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final asset = UpdateAsset(
        name: 'SQTaks-v0.1.2-windows-x64.zip',
        url: 'https://github.com/shileiye/SQTaks/releases/download/v0.1.2/SQTaks-v0.1.2-windows-x64.zip',
        size: assetBytes.length,
        sha256Hex: sha,
      );
      final outcome = await service.downloadAsset(
        release: _release(asset.name, assetBytes, sha),
        asset: asset,
        destinationDir: temp.path,
        isCancelled: () => false,
        onProgress: (_) {},
      );
      expect(events, isEmpty);
      expect(outcome.mirrorKey, custom);
      expect(outcome.usedUrl, '$custom${asset.url}');
      expect(client.requests.length, 1, reason: '指定线路不做测速、不做多线路切换');
    });

    test('指定镜像线路全部失败：只尝试该线路并抛出明确错误', () async {
      final client = _FakeHttpClient((req) async => _bytesResponse(const [], status: 503));
      final service = UpdateService(client: client);
      addTearDown(service.dispose);
      service.configureRoutes(mode: second, enableSpeedTest: true);
      final temp = Directory.systemTemp.createTempSync('sqtaks_v011_fail_');
      addTearDown(() {
        try {
          temp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final asset = UpdateAsset(
        name: 'SQTaks-v0.1.2-windows-x64.zip',
        url: 'https://github.com/shileiye/SQTaks/releases/download/v0.1.2/SQTaks-v0.1.2-windows-x64.zip',
        size: assetBytes.length,
        sha256Hex: sha,
      );
      await expectLater(
        service.downloadAsset(
          release: _release(asset.name, assetBytes, sha),
          asset: asset,
          destinationDir: temp.path,
          isCancelled: () => false,
          onProgress: (_) {},
        ),
        throwsA(isA<UpdateException>()),
      );
      expect(client.requests.every((r) => r.url.toString().startsWith(second)), isTrue);
    });

    test('自动模式全部线路测速失败：给出测速失败错误', () async {
      final client = _FakeHttpClient((req) async => _bytesResponse(const [], status: 502));
      final service = UpdateService(
        client: client,
        speedTestBytes: 64,
        speedTestTimeout: const Duration(seconds: 2),
      );
      addTearDown(service.dispose);
      service.configureRoutes(mode: 'auto', enableSpeedTest: true);
      final temp = Directory.systemTemp.createTempSync('sqtaks_v011_allfail_');
      addTearDown(() {
        try {
          temp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final asset = UpdateAsset(
        name: 'SQTaks-v0.1.2-windows-x64.zip',
        url: 'https://github.com/shileiye/SQTaks/releases/download/v0.1.2/SQTaks-v0.1.2-windows-x64.zip',
        size: assetBytes.length,
        sha256Hex: sha,
      );
      await expectLater(
        service.downloadAsset(
          release: _release(asset.name, assetBytes, sha),
          asset: asset,
          destinationDir: temp.path,
          isCancelled: () => false,
          onProgress: (_) {},
        ),
        throwsA(
          isA<UpdateException>().having((e) => e.message, 'message', contains('所有线路测速失败')),
        ),
      );
    });
  });

  group('v0.1.1 更新控制器：测速状态映射与线路设置下发', () {
    test('下载过程映射测速事件、标记最快线路并持久化选中结果', () async {
      final exits = <int>[];
      final asset = UpdateAsset(
        name: 'SQTaks-v0.1.2-windows-x64.zip',
        url: 'https://github.com/shileiye/SQTaks/releases/download/v0.1.2/SQTaks-v0.1.2-windows-x64.zip',
        size: 100,
        sha256Hex: 'a' * 64,
      );
      final release = UpdateRelease(
        version: AppVersion.tryParse('0.1.2')!,
        tagName: 'v0.1.2',
        title: 'v0.1.2',
        notes: '',
        releasePageUrl: 'https://github.com/shileiye/SQTaks/releases/tag/v0.1.2',
        assets: [asset],
      );
      final fakeWithCheck = _CheckFakeService(release, asset);
      final c2 = ProviderContainer(overrides: [
        settingsProvider.overrideWith(
          () => _FakeSettings(const {
            'auto_update_check': '0',
            'update_prefer_mirrors': '1',
            'update_route_mode': 'auto',
          }),
        ),
        appInfoProvider.overrideWith((ref) async =>
            const AppInfo(version: '0.1.1', buildNumber: '2', platform: UpdatePlatform.windows)),
        updateServiceProvider.overrideWithValue(fakeWithCheck),
        updateExitAppProvider.overrideWithValue(() async => exits.add(1)),
      ]);
      addTearDown(c2.dispose);
      await c2.read(settingsProvider.future);
      final ctrl = c2.read(updateControllerProvider.notifier);
      await ctrl.checkForUpdate();
      await ctrl.downloadAndInstall();
      final state = c2.read(updateControllerProvider);
      expect(fakeWithCheck.downloadCalls, 1);
      expect(state.selectedRouteKey, kAssetMirrorPrefixes[0]);
      expect(state.routeResults.length, 1);
      expect(state.routeResults.first.selected, isTrue);
      expect(state.routeResults.first.status, RouteProbeStatus.success);
      expect(state.mirrorKey, kAssetMirrorPrefixes[0]);
      expect(state.phase, UpdatePhase.installing);
      expect(state.message, contains('退出并重启'));
      // 路由设置已下发（自动模式）
      expect(fakeWithCheck.routeSelection.isAuto, isTrue);
    });

    test('下载时把指定线路/自定义线路设置下发给服务', () async {
      final asset = UpdateAsset(
        name: 'SQTaks-v0.1.2-windows-x64.zip',
        url: 'https://github.com/shileiye/SQTaks/releases/download/v0.1.2/SQTaks-v0.1.2-windows-x64.zip',
        size: 100,
        sha256Hex: 'a' * 64,
      );
      final release = UpdateRelease(
        version: AppVersion.tryParse('0.1.2')!,
        tagName: 'v0.1.2',
        title: 'v0.1.2',
        notes: '',
        releasePageUrl: 'https://github.com/shileiye/SQTaks/releases/tag/v0.1.2',
        assets: [asset],
      );
      final fake = _CheckFakeService(release, asset);
      final exits = <int>[];
      final container = ProviderContainer(overrides: [
        settingsProvider.overrideWith(
          () => _FakeSettings(const {
            'auto_update_check': '0',
            'update_prefer_mirrors': '1',
            'update_route_mode': 'custom',
            'update_custom_route': 'mirror.example.com',
          }),
        ),
        appInfoProvider.overrideWith((ref) async =>
            const AppInfo(version: '0.1.1', buildNumber: '2', platform: UpdatePlatform.windows)),
        updateServiceProvider.overrideWithValue(fake),
        updateExitAppProvider.overrideWithValue(() async => exits.add(1)),
      ]);
      addTearDown(container.dispose);
      await container.read(settingsProvider.future);
      final ctrl = container.read(updateControllerProvider.notifier);
      await ctrl.checkForUpdate();
      expect(fake.routeSelection.mode, 'custom');
      await ctrl.downloadAndInstall();
      expect(fake.routeSelection.explicitRoute?.prefix, 'https://mirror.example.com/');
      expect(fake.lastConfigureSpeedTest, isTrue);
    });
  });
}

/// 可返回固定检查结果的测试服务，下载时像真实服务一样触发测速事件。
class _CheckFakeService extends UpdateService {
  _CheckFakeService(this.release, this.asset);
  final UpdateRelease release;
  final UpdateAsset asset;
  int downloadCalls = 0;
  bool? lastConfigureSpeedTest;

  @override
  void configureRoutes({
    String mode = 'auto',
    String? customPrefix,
    bool preferMirrors = true,
    bool enableSpeedTest = true,
  }) {
    super.configureRoutes(
      mode: mode,
      customPrefix: customPrefix,
      preferMirrors: preferMirrors,
      enableSpeedTest: enableSpeedTest,
    );
    if (enableSpeedTest) lastConfigureSpeedTest = true;
  }

  @override
  Future<UpdateCheckResult> checkForUpdate({
    required AppInfo appInfo,
    bool preferMirrors = true,
    String? lastGoodMirrorKey,
    void Function(String mirrorKey)? onGoodMirror,
  }) async {
    return UpdateCheckResult(
      ok: true,
      hasUpdate: true,
      release: release,
      asset: asset,
      installSupported: true,
    );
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
    downloadCalls++;
    final fastest = mirrorRoute(kAssetMirrorPrefixes[0]);
    onRouteTest?.call(RouteSpeedResult(route: fastest, status: RouteProbeStatus.testing));
    onRouteTest?.call(RouteSpeedResult(
      route: fastest,
      status: RouteProbeStatus.success,
      speedBytesPerSecond: 8 * 1024 * 1024,
      latencyMs: 90,
      selected: true,
    ));
    onProgress(DownloadProgress(
      received: 100,
      total: 100,
      bytesPerSecond: 1024,
      currentUrl: '${fastest.prefix}${asset.url}',
      attemptIndex: 0,
      attemptCount: 1,
    ));
    onVerifying?.call();
    final path = '${Directory.systemTemp.path}/sqtaks_v011_ctrl_${DateTime.now().microsecondsSinceEpoch}.zip';
    File(path).writeAsStringSync('zip');
    return DownloadOutcome(
      filePath: path,
      asset: asset,
      verified: true,
      verifiedSha256: asset.sha256Hex,
      mirrorKey: fastest.key,
      usedUrl: '${fastest.prefix}${asset.url}',
    );
  }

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
      parentPid: currentPid,
    );
  }

  @override
  Future<void> launchWindowsUpdate(WindowsApplyPlan plan) async {}
}
