import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'package:xml/xml.dart';

import 'app_version.dart';
import 'update_models.dart';
import 'update_mirrors.dart';

enum AndroidInstallResult { started, permissionRequired, failed }

class _DigestCapture implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// GitHub Releases 更新服务：多线路版本检测、多线路流式下载、SHA-256 校验与平台安装准备。
/// 所有网络线路均可通过参数注入以便单元测试；默认实现不附加任何凭据、仅使用 HTTPS 公共接口。
class UpdateService {
  UpdateService({
    http.Client? client,
    this.apiTimeout = const Duration(seconds: 10),
    this.connectTimeout = const Duration(seconds: 12),
    this.stallTimeout = const Duration(seconds: 30),
    Future<bool> Function(Uri uri)? openUrlImpl,
    MethodChannel? updaterChannel,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _openUrlImpl = openUrlImpl ?? _defaultOpenUrl,
        _updaterChannel = updaterChannel ?? const MethodChannel('com.magicschedule/updater');

  final http.Client _client;
  final bool _ownsClient;
  final Duration apiTimeout;
  final Duration connectTimeout;
  final Duration stallTimeout;
  final Future<bool> Function(Uri uri) _openUrlImpl;
  final MethodChannel _updaterChannel;

  static const _apiHeaders = {
    'Accept': 'application/vnd.github+json',
    'X-GitHub-Api-Version': '2022-11-28',
    'User-Agent': 'SQTaks-Updater',
  };
  static const _downloadHeaders = {'User-Agent': 'SQTaks-Updater'};

  static Future<bool> _defaultOpenUrl(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  void dispose() {
    if (_ownsClient) _client.close();
  }

  // ---------- 版本检测 ----------

  Future<UpdateCheckResult> checkForUpdate({
    required AppInfo appInfo,
    bool preferMirrors = true,
    String? lastGoodMirrorKey,
    void Function(String mirrorKey)? onGoodMirror,
  }) async {
    final attempts = <String>[];
    UpdateRelease? release;

    for (final endpoint in apiEndpointCandidates(preferMirrors: preferMirrors)) {
      final uri = Uri.tryParse(endpoint);
      if (uri == null) continue;
      try {
        final resp = await _client.get(uri, headers: _apiHeaders).timeout(apiTimeout);
        if (resp.statusCode != 200) {
          attempts.add('${uri.host}: HTTP ${resp.statusCode}');
          continue;
        }
        final parsed = parseLatestReleaseJson(utf8.decode(resp.bodyBytes));
        if (parsed == null) {
          attempts.add('${uri.host}: 未找到正式发行版');
          continue;
        }
        release = parsed;
        // 仅当该镜像同时支持资产下载时记为可用线路，避免把仅 API 可用的线路用于下载
        if (endpoint != kGithubApiLatest) {
          final prefix = endpoint.substring(0, endpoint.length - kGithubApiLatest.length);
          if (kAssetMirrorPrefixes.contains(prefix)) onGoodMirror?.call(mirrorKeyOf(prefix));
        }
        break;
      } catch (e) {
        attempts.add('${uri.host}: ${_shortError(e)}');
      }
    }

    release ??= await _fallbackRelease(appInfo.platform, attempts: attempts);
    if (release == null) {
      return UpdateCheckResult.error(
        '无法连接 GitHub 或所有加速线路，请检查网络后重试',
        attempts: attempts,
      );
    }

    final hasUpdate = release.version.isNewerThan(appInfo.parsedVersion);
    final asset = selectAssetForPlatform(release.assets, appInfo.platform);
    return UpdateCheckResult(
      ok: true,
      hasUpdate: hasUpdate,
      release: release,
      asset: asset,
      installSupported: appInfo.platform.supportsAutoInstall,
      attempts: attempts,
    );
  }

  Future<UpdateRelease?> _fallbackRelease(
    UpdatePlatform platform, {
    required List<String> attempts,
  }) async {
    // 1) 直连/镜像 releases/latest 的重定向 Location 解析 tag
    final pageUrls = <String>[
      kGithubReleasesLatest,
      ...kApiMirrorPrefixes.map((p0) => '$p0$kGithubReleasesLatest'),
    ];
    for (final url in pageUrls) {
      try {
        final req = http.Request('GET', Uri.parse(url))
          ..headers.addAll(_apiHeaders)
          ..followRedirects = false;
        final resp = await _client.send(req).timeout(apiTimeout);
        await resp.stream.drain<void>();
        final loc = resp.headers['location'] ?? '';
        final m = RegExp(r'/releases/tag/([^/?#]+)').firstMatch(loc);
        if (m != null) {
          final tag = Uri.decodeComponent(m.group(1)!);
          final ver = AppVersion.tryParse(tag);
          if (ver != null) {
            return _buildFallbackRelease(tag, ver, platform, notes: '');
          }
        }
        attempts.add('${Uri.parse(url).host}: HTTP ${resp.statusCode}');
      } catch (e) {
        attempts.add('${Uri.parse(url).host}: ${_shortError(e)}');
      }
    }

    // 2) Atom feed 解析最新 release 条目
    final atomUrls = <String>[
      kGithubReleasesAtom,
      ...kApiMirrorPrefixes.map((p0) => '$p0$kGithubReleasesAtom'),
    ];
    for (final url in atomUrls) {
      try {
        final resp = await _client.get(Uri.parse(url), headers: _apiHeaders).timeout(apiTimeout);
        if (resp.statusCode != 200) {
          attempts.add('${Uri.parse(url).host}: HTTP ${resp.statusCode}');
          continue;
        }
        final feed = parseLatestReleaseAtom(utf8.decode(resp.bodyBytes));
        if (feed == null) continue;
        final tag = feed.tagName;
        final ver = AppVersion.tryParse(tag);
        if (ver == null) continue;
        return _buildFallbackRelease(tag, ver, platform, notes: feed.notes);
      } catch (e) {
        attempts.add('${Uri.parse(url).host}: ${_shortError(e)}');
      }
    }
    return null;
  }

  UpdateRelease _buildFallbackRelease(
    String tag,
    AppVersion version,
    UpdatePlatform platform, {
    required String notes,
  }) {
    final bare = tag.startsWith('v') || tag.startsWith('V') ? tag.substring(1) : tag;
    final assetName = fallbackAssetName(platform, bare);
    final assets = <UpdateAsset>[];
    if (assetName != null) {
      assets.add(UpdateAsset(
        name: assetName,
        url: '$kReleaseDownloadBase/$tag/$assetName',
        size: 0,
        sha256Hex: null,
      ));
    }
    return UpdateRelease(
      version: version,
      tagName: tag,
      title: '神奇日程管理 v$bare',
      notes: notes,
      releasePageUrl: 'https://github.com/$kUpdateRepoOwner/$kUpdateRepoName/releases/tag/$tag',
      assets: assets,
      partial: true,
    );
  }

  // ---------- 下载与校验 ----------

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
    if (isCancelled()) throw const DownloadCancelledException();
    final checksum = await _resolveChecksum(
      asset,
      release,
      preferMirrors: preferMirrors,
      lastGoodMirrorKey: lastGoodMirrorKey,
    );
    final effectiveAsset = checksum != null ? asset.copyWith(sha256Hex: checksum) : asset;
    await Directory(destinationDir).create(recursive: true);
    final safeName = p.basename(effectiveAsset.name);
    final destPath = p.join(destinationDir, safeName);
    final prefixes = assetPrefixOrder(
      preferMirrors: preferMirrors,
      lastGoodMirrorKey: lastGoodMirrorKey,
    );
    final failures = <String>[];

    for (var i = 0; i < prefixes.length; i++) {
      if (isCancelled()) throw const DownloadCancelledException();
      final prefix = prefixes[i];
      final url = applyMirrorPrefix(prefix, effectiveAsset.url);
      final host = Uri.tryParse(url)?.host ?? url;
      final partFile = File('$destPath.$i.part');
      IOSink? sink;
      StreamSubscription<List<int>>? sub;
      Timer? stallTimer;
      try {
        if (await partFile.exists()) await partFile.delete();
        final req = http.Request('GET', Uri.parse(url))
          ..headers.addAll(_downloadHeaders)
          ..followRedirects = true;
        final resp = await _client.send(req).timeout(connectTimeout);
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          await resp.stream.drain<void>().catchError((_) {});
          throw UpdateException('HTTP ${resp.statusCode}');
        }
        final total = effectiveAsset.size > 0
            ? effectiveAsset.size
            : (resp.contentLength != null && resp.contentLength! > 0 ? resp.contentLength! : 0);
        sink = partFile.openWrite();
        final capture = _DigestCapture();
        final hashSink = sha256.startChunkedConversion(capture);
        final stopwatch = Stopwatch()..start();
        var received = 0;
        var lastProgressMs = -1000;
        final completer = Completer<void>();

        void armStall() {
          stallTimer?.cancel();
          stallTimer = Timer(stallTimeout, () {
            if (!completer.isCompleted) {
              sub?.cancel();
              completer.completeError(UpdateException('读取超时（${stallTimeout.inSeconds} 秒无数据）'));
            }
          });
        }

        armStall();
        sub = resp.stream.listen(
          (chunk) {
            if (isCancelled()) {
              sub?.cancel();
              if (!completer.isCompleted) {
                completer.completeError(const DownloadCancelledException());
              }
              return;
            }
            armStall();
            received += chunk.length;
            hashSink.add(chunk);
            sink?.add(chunk);
            final elapsedMs = stopwatch.elapsedMilliseconds;
            if (elapsedMs - lastProgressMs >= 150) {
              lastProgressMs = elapsedMs;
              final seconds = elapsedMs / 1000;
              onProgress(DownloadProgress(
                received: received,
                total: total > 0 ? total : received,
                bytesPerSecond: seconds > 0 ? received / seconds : 0,
                currentUrl: url,
                attemptIndex: i,
                attemptCount: prefixes.length,
              ));
            }
          },
          onError: (Object e, StackTrace st) {
            stallTimer?.cancel();
            if (!completer.isCompleted) completer.completeError(e);
          },
          onDone: () {
            stallTimer?.cancel();
            if (!completer.isCompleted) completer.complete();
          },
          cancelOnError: true,
        );
        await completer.future;
        stallTimer?.cancel();
        await sink.flush();
        await sink.close();
        sink = null;
        hashSink.close();
        if (isCancelled()) throw const DownloadCancelledException();
        final elapsedSeconds = stopwatch.elapsedMilliseconds / 1000;
        onProgress(DownloadProgress(
          received: received,
          total: total > 0 ? total : received,
          bytesPerSecond: elapsedSeconds > 0 ? received / elapsedSeconds : 0,
          currentUrl: url,
          attemptIndex: i,
          attemptCount: prefixes.length,
        ));
        if (effectiveAsset.size > 0 && received != effectiveAsset.size) {
          throw UpdateException('文件大小不一致（期望 ${effectiveAsset.size}，实际 $received）');
        }
        final expected = effectiveAsset.sha256Hex?.toLowerCase();
        final actual = capture.value?.toString().toLowerCase();
        if (expected != null) {
          onVerifying?.call();
          if (actual != expected) {
            throw UpdateException('SHA-256 校验失败');
          }
        }
        final destFile = File(destPath);
        if (await destFile.exists()) await destFile.delete();
        await partFile.rename(destPath);
        final key = mirrorKeyOf(prefix);
        onGoodMirror?.call(key);
        return DownloadOutcome(
          filePath: destPath,
          asset: effectiveAsset,
          verified: expected != null,
          verifiedSha256: expected,
          mirrorKey: key,
          usedUrl: url,
        );
      } on DownloadCancelledException {
        await _cleanupFailedAttempt(sub, stallTimer, sink, partFile);
        rethrow;
      } catch (e) {
        await _cleanupFailedAttempt(sub, stallTimer, sink, partFile);
        if (isCancelled()) throw const DownloadCancelledException();
        failures.add('$host: ${_shortError(e)}');
      }
    }
    if (isCancelled()) throw const DownloadCancelledException();
    throw UpdateException(
      '所有下载线路均失败（已尝试 ${prefixes.length} 条）：${failures.take(3).join('；')}',
      details: failures,
    );
  }

  Future<void> _cleanupFailedAttempt(StreamSubscription<List<int>>? sub, Timer? stallTimer,
      IOSink? sink, File partFile) async {
    stallTimer?.cancel();
    try {
      await sub?.cancel();
    } catch (_) {}
    try {
      await sink?.close();
    } catch (_) {}
    try {
      if (await partFile.exists()) await partFile.delete();
    } catch (_) {}
  }

  Future<String?> _resolveChecksum(
    UpdateAsset asset,
    UpdateRelease release, {
    required bool preferMirrors,
    String? lastGoodMirrorKey,
  }) async {
    if (asset.sha256Hex != null && asset.sha256Hex!.isNotEmpty) return asset.sha256Hex;
    final sumsUrl = '$kReleaseDownloadBase/${release.tagName}/SHA256SUMS.txt';
    final prefixes = assetPrefixOrder(
      preferMirrors: preferMirrors,
      lastGoodMirrorKey: lastGoodMirrorKey,
    );
    for (final prefix in prefixes) {
      try {
        final url = applyMirrorPrefix(prefix, sumsUrl);
        final resp = await _client.get(Uri.parse(url), headers: _downloadHeaders).timeout(apiTimeout);
        if (resp.statusCode != 200) continue;
        final sums = parseSha256Sums(utf8.decode(resp.bodyBytes));
        final hex = sums[asset.name];
        if (hex != null) return hex;
      } catch (_) {}
    }
    return null;
  }

  // ---------- 桌面下载位置 / 外部链接 / Android 安装 ----------

  Future<bool> openUrl(String url) async {
    try {
      return await _openUrlImpl(Uri.parse(url));
    } catch (_) {
      return false;
    }
  }

  Future<bool> openDownloadedLocation(String filePath) async {
    try {
      if (Platform.isWindows) {
        await Process.start('explorer.exe', ['/select,', filePath]);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', ['-R', filePath]);
        return true;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [p.dirname(filePath)]);
        return true;
      }
    } catch (_) {}
    return false;
  }

  Future<AndroidInstallResult> installAndroidApk(String filePath) async {
    try {
      final raw = await _updaterChannel
          .invokeMethod<String>('installApk', {'path': filePath});
      switch (raw) {
        case 'started':
          return AndroidInstallResult.started;
        case 'permission_required':
          return AndroidInstallResult.permissionRequired;
        default:
          return AndroidInstallResult.failed;
      }
    } catch (_) {
      return AndroidInstallResult.failed;
    }
  }

  Future<bool> openAndroidInstallPermissionSettings() async {
    try {
      await _updaterChannel.invokeMethod('openInstallPermissionSettings');
      return true;
    } catch (_) {
      return false;
    }
  }

  // ---------- Windows 解压与替换 ----------

  /// 解压更新 zip 到临时 staging 目录（拒绝绝对路径与 `..` 越界条目）。
  Future<String> extractWindowsUpdateZip({
    required String zipPath,
    required String stagingDir,
  }) async {
    final Archive archive;
    try {
      final bytes = await File(zipPath).readAsBytes();
      archive = ZipDecoder().decodeBytes(bytes, verify: true);
    } catch (e) {
      throw UpdateException('更新包解压失败：${_shortError(e)}');
    }
    final staging = Directory(stagingDir);
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);
    final root = p.canonicalize(stagingDir);
    for (final entry in archive) {
      final rawName = entry.name.replaceAll('\\', '/');
      if (rawName.startsWith('/') || RegExp(r'^[a-zA-Z]:').hasMatch(rawName)) {
        throw UpdateException('更新包包含非法路径：${entry.name}');
      }
      final segments = rawName.split('/').where((s) => s.isNotEmpty && s != '.').toList();
      if (segments.contains('..')) {
        throw UpdateException('更新包包含越界路径：${entry.name}');
      }
      if (segments.isEmpty) continue;
      final target = p.joinAll([root, ...segments]);
      if (!p.isWithin(root, target)) {
        throw UpdateException('更新包路径越界：${entry.name}');
      }
      if (entry.isDirectory) {
        await Directory(target).create(recursive: true);
        continue;
      }
      final data = entry.readBytes();
      if (data == null) continue;
      final file = File(target);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data, flush: true);
    }
    return stagingDir;
  }

  Future<void> ensureDirectoryWritable(String dir) async {
    try {
      final probe = File(p.join(dir, '.sqtaks_write_test_${DateTime.now().microsecondsSinceEpoch}'));
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
    } catch (_) {
      throw UpdateException('安装目录不可写（$dir），请以管理员身份运行，或前往发行页手动下载安装');
    }
  }

  /// 解压更新包、预检写入权限并生成替换脚本（不执行），便于测试与失败提前暴露。
  Future<WindowsApplyPlan> prepareWindowsUpdate({
    required String archivePath,
    required UpdateRelease release,
    required String installDir,
    required String exeName,
    int? currentPid,
    String? workDirOverride,
  }) async {
    await ensureDirectoryWritable(installDir);
    final workDir = Directory(workDirOverride ??
        p.join(Directory.systemTemp.path, 'sqtaks_update_${release.version}'));
    if (await workDir.exists()) await workDir.delete(recursive: true);
    await workDir.create(recursive: true);
    final stagingDir = p.join(workDir.path, 'staging');
    await extractWindowsUpdateZip(zipPath: archivePath, stagingDir: stagingDir);
    final exePath = p.join(installDir, exeName);
    if (!await File(p.join(stagingDir, exeName)).exists()) {
      throw UpdateException('更新包内容无效：缺少 $exeName');
    }
    final scriptPath = p.join(workDir.path, 'apply_update.ps1');
    final logPath = p.join(workDir.path, 'apply_update.log');
    final script = buildWindowsUpdateScript(
      stagingDir: stagingDir,
      installDir: installDir,
      exePath: exePath,
      currentPid: currentPid ?? pid,
      logPath: logPath,
      version: release.version.toString(),
    );
    // UTF-8 BOM，确保 Windows PowerShell 5.1 正确读取中文/特殊字符路径
    final bytes = <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(script)];
    await File(scriptPath).writeAsBytes(bytes, flush: true);
    return WindowsApplyPlan(
      stagingDir: stagingDir,
      installDir: installDir,
      scriptPath: scriptPath,
      logPath: logPath,
      exePath: exePath,
      version: release.version.toString(),
    );
  }

  Future<void> launchWindowsUpdate(WindowsApplyPlan plan) async {
    final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final powershell = p.join(systemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
    await Process.start(
      powershell,
      ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', plan.scriptPath],
      mode: ProcessStartMode.detached,
    );
  }
}

String _escapePsLiteral(String value) => value.replaceAll("'", "''");

/// 生成 Windows 替换脚本：等待旧进程退出 → robocopy 覆盖安装目录 → 启动新版本。
String buildWindowsUpdateScript({
  required String stagingDir,
  required String installDir,
  required String exePath,
  required int currentPid,
  required String logPath,
  required String version,
}) {
  final src = _escapePsLiteral(stagingDir);
  final dst = _escapePsLiteral(installDir);
  final exe = _escapePsLiteral(exePath);
  final log = _escapePsLiteral(logPath);
  return '''
\$ErrorActionPreference = 'Continue'
\$log = '$log'
function Write-Log(\$msg) {
  try { Add-Content -LiteralPath \$log -Value ("[{0}] {1}" -f (Get-Date -Format o), \$msg) -Encoding UTF8 } catch {}
}
Write-Log 'update script started for v$version, pid=$currentPid'
try {
  Wait-Process -Id $currentPid -Timeout 30 -ErrorAction SilentlyContinue
} catch {}
Start-Sleep -Milliseconds 700
\$src = '$src'
\$dst = '$dst'
\$exe = '$exe'
Write-Log "copy \$src -> \$dst"
\$robocopy = Join-Path \$env:SystemRoot 'System32\\robocopy.exe'
& \$robocopy \$src \$dst /E /R:8 /W:2 /NFL /NDL /NJH /NJS /NP | Out-Null
\$code = \$LASTEXITCODE
Write-Log "robocopy exit code \$code"
if (\$code -ge 8) {
  Write-Log 'copy failed'
  exit 1
}
Write-Log 'starting new version'
Start-Process -FilePath \$exe -WorkingDirectory \$dst
Write-Log 'done'
''';
}

/// 解析 GitHub API 最新发行版 JSON；草稿/预发布返回 null；格式非法抛 FormatException。
UpdateRelease? parseLatestReleaseJson(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! Map) throw const FormatException('响应不是 JSON 对象');
  if (decoded['draft'] == true || decoded['prerelease'] == true) return null;
  final tag = (decoded['tag_name'] ?? '').toString().trim();
  final version = AppVersion.tryParse(tag);
  if (tag.isEmpty || version == null) throw const FormatException('tag_name 无效');
  final assets = <UpdateAsset>[];
  final rawAssets = decoded['assets'];
  if (rawAssets is List) {
    for (final item in rawAssets) {
      if (item is! Map) continue;
      final name = (item['name'] ?? '').toString().trim();
      final url = (item['browser_download_url'] ?? '').toString().trim();
      if (name.isEmpty || url.isEmpty) continue;
      var sha = _parseDigest(item['digest']);
      if (sha == null) {
        final alt = (item['sha256'] ?? '').toString().trim().toLowerCase();
        if (_isHexSha256(alt)) sha = alt;
      }
      assets.add(UpdateAsset(
        name: name,
        url: url,
        size: (item['size'] as num?)?.toInt() ?? 0,
        sha256Hex: sha,
      ));
    }
  }
  final notes = (decoded['body'] ?? '').toString().trim();
  final htmlUrl = (decoded['html_url'] ?? '').toString().trim();
  return UpdateRelease(
    version: version,
    tagName: tag,
    title: (decoded['name'] ?? '').toString().trim().isEmpty
        ? '神奇日程管理 $tag'
        : (decoded['name'] ?? '').toString().trim(),
    notes: notes,
    releasePageUrl: htmlUrl.isEmpty
        ? 'https://github.com/$kUpdateRepoOwner/$kUpdateRepoName/releases/tag/$tag'
        : htmlUrl,
    publishedAt: DateTime.tryParse((decoded['published_at'] ?? '').toString()),
    assets: assets,
  );
}

/// 解析 GitHub Releases Atom feed 第一条（最新）entry；失败返回 null。
({String tagName, String notes})? parseLatestReleaseAtom(String body) {
  try {
    final doc = XmlDocument.parse(body);
    Iterable<XmlElement> byLocal(XmlNode node, String local) =>
        node.descendants.whereType<XmlElement>().where((e) => e.name.local == local);
    final entries = byLocal(doc, 'entry').toList();
    if (entries.isEmpty) return null;
    final entry = entries.first;
    String? tag;
    for (final link in byLocal(entry, 'link')) {
      final href = link.getAttribute('href') ?? '';
      final m = RegExp(r'/releases/tag/([^/?#]+)').firstMatch(href);
      if (m != null) {
        tag = Uri.decodeComponent(m.group(1)!);
        break;
      }
    }
    if (tag == null) return null;
    final title = byLocal(entry, 'title').firstOrNull?.innerText.trim() ?? '';
    var notes = byLocal(entry, 'content').firstOrNull?.innerText.trim() ??
        byLocal(entry, 'summary').firstOrNull?.innerText.trim() ??
        '';
    // Atom content 可能为转义后的 HTML，转纯文本简介
    notes = notes
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (notes.length > 1500) notes = '${notes.substring(0, 1500)}…';
    return (tagName: tag, notes: notes.isEmpty ? title : notes);
  } catch (_) {
    return null;
  }
}

String? _parseDigest(Object? raw) {
  if (raw is! String) return null;
  final s = raw.trim().toLowerCase();
  if (s.startsWith('sha256:')) {
    final hex = s.substring('sha256:'.length);
    return _isHexSha256(hex) ? hex : null;
  }
  return _isHexSha256(s) ? s : null;
}

bool _isHexSha256(String s) => RegExp(r'^[0-9a-f]{64}$').hasMatch(s);

/// 解析 `sha256sum` 格式：`<hex>  <filename>` 或 `<hex> *<filename>`。
Map<String, String> parseSha256Sums(String text) {
  final out = <String, String>{};
  for (final line in const LineSplitter().convert(text)) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(trimmed);
    if (m == null) continue;
    final hex = m.group(1)!.toLowerCase();
    final name = m.group(2)!.trim();
    if (name.isEmpty) continue;
    out[name] = hex;
  }
  return out;
}

String _shortError(Object e) {
  final s = e.toString();
  return s.length > 120 ? '${s.substring(0, 120)}…' : s;
}
