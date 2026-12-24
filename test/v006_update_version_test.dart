import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/update_mirrors.dart';
import 'package:magic_schedule/core/update/update_models.dart';

void main() {
  group('AppVersion 语义化版本', () {
    test('解析 v 前缀、缺省段、预发布与构建号', () {
      final v = AppVersion.tryParse('v0.0.6+6')!;
      expect([v.major, v.minor, v.patch, v.build], [0, 0, 6, 6]);
      expect(AppVersion.tryParse('1.2')!.toString(), '1.2.0');
      expect(AppVersion.tryParse(' v1.2.3-beta.2 ')!.toString(), '1.2.3-beta.2');
      expect(AppVersion.tryParse('invalid'), isNull);
      expect(AppVersion.tryParse('1.2.3.4'), isNull);
    });

    test('版本比较：多段数字与预发布', () {
      expect(AppVersion.tryParse('v0.0.6')!.isNewerThan(AppVersion.tryParse('0.0.5')!), isTrue);
      expect(AppVersion.tryParse('v0.0.10')!.isNewerThan(AppVersion.tryParse('v0.0.9')!), isTrue);
      expect(AppVersion.tryParse('v1.0.0')!.isNewerThan(AppVersion.tryParse('v0.9.9')!), isTrue);
      expect(AppVersion.tryParse('v0.0.6')!.isNewerThan(AppVersion.tryParse('v0.0.6')!), isFalse);
      expect(AppVersion.tryParse('v0.0.6')!.isNewerThan(AppVersion.tryParse('v0.0.7')!), isFalse);
      expect(AppVersion.tryParse('v0.0.6')!.isNewerThan(AppVersion.tryParse('v0.0.6-rc.1')!), isTrue);
      expect(AppVersion.tryParse('v0.0.6-rc.2')!.isNewerThan(AppVersion.tryParse('v0.0.6-rc.1')!), isTrue);
    });
  });

  group('平台资产匹配', () {
    final assets = [
      const UpdateAsset(name: 'SQTaks-v0.0.7-android.apk', url: 'https://x/a.apk', size: 10),
      const UpdateAsset(name: 'SQTaks-v0.0.7-windows-x64.zip', url: 'https://x/w.zip', size: 20),
      const UpdateAsset(name: 'SQTaks-v0.0.7-macos.zip', url: 'https://x/m.zip', size: 30),
      const UpdateAsset(name: 'SQTaks-v0.0.7-linux.tar.gz', url: 'https://x/l.tar.gz', size: 40),
      const UpdateAsset(name: 'SHA256SUMS.txt', url: 'https://x/sums', size: 1),
    ];

    test('Windows 选择 windows zip，Android 选择 apk，macOS/Linux 匹配各自资产，iOS 不匹配', () {
      expect(selectAssetForPlatform(assets, UpdatePlatform.windows)!.name,
          'SQTaks-v0.0.7-windows-x64.zip');
      expect(selectAssetForPlatform(assets, UpdatePlatform.android)!.name,
          'SQTaks-v0.0.7-android.apk');
      expect(selectAssetForPlatform(assets, UpdatePlatform.macos)!.name, 'SQTaks-v0.0.7-macos.zip');
      expect(selectAssetForPlatform(assets, UpdatePlatform.linux)!.name, 'SQTaks-v0.0.7-linux.tar.gz');
      expect(selectAssetForPlatform(assets, UpdatePlatform.ios), isNull);
      expect(selectAssetForPlatform(assets, UpdatePlatform.other), isNull);
    });

    test('无匹配资产时返回 null，兜底资产名按约定生成', () {
      expect(selectAssetForPlatform(const [], UpdatePlatform.windows), isNull);
      expect(fallbackAssetName(UpdatePlatform.windows, '0.0.7'), 'SQTaks-v0.0.7-windows-x64.zip');
      expect(fallbackAssetName(UpdatePlatform.android, '0.0.7'), 'SQTaks-v0.0.7-android.apk');
      expect(fallbackAssetName(UpdatePlatform.ios, '0.0.7'), isNull);
    });

    test('平台标签与自动安装能力', () {
      expect(UpdatePlatform.windows.label, 'Windows x64');
      expect(UpdatePlatform.android.supportsAutoInstall, isTrue);
      expect(UpdatePlatform.windows.supportsAutoInstall, isTrue);
      expect(UpdatePlatform.macos.supportsAutoInstall, isFalse);
      expect(UpdatePlatform.ios.supportsDownload, isFalse);
    });
  });

  group('国内加速线路候选策略', () {
    test('默认镜像优先，直连最后兜底；关闭镜像优先后直连优先且仍保留镜像兜底', () {
      final order = assetPrefixOrder(preferMirrors: true);
      expect(order.first, startsWith('https://'));
      expect(order.last, '');
      expect(order.where((p) => p.isNotEmpty).length, greaterThanOrEqualTo(5));
      expect(order.toSet().length, order.length);

      final directFirst = assetPrefixOrder(preferMirrors: false);
      expect(directFirst.first, '');
      expect(directFirst.length, order.length);
    });

    test('上次成功线路优先，且候选 URL 正确拼接前缀', () {
      final order = assetPrefixOrder(preferMirrors: true, lastGoodMirrorKey: 'https://gh-proxy.org/');
      expect(order.first, 'https://gh-proxy.org/');
      final urls = assetUrlCandidates('https://github.com/a/b.zip',
          preferMirrors: true, lastGoodMirrorKey: 'direct');
      expect(urls.first, 'https://github.com/a/b.zip');
      expect(urls[1], startsWith('https://'));
      expect(urls[1], endsWith('https://github.com/a/b.zip'));
      expect(prefixFromMirrorKey('direct'), '');
      expect(prefixFromMirrorKey('https://gh-proxy.org/'), 'https://gh-proxy.org/');
      expect(prefixFromMirrorKey('bogus'), isNull);
    });

    test('API 候选包含多个国内镜像并保留直连', () {
      final list = apiEndpointCandidates(preferMirrors: true);
      expect(list.length, greaterThanOrEqualTo(6));
      expect(list.last, kGithubApiLatest);
      expect(list.first, isNot(kGithubApiLatest));
      expect(apiEndpointCandidates(preferMirrors: false).first, kGithubApiLatest);
    });
  });

  test('字节/速度格式化', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(2048), '2.0 KB');
    expect(formatBytes(15 * 1024 * 1024), '15.00 MB');
    expect(formatSpeed(500), '500 B/s');
    expect(formatSpeed(2 * 1024 * 1024), '2.0 MB/s');
  });
}
