import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:magic_schedule/core/update/app_version.dart';
import 'package:magic_schedule/core/update/github_update_service.dart';
import 'package:magic_schedule/core/update/update_mirrors.dart';
import 'package:magic_schedule/core/update/update_models.dart';
import 'package:path/path.dart' as p;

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

http.StreamedResponse _response(
  List<int> bytes, {
  int status = 200,
  Map<String, String> headers = const {},
}) {
  return http.StreamedResponse(
    Stream.value(bytes),
    status,
    contentLength: bytes.length,
    headers: headers,
  );
}

String _latestJson({
  String tag = 'v0.0.7',
  String? windowsSha,
  String? androidSha,
  List<int>? windowsBytes,
}) {
  final assets = <Map<String, Object?>>[];
  if (windowsBytes != null) {
    assets.add({
      'name': 'SQTaks-v0.0.7-windows-x64.zip',
      'size': windowsBytes.length,
      'browser_download_url':
          'https://github.com/shileiye/SQTaks/releases/download/$tag/SQTaks-v0.0.7-windows-x64.zip',
      if (windowsSha != null) 'digest': 'sha256:$windowsSha',
    });
  } else {
    assets.add({
      'name': 'SQTaks-v0.0.7-android.apk',
      'size': 1024,
      'digest': androidSha != null ? 'sha256:$androidSha' : null,
      'browser_download_url':
          'https://github.com/shileiye/SQTaks/releases/download/$tag/SQTaks-v0.0.7-android.apk',
    });
  }
  assets.add({
    'name': 'SHA256SUMS.txt',
    'size': 100,
    'browser_download_url':
        'https://github.com/shileiye/SQTaks/releases/download/$tag/SHA256SUMS.txt',
  });
  return jsonEncode({
    'tag_name': tag,
    'name': '神奇日程管理 v0.0.7',
    'body': '## v0.0.7\n- 修复若干问题\n- 新增自动更新',
    'html_url': 'https://github.com/shileiye/SQTaks/releases/tag/$tag',
    'published_at': '2026-12-25T01:00:00Z',
    'draft': false,
    'prerelease': false,
    'assets': assets,
  });
}

const _winInfo = AppInfo(version: '0.0.6', buildNumber: '6', platform: UpdatePlatform.windows);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('解析 GitHub 最新发行版 JSON：资产 digest、预发布/草稿、非法内容', () {
    final sha = 'a' * 64;
    final rel = parseLatestReleaseJson(_latestJson(tag: 'v0.0.7', androidSha: sha))!;
    expect(rel.version.toString(), '0.0.7');
    expect(rel.tagName, 'v0.0.7');
    expect(rel.notes, contains('自动更新'));
    expect(rel.assets.first.sha256Hex, sha);
    expect(selectAssetForPlatform(rel.assets, UpdatePlatform.android)!.name,
        'SQTaks-v0.0.7-android.apk');

    final draft = jsonDecode(_latestJson()) as Map<String, Object?>;
    draft['draft'] = true;
    expect(parseLatestReleaseJson(jsonEncode(draft)), isNull);
    final pre = jsonDecode(_latestJson()) as Map<String, Object?>;
    pre['prerelease'] = true;
    expect(parseLatestReleaseJson(jsonEncode(pre)), isNull);
    expect(() => parseLatestReleaseJson('not json'), throwsFormatException);
  });

  test('解析 Atom feed 与 SHA256SUMS', () {
    const atom = '''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Release notes from SQTaks</title>
  <entry>
    <title>神奇日程管理 v0.0.7</title>
    <link rel="alternate" href="https://github.com/shileiye/SQTaks/releases/tag/v0.0.7"/>
    <content type="html">&lt;h2&gt;更新内容&lt;/h2&gt;&lt;p&gt;支持自动更新 &amp; 多线路下载&lt;/p&gt;</content>
  </entry>
</feed>''';
    final parsed = parseLatestReleaseAtom(atom)!;
    expect(parsed.tagName, 'v0.0.7');
    expect(parsed.notes, contains('支持自动更新'));
    expect(parsed.notes, isNot(contains('<h2>')));

    final sums = parseSha256Sums('${'a' * 64}  SQTaks-v0.0.7-windows-x64.zip\n'
        '${'B' * 64} *SQTaks-v0.0.7-android.apk\ninvalid line');
    expect(sums['SQTaks-v0.0.7-windows-x64.zip'], 'a' * 64);
    expect(sums['SQTaks-v0.0.7-android.apk'], 'b' * 64);
    expect(sums.length, 2);
  });

  test('版本检测：API 线路成功、版本比较与资产选择', () async {
    final client = _FakeHttpClient((req) async => _response(
        utf8.encode(_latestJson(tag: 'v0.0.7', androidSha: 'b' * 64))));
    final service = UpdateService(client: client);
    final result = await service.checkForUpdate(appInfo: _winInfo);
    expect(result.ok, isTrue);
    expect(result.hasUpdate, isTrue);
    expect(result.release!.version.toString(), '0.0.7');
    // 当前平台 Windows 无对应资产，但应识别有更新且 asset 为空
    expect(result.asset, isNull);
    expect(client.requests.first.url.toString(), startsWith(kApiMirrorPrefixes.first));

    final upToDate = await service.checkForUpdate(
      appInfo: const AppInfo(version: '0.0.7', buildNumber: '7', platform: UpdatePlatform.android),
    );
    // android 资产匹配
    expect(upToDate.hasUpdate, isFalse);
  });

  test('版本检测：首个 API 镜像失败自动切换下一线路', () async {
    final client = _FakeHttpClient((req) async {
      final url = req.url.toString();
      if (url.startsWith(kApiMirrorPrefixes[0])) {
        return _response(utf8.encode('error'), status: 503);
      }
      if (url.startsWith(kApiMirrorPrefixes[1])) {
        return _response(utf8.encode(_latestJson(androidSha: 'c' * 64)));
      }
      return _response(const [], status: 404);
    });
    final service = UpdateService(client: client);
    final result = await service.checkForUpdate(
      appInfo: const AppInfo(version: '0.0.6', buildNumber: '6', platform: UpdatePlatform.android),
    );
    expect(result.ok, isTrue);
    expect(result.hasUpdate, isTrue);
    expect(result.asset!.name, 'SQTaks-v0.0.7-android.apk');
    expect(result.attempts.any((a) => a.contains('503')), isTrue);
    expect(client.requests.length, 2);
  });

  test('版本检测：所有 API 失败后回退 releases/latest 重定向解析 tag', () async {
    final client = _FakeHttpClient((req) async {
      final url = req.url.toString();
      if (url.contains('api.github.com')) return _response(const [], status: 503);
      if (url == kGithubReleasesLatest && req.followRedirects == false) {
        return _response(const [], status: 302, headers: {
          'location': 'https://github.com/shileiye/SQTaks/releases/tag/v0.0.7',
        });
      }
      return _response(const [], status: 404);
    });
    final service = UpdateService(client: client);
    final result = await service.checkForUpdate(appInfo: _winInfo);
    expect(result.ok, isTrue, reason: result.error);
    expect(result.hasUpdate, isTrue);
    expect(result.release!.partial, isTrue);
    expect(result.release!.tagName, 'v0.0.7');
    expect(result.asset!.name, 'SQTaks-v0.0.7-windows-x64.zip');
    expect(result.asset!.url,
        'https://github.com/shileiye/SQTaks/releases/download/v0.0.7/SQTaks-v0.0.7-windows-x64.zip');
  });

  test('版本检测：全部线路失败返回可读错误并记录尝试', () async {
    final client = _FakeHttpClient((req) async => _response(const [], status: 500));
    final service = UpdateService(client: client, apiTimeout: const Duration(seconds: 1));
    final result = await service.checkForUpdate(appInfo: _winInfo);
    expect(result.ok, isFalse);
    expect(result.error, contains('无法连接 GitHub'));
    expect(result.attempts, isNotEmpty);
  });

  test('下载：首条线路 500 自动切换备用线路，进度回调与 SHA-256 校验通过', () async {
    final temp = Directory.systemTemp.createTempSync('sqtaks_dl_test_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final data = List<int>.generate(4096, (i) => (i * 37) % 256);
    final sha = sha256.convert(data).toString();
    final asset = UpdateAsset(
      name: 'SQTaks-v0.0.7-windows-x64.zip',
      url: 'https://github.com/shileiye/SQTaks/releases/download/v0.0.7/SQTaks-v0.0.7-windows-x64.zip',
      size: data.length,
      sha256Hex: sha,
    );
    var firstHost = true;
    final client = _FakeHttpClient((req) async {
      final url = req.url.toString();
      expect(url, endsWith(asset.name));
      if (firstHost) {
        firstHost = false;
        return _response(const [], status: 500);
      }
      return http.StreamedResponse(
        Stream.fromIterable([data.sublist(0, 2000), data.sublist(2000)]),
        200,
        contentLength: data.length,
      );
    });
    final service = UpdateService(client: client);
    final progress = <DownloadProgress>[];
    var verifying = false;
    String? goodKey;
    final outcome = await service.downloadAsset(
      release: UpdateRelease(
        version: AppVersion.tryParse('v0.0.7')!,
        tagName: 'v0.0.7',
        title: 'v0.0.7',
        notes: '',
        releasePageUrl: 'https://github.com/shileiye/SQTaks/releases/tag/v0.0.7',
        assets: [asset],
      ),
      asset: asset,
      destinationDir: temp.path,
      isCancelled: () => false,
      onProgress: progress.add,
      onVerifying: () => verifying = true,
      onGoodMirror: (k) => goodKey = k,
    );
    expect(outcome.verified, isTrue);
    expect(outcome.verifiedSha256, sha);
    expect(outcome.mirrorKey, kAssetMirrorPrefixes[1]);
    expect(goodKey, kAssetMirrorPrefixes[1]);
    expect(outcome.usedUrl, startsWith(kAssetMirrorPrefixes[1]));
    expect(File(outcome.filePath).readAsBytesSync(), data);
    expect(verifying, isTrue);
    expect(progress, isNotEmpty);
    expect(progress.last.received, data.length);
    expect(progress.last.percent, 100);
    expect(progress.last.attemptIndex, 1);
    // 临时 .part 文件应清理，仅保留最终文件
    expect(temp.listSync().whereType<File>().map((f) => p.basename(f.path)).toList(),
        ['SQTaks-v0.0.7-windows-x64.zip']);
  });

  test('下载：首条线路校验失败自动切换并成功，未通过校验的文件不会保留', () async {
    final temp = Directory.systemTemp.createTempSync('sqtaks_dl_mismatch_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final good = List<int>.generate(1024, (i) => i % 251);
    final bad = List<int>.generate(1024, (i) => (i + 7) % 251);
    final asset = UpdateAsset(
      name: 'app.zip',
      url: 'https://github.com/shileiye/SQTaks/releases/download/v0.0.7/app.zip',
      size: good.length,
      sha256Hex: sha256.convert(good).toString(),
    );
    var calls = 0;
    final client = _FakeHttpClient((req) async {
      calls++;
      return _response(calls == 1 ? bad : good);
    });
    final service = UpdateService(client: client);
    final outcome = await service.downloadAsset(
      release: UpdateRelease(
        version: AppVersion.tryParse('0.0.7')!,
        tagName: 'v0.0.7',
        title: '',
        notes: '',
        releasePageUrl: '',
        assets: [asset],
      ),
      asset: asset,
      destinationDir: temp.path,
      isCancelled: () => false,
      onProgress: (_) {},
    );
    expect(calls, 2);
    expect(outcome.verified, isTrue);
    expect(outcome.mirrorKey, kAssetMirrorPrefixes[1]);
    expect(File(outcome.filePath).readAsBytesSync(), good);
  });

  test('下载：无 API digest 时从 SHA256SUMS.txt 获取校验值', () async {
    final temp = Directory.systemTemp.createTempSync('sqtaks_dl_sums_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final data = utf8.encode('zip-content');
    final sha = sha256.convert(data).toString();
    final asset = UpdateAsset(
      name: 'SQTaks-v0.0.7-android.apk',
      url: 'https://github.com/shileiye/SQTaks/releases/download/v0.0.7/SQTaks-v0.0.7-android.apk',
      size: data.length,
    );
    final client = _FakeHttpClient((req) async {
      final url = req.url.toString();
      if (url.endsWith('SHA256SUMS.txt')) {
        return _response(utf8.encode('$sha  ${asset.name}\n'));
      }
      return _response(data);
    });
    final service = UpdateService(client: client);
    final outcome = await service.downloadAsset(
      release: UpdateRelease(
        version: AppVersion.tryParse('0.0.7')!,
        tagName: 'v0.0.7',
        title: '',
        notes: '',
        releasePageUrl: '',
        assets: [asset],
      ),
      asset: asset,
      destinationDir: temp.path,
      isCancelled: () => false,
      onProgress: (_) {},
    );
    expect(outcome.verified, isTrue);
    expect(outcome.asset.sha256Hex, sha);
  });

  test('下载：取消时抛出 DownloadCancelledException 且不发起请求', () async {
    final client = _FakeHttpClient((req) async => _response(const [1, 2, 3]));
    final service = UpdateService(client: client);
    final asset = const UpdateAsset(name: 'x.zip', url: 'https://github.com/a/x.zip', size: 3);
    await expectLater(
      service.downloadAsset(
        release: UpdateRelease(
          version: AppVersion.tryParse('0.0.7')!,
          tagName: 'v0.0.7',
          title: '',
          notes: '',
          releasePageUrl: '',
          assets: [asset],
        ),
        asset: asset,
        destinationDir: Directory.systemTemp.path,
        isCancelled: () => true,
        onProgress: (_) {},
      ),
      throwsA(isA<DownloadCancelledException>()),
    );
    expect(client.requests, isEmpty);
  });

  test('Windows 更新准备：校验 zip、生成带 BOM 的替换脚本并正确转义路径', () async {
    final temp = Directory.systemTemp.createTempSync('sqtaks_win_prepare_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final installDir = Directory(p.join(temp.path, "install 'dir with space"))..createSync(recursive: true);
    final archive = Archive()
      ..add(ArchiveFile('SQTaks.exe', 4, utf8.encode('exe1')))
      ..add(ArchiveFile('data/app.so', 3, utf8.encode('so1')))
      ..add(ArchiveFile('data/flutter_assets/asset.txt', 2, utf8.encode('ok')));
    final zipBytes = ZipEncoder().encodeBytes(archive);
    final zipPath = p.join(temp.path, 'update.zip');
    File(zipPath).writeAsBytesSync(zipBytes);
    final service = UpdateService(client: _FakeHttpClient((req) async => _response(const [])));
    final plan = await service.prepareWindowsUpdate(
      archivePath: zipPath,
      release: UpdateRelease(
        version: AppVersion.tryParse('0.0.7')!,
        tagName: 'v0.0.7',
        title: '',
        notes: '',
        releasePageUrl: '',
      ),
      installDir: installDir.path,
      exeName: 'SQTaks.exe',
      currentPid: 4321,
      workDirOverride: p.join(temp.path, 'work'),
    );
    expect(File(p.join(plan.stagingDir, 'SQTaks.exe')).readAsStringSync(), 'exe1');
    expect(File(p.join(plan.stagingDir, 'data', 'app.so')).readAsStringSync(), 'so1');
    expect(File(p.join(plan.stagingDir, 'data', 'flutter_assets', 'asset.txt')).existsSync(), isTrue);
    final scriptBytes = File(plan.scriptPath).readAsBytesSync();
    expect(scriptBytes.sublist(0, 3), [0xEF, 0xBB, 0xBF], reason: 'PowerShell 5.1 需 UTF-8 BOM');
    final script = utf8.decode(scriptBytes.sublist(3));
    expect(script, contains('Wait-Process -Id 4321'));
    expect(script, contains('robocopy.exe'));
    expect(script, contains('/E /R:8 /W:2'));
    expect(script, contains('Start-Process -FilePath'));
    expect(script, contains("install ''dir with space"), reason: 'PowerShell 单引号路径需双写转义');
    expect(script, contains('v0.0.7'));
  });

  test('Windows 更新准备：拒绝越界 zip 条目与不可写安装目录', () async {
    final temp = Directory.systemTemp.createTempSync('sqtaks_win_guard_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final archive = Archive()..add(ArchiveFile('../evil.txt', 4, utf8.encode('evil')));
    final zipPath = p.join(temp.path, 'evil.zip');
    File(zipPath).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
    final service = UpdateService(client: _FakeHttpClient((req) async => _response(const [])));
    await expectLater(
      service.extractWindowsUpdateZip(zipPath: zipPath, stagingDir: p.join(temp.path, 'out')),
      throwsA(isA<UpdateException>()),
    );
    final notExist = p.join(temp.path, 'no_such_dir', 'inner');
    await expectLater(service.ensureDirectoryWritable(notExist), throwsA(isA<UpdateException>()));
  });

  test('Android 安装桥接：返回 started / permission_required 且可打开权限设置', () async {
    const channel = MethodChannel('com.magicschedule/updater');
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'installApk') {
        return calls.length == 1 ? 'permission_required' : 'started';
      }
      return true;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    final service = UpdateService(client: _FakeHttpClient((req) async => _response(const [])));
    expect(await service.installAndroidApk('/tmp/a.apk'), AndroidInstallResult.permissionRequired);
    expect(await service.installAndroidApk('/tmp/a.apk'), AndroidInstallResult.started);
    expect(await service.openAndroidInstallPermissionSettings(), isTrue);
    expect(calls, ['installApk', 'installApk', 'openInstallPermissionSettings']);
  });
}
