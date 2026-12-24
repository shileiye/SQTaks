import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/github_update_service.dart';

/// 真实 GitHub Releases 更新联调（默认跳过）：
/// UPDATE_LIVE=1 flutter test test/v006_live_update_test.dart
void main() {
  final live = Platform.environment['UPDATE_LIVE'] == '1';

  test('真实 GitHub Releases：检测新版本并通过国内加速线路下载校验安装包', () async {
    if (!live) {
      // ignore: avoid_print
      print('SKIP: 未设置 UPDATE_LIVE=1');
      return;
    }
    final service = UpdateService();
    addTearDown(service.dispose);
    const old = AppInfo(version: '0.0.4', buildNumber: '4', platform: UpdatePlatform.windows);
    final result = await service.checkForUpdate(appInfo: old, preferMirrors: true);
    // ignore: avoid_print
    print('LIVE CHECK ok=${result.ok} hasUpdate=${result.hasUpdate} '
        'latest=${result.release?.version} asset=${result.asset?.name} '
        'size=${result.asset?.size} sha=${result.asset?.sha256Hex?.substring(0, 8)} attempts=${result.attempts}');
    expect(result.ok, isTrue, reason: result.error);
    expect(result.hasUpdate, isTrue);
    expect(result.release!.version.isNewerThan(old.parsedVersion), isTrue);
    expect(result.asset, isNotNull);
    expect(result.asset!.sha256Hex, isNotNull);

    final temp = Directory.systemTemp.createTempSync('sqtaks_live_download_');
    addTearDown(() => temp.deleteSync(recursive: true));
    var progressEvents = 0;
    final outcome = await service.downloadAsset(
      release: result.release!,
      asset: result.asset!,
      destinationDir: temp.path,
      isCancelled: () => false,
      onProgress: (_) => progressEvents++,
      preferMirrors: true,
    );
    // ignore: avoid_print
    print('LIVE DOWNLOAD file=${outcome.filePath} verified=${outcome.verified} '
        'mirror=${outcome.mirrorKey} url=${outcome.usedUrl} progressEvents=$progressEvents');
    expect(outcome.verified, isTrue);
    expect(File(outcome.filePath).lengthSync(), result.asset!.size);
    expect(progressEvents, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 5)));
}
