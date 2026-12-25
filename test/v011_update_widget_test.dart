import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/providers/app_providers.dart';
import 'package:magic_schedule/core/theme/app_theme.dart';
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/github_update_service.dart';
import 'package:magic_schedule/core/update/update_controller.dart';
import 'package:magic_schedule/core/update/update_mirrors.dart';
import 'package:magic_schedule/core/update/update_models.dart';
import 'package:magic_schedule/core/update/update_routes.dart';
import 'package:magic_schedule/features/settings/update_section.dart';

final Map<String, String> _memorySettings = {};

class _TestSettings extends SettingsNotifier {
  @override
  Future<Map<String, String>> build() async => Map<String, String>.from(_memorySettings);
}

class _TestItemActions extends ItemActions {
  _TestItemActions(super.ref);

  @override
  Future<void> updateSetting(String key, String value) async {
    _memorySettings[key] = value;
    ref.invalidate(settingsProvider);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _memorySettings
      ..clear()
      ..addAll({
        'auto_update_check': '0',
        'update_prefer_mirrors': '1',
        'update_route_mode': 'auto',
        'update_custom_route': '',
        'theme_id': 'clear_sky',
        'brightness': 'light',
      });
  });

  Future<UpdateService> pumpSection(WidgetTester tester) async {
    final service = UpdateService();
    addTearDown(service.dispose);
    tester.view.physicalSize = const Size(420, 1300);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_TestSettings.new),
        itemActionsProvider.overrideWith((ref) => _TestItemActions(ref)),
        appInfoProvider.overrideWith((ref) async =>
            const AppInfo(version: '0.1.1', buildNumber: '2', platform: UpdatePlatform.windows)),
        updateServiceProvider.overrideWithValue(service),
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
    await tester.pumpAndSettle();
    return service;
  }

  testWidgets('设置页展示下载线路摘要，可打开线路选择弹窗', (tester) async {
    await pumpSection(tester);
    expect(find.text('下载线路'), findsOneWidget);
    expect(find.text('自动测速（最快）'), findsOneWidget);
    expect(find.byKey(const Key('update-route-change')), findsOneWidget);

    await tester.tap(find.byKey(const Key('update-route-change')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('update-route-dialog')), findsOneWidget);
    expect(find.text('自动测速（推荐）'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-route-direct')), findsOneWidget);
    expect(find.byKey(const Key('update-route-custom-input')), findsOneWidget);
    expect(find.byKey(const Key('update-route-custom-save')), findsOneWidget);
    expect(find.byKey(const Key('update-route-dialog-done')), findsOneWidget);
  });

  testWidgets('选择内置线路立即持久化，并可作为指定线路下载', (tester) async {
    await pumpSection(tester);
    await tester.tap(find.byKey(const Key('update-route-change')));
    await tester.pumpAndSettle();
    final target = kAssetMirrorPrefixes[1];
    await tester.tap(find.byKey(ValueKey('update-route-$target')));
    await tester.pumpAndSettle();
    expect(_memorySettings['update_route_mode'], target);
    await tester.tap(find.byKey(const Key('update-route-dialog-done')));
    await tester.pumpAndSettle();
    expect(find.textContaining('指定线路 ·'), findsOneWidget);
  });

  testWidgets('自定义线路：非法地址提示错误且不保存；合法地址规范化并生效', (tester) async {
    await pumpSection(tester);
    await tester.tap(find.byKey(const Key('update-route-change')));
    await tester.pumpAndSettle();
    final input = find.byKey(const Key('update-route-custom-input'));
    await tester.enterText(input, 'ftp://bad');
    await tester.tap(find.byKey(const Key('update-route-custom-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入合法'), findsOneWidget);
    expect(_memorySettings['update_route_mode'], 'auto');

    await tester.enterText(input, 'mirror.example.com');
    await tester.tap(find.byKey(const Key('update-route-custom-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入合法'), findsNothing);
    expect(_memorySettings['update_route_mode'], 'custom');
    expect(_memorySettings['update_custom_route'], 'https://mirror.example.com/');
    await tester.tap(find.byKey(const Key('update-route-dialog-done')));
    await tester.pumpAndSettle();
    expect(find.textContaining('自定义线路 · mirror.example.com'), findsOneWidget);
  });

  testWidgets('测速阶段状态面板展示逐线路结果、最快标记与取消入口', (tester) async {
    final asset = const UpdateAsset(
      name: 'SQTaks-v0.1.2-windows-x64.zip',
      url: 'https://github.com/shileiye/SQTaks/releases/download/v0.1.2/SQTaks-v0.1.2-windows-x64.zip',
      size: 15 * 1024 * 1024,
      sha256Hex: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    );
    final release = UpdateRelease(
      version: AppVersion.tryParse('0.1.2')!,
      tagName: 'v0.1.2',
      title: 'v0.1.2',
      notes: '',
      releasePageUrl: 'https://github.com/shileiye/SQTaks/releases/tag/v0.1.2',
      assets: [asset],
    );
    final state = UpdateState(
      phase: UpdatePhase.speedTesting,
      release: release,
      asset: asset,
      message: '正在测速线路 2/4…',
      routeResults: [
        RouteSpeedResult(
          route: mirrorRoute(kAssetMirrorPrefixes[0]),
          status: RouteProbeStatus.success,
          speedBytesPerSecond: 12.4 * 1024 * 1024,
          latencyMs: 86,
          selected: true,
        ),
        RouteSpeedResult(
          route: mirrorRoute(kAssetMirrorPrefixes[1]),
          status: RouteProbeStatus.success,
          speedBytesPerSecond: 8.9 * 1024 * 1024,
          latencyMs: 120,
        ),
        RouteSpeedResult(
          route: mirrorRoute(kAssetMirrorPrefixes[2]),
          status: RouteProbeStatus.testing,
        ),
        RouteSpeedResult(
          route: mirrorRoute(kAssetMirrorPrefixes[3]),
          status: RouteProbeStatus.failed,
          error: '测速超时',
        ),
      ],
    );
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build('clear_sky', ThemeMode.light),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: UpdateStatusPanel(
            c: ScheduleColors.clearSkyLight,
            info: const AppInfo(version: '0.1.1', buildNumber: '2', platform: UpdatePlatform.windows),
            state: state,
            onCheck: () {},
            onDownload: () {},
            onCancel: () {},
            onInstall: () {},
            onRetry: () {},
            onReleasePage: () {},
            onOpenLocation: () {},
            onOpenPermission: () {},
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('正在测试下载线路…'), findsOneWidget);
    expect(find.byKey(const Key('update-route-results')), findsOneWidget);
    expect(find.text('最快'), findsOneWidget);
    expect(find.textContaining('测速超时'), findsOneWidget);
    expect(find.textContaining('测速中…'), findsOneWidget);
    expect(find.byKey(const Key('update-cancel-button')), findsOneWidget);
    expect(find.text('取消测速'), findsOneWidget);
  });

  test('线路搜索/自定义前缀摘要文案覆盖所有模式', () {
    expect(
      UpdateRouteSelection.fromSettings({'update_route_mode': 'auto'}).summaryLabel,
      '自动测速（最快）',
    );
    expect(
      UpdateRouteSelection.fromSettings({'update_route_mode': 'direct'}).summaryLabel,
      '指定线路 · GitHub 直连',
    );
    expect(
      UpdateRouteSelection.fromSettings({'update_route_mode': 'custom', 'update_custom_route': 'a.com'})
          .summaryLabel,
      '自定义线路 · a.com',
    );
  });
}
