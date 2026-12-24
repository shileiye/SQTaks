import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/github_update_service.dart';
import 'package:magic_schedule/core/update/update_controller.dart';
import 'package:magic_schedule/core/update/update_models.dart';
import 'package:magic_schedule/features/settings/update_section.dart';

class _FakeSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => const {
        'auto_update_check': '0',
        'update_prefer_mirrors': '1',
        'theme_id': 'clear_sky',
        'brightness': 'light',
        'week_start': '1',
      };
}

class _FakeService extends UpdateService {
  _FakeService() : super();
  UpdateCheckResult checkResult = const UpdateCheckResult.error('network down');
  Completer<void>? downloadGate;
  int checkCalls = 0;

  @override
  Future<UpdateCheckResult> checkForUpdate({
    required AppInfo appInfo,
    bool preferMirrors = true,
    String? lastGoodMirrorKey,
    void Function(String mirrorKey)? onGoodMirror,
  }) async {
    checkCalls++;
    return checkResult;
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
    onProgress(DownloadProgress(
      received: 50 * 1024 * 1024,
      total: 100 * 1024 * 1024,
      bytesPerSecond: 2 * 1024 * 1024,
      currentUrl: 'https://gh-proxy.org/https://github.com/shileiye/SQTaks/releases/download/v0.0.7/x.zip',
      attemptIndex: 0,
      attemptCount: 8,
    ));
    if (downloadGate != null) await downloadGate!.future;
    if (isCancelled()) throw const DownloadCancelledException();
    final path = '${Directory.systemTemp.path}/sqtaks_widget_${DateTime.now().microsecondsSinceEpoch}.zip';
    File(path).writeAsStringSync('x');
    return DownloadOutcome(
      filePath: path,
      asset: asset,
      verified: true,
      verifiedSha256: asset.sha256Hex,
      mirrorKey: 'https://gh-proxy.org/',
      usedUrl: 'https://gh-proxy.org/x.zip',
    );
  }
}

UpdateCheckResult _availableCheck() => UpdateCheckResult(
      ok: true,
      hasUpdate: true,
      release: UpdateRelease(
        version: AppVersion.tryParse('0.0.7')!,
        tagName: 'v0.0.7',
        title: '神奇日程管理 v0.0.7',
        notes: '## v0.0.7\n- 修复问题A\n- 支持自动更新',
        releasePageUrl: 'https://github.com/shileiye/SQTaks/releases/tag/v0.0.7',
        publishedAt: DateTime.utc(2026, 12, 25, 1),
        assets: const [
          UpdateAsset(
            name: 'SQTaks-v0.0.7-windows-x64.zip',
            url: 'https://github.com/shileiye/SQTaks/releases/download/v0.0.7/SQTaks-v0.0.7-windows-x64.zip',
            size: 15 * 1024 * 1024,
            sha256Hex: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          ),
        ],
      ),
      asset: const UpdateAsset(
        name: 'SQTaks-v0.0.7-windows-x64.zip',
        url: 'https://github.com/shileiye/SQTaks/releases/download/v0.0.7/SQTaks-v0.0.7-windows-x64.zip',
        size: 15 * 1024 * 1024,
        sha256Hex: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      ),
      installSupported: true,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('sqtaks_update_widget_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
  });

  Future<_FakeService> pumpSection(WidgetTester tester,
      {AppInfo info =
          const AppInfo(version: '0.0.6', buildNumber: '6', platform: UpdatePlatform.windows)}) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = _FakeService();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        appInfoProvider.overrideWith((ref) async => info),
        updateServiceProvider.overrideWithValue(fake),
        updateExitAppProvider.overrideWithValue(() async {}),
      ],
      child: MaterialApp(
        theme: AppTheme.build('clear_sky', ThemeMode.light),
        home: const Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: UpdateSection(),
          ),
        ),
      ),
    ));
    await tester.pump();
    return fake;
  }

  testWidgets('关于与更新：展示版本/构建/运行平台与默认状态', (tester) async {
    await pumpSection(tester);
    expect(find.text('关于与更新'), findsOneWidget);
    expect(find.text('当前版本 v0.0.6（构建 6）'), findsOneWidget);
    expect(find.text('Windows x64'), findsOneWidget);
    expect(find.text('尚未检查更新'), findsOneWidget);
    expect(find.byKey(const Key('update-check-button')), findsOneWidget);
    expect(find.text('打开设置页时自动检查更新'), findsOneWidget);
    expect(find.text('优先使用国内加速线路'), findsOneWidget);
    expect(find.textContaining('SHA-256'), findsWidgets);
  });

  testWidgets('检查更新：发现新版本展示说明、下载按钮与发行页入口', (tester) async {
    final fake = await pumpSection(tester);
    fake.checkResult = _availableCheck();
    await tester.tap(find.byKey(const Key('update-check-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(find.text('发现新版本 v0.0.7'), findsOneWidget);
    expect(find.textContaining('当前 v0.0.6 → 最新 v0.0.7'), findsOneWidget);
    expect(find.textContaining('15.00 MB'), findsOneWidget);
    expect(find.textContaining('修复问题A'), findsOneWidget);
    expect(find.byKey(const Key('update-download-button')), findsOneWidget);
    expect(find.byKey(const Key('update-release-page')), findsOneWidget);
    expect(find.text('下载并安装'), findsOneWidget);
  });

  testWidgets('下载进度展示与取消下载回到可重试状态', (tester) async {
    final fake = await pumpSection(tester);
    fake.checkResult = _availableCheck();
    await tester.tap(find.byKey(const Key('update-check-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    fake.downloadGate = Completer<void>();
    await tester.tap(find.byKey(const Key('update-download-button')));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('正在下载 v0.0.7…'), findsOneWidget);
    expect(find.textContaining('50%'), findsOneWidget);
    expect(find.textContaining('50.00 MB / 100.00 MB'), findsOneWidget);
    expect(find.textContaining('2.0 MB/s'), findsOneWidget);
    expect(find.textContaining('gh-proxy.org'), findsOneWidget);
    expect(find.byKey(const Key('update-cancel-button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('update-cancel-button')));
    await tester.pump();
    fake.downloadGate!.complete();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.textContaining('已取消下载'), findsOneWidget);
    expect(find.byKey(const Key('update-download-button')), findsOneWidget);
  });

  testWidgets('检查失败展示错误原因、尝试线路数与重试/手动下载入口', (tester) async {
    final fake = await pumpSection(tester);
    fake.checkResult = const UpdateCheckResult.error('无法连接 GitHub 或所有加速线路，请检查网络后重试',
        attempts: ['github.cnxiaobai.com: timeout', 'gh-proxy.org: HTTP 503']);
    await tester.tap(find.byKey(const Key('update-check-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(find.text('检查更新失败'), findsOneWidget);
    expect(find.textContaining('无法连接 GitHub'), findsOneWidget);
    expect(find.textContaining('已自动尝试 2 条线路'), findsOneWidget);
    expect(find.byKey(const Key('update-retry-button')), findsOneWidget);
    expect(find.text('查看发行页 / 手动下载'), findsOneWidget);
  });
}
