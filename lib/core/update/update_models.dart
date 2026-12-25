import 'app_version.dart';

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}

String formatSpeed(double bytesPerSecond) {
  if (bytesPerSecond <= 0) return '';
  if (bytesPerSecond < 1024) return '${bytesPerSecond.toStringAsFixed(0)} B/s';
  if (bytesPerSecond < 1024 * 1024) {
    return '${(bytesPerSecond / 1024).toStringAsFixed(0)} KB/s';
  }
  return '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB/s';
}

class UpdateAsset {
  final String name;
  final String url;
  final int size;
  /// 官方 SHA-256（小写 64 位十六进制），来自 GitHub API asset digest 或 SHA256SUMS.txt。
  final String? sha256Hex;

  const UpdateAsset({
    required this.name,
    required this.url,
    this.size = 0,
    this.sha256Hex,
  });

  UpdateAsset copyWith({String? sha256Hex}) => UpdateAsset(
        name: name,
        url: url,
        size: size,
        sha256Hex: sha256Hex ?? this.sha256Hex,
      );
}

class UpdateRelease {
  final AppVersion version;
  final String tagName;
  final String title;
  final String notes;
  final String releasePageUrl;
  final DateTime? publishedAt;
  final List<UpdateAsset> assets;

  /// 是否为「API 不可用时的兜底结果」：仅能解析到版本号与约定资产地址。
  final bool partial;

  const UpdateRelease({
    required this.version,
    required this.tagName,
    required this.title,
    required this.notes,
    required this.releasePageUrl,
    this.publishedAt,
    this.assets = const [],
    this.partial = false,
  });
}

class UpdateCheckResult {
  final bool ok;
  final bool hasUpdate;
  final UpdateRelease? release;
  final UpdateAsset? asset;
  final bool installSupported;
  final String? error;
  final List<String> attempts;

  const UpdateCheckResult({
    required this.ok,
    required this.hasUpdate,
    this.release,
    this.asset,
    this.installSupported = false,
    this.error,
    this.attempts = const [],
  });

  const UpdateCheckResult.error(String message, {this.attempts = const []})
      : ok = false,
        hasUpdate = false,
        release = null,
        asset = null,
        installSupported = false,
        error = message;
}

class DownloadProgress {
  final int received;
  final int total;
  final double bytesPerSecond;
  final String currentUrl;
  final int attemptIndex;
  final int attemptCount;

  const DownloadProgress({
    required this.received,
    required this.total,
    required this.bytesPerSecond,
    required this.currentUrl,
    required this.attemptIndex,
    required this.attemptCount,
  });

  int get percent {
    if (total <= 0) return 0;
    final p = (received * 100 / total).floor();
    return p.clamp(0, 100);
  }

  double? get fraction => total > 0 ? (received / total).clamp(0.0, 1.0) : null;

  String get host {
    final host = Uri.tryParse(currentUrl)?.host ?? '';
    return host.isEmpty ? currentUrl : host;
  }
}

class DownloadOutcome {
  final String filePath;
  final UpdateAsset asset;
  final bool verified;
  final String? verifiedSha256;
  final String mirrorKey;
  final String usedUrl;

  const DownloadOutcome({
    required this.filePath,
    required this.asset,
    required this.verified,
    this.verifiedSha256,
    required this.mirrorKey,
    required this.usedUrl,
  });
}

class WindowsApplyPlan {
  final String stagingDir;
  final String installDir;
  final String scriptPath;
  final String logPath;
  final String exePath;
  final String version;

  /// 旧进程 PID：原生更新器等待其退出后替换文件（为空时使用当前进程 PID）。
  final int? parentPid;

  const WindowsApplyPlan({
    required this.stagingDir,
    required this.installDir,
    required this.scriptPath,
    required this.logPath,
    required this.exePath,
    required this.version,
    this.parentPid,
  });
}

class UpdateException implements Exception {
  final String message;
  final List<String> details;
  const UpdateException(this.message, {this.details = const []});
  @override
  String toString() => message;
}

class DownloadCancelledException implements Exception {
  const DownloadCancelledException();
  @override
  String toString() => '已取消下载';
}

/// 按当前运行平台从发行版资产中选择可安装包。
UpdateAsset? selectAssetForPlatform(List<UpdateAsset> assets, UpdatePlatform platform) {
  bool matches(UpdateAsset a) {
    final n = a.name.toLowerCase();
    switch (platform) {
      case UpdatePlatform.windows:
        return n.contains('windows') && n.endsWith('.zip');
      case UpdatePlatform.android:
        return n.endsWith('.apk');
      case UpdatePlatform.macos:
        return (n.contains('macos') || n.contains('darwin') || n.contains('osx')) &&
            (n.endsWith('.dmg') || n.endsWith('.zip'));
      case UpdatePlatform.linux:
        return n.contains('linux') &&
            (n.endsWith('.appimage') || n.endsWith('.tar.gz') || n.endsWith('.zip'));
      case UpdatePlatform.ios:
      case UpdatePlatform.other:
        return false;
    }
  }

  final matched = assets.where(matches).toList();
  if (matched.isEmpty) return null;
  if (platform == UpdatePlatform.windows) {
    final x64 = matched.where((a) => a.name.toLowerCase().contains('x64')).toList();
    if (x64.isNotEmpty) return x64.first;
  }
  return matched.first;
}

/// API 全部不可用时的兜底资产名（本项目 Release 资产命名固定）。
String? fallbackAssetName(UpdatePlatform platform, String version) {
  switch (platform) {
    case UpdatePlatform.windows:
      return 'SQTaks-v$version-windows-x64.zip';
    case UpdatePlatform.android:
      return 'SQTaks-v$version-android.apk';
    case UpdatePlatform.macos:
      return 'SQTaks-v$version-macos.zip';
    case UpdatePlatform.linux:
      return 'SQTaks-v$version-linux.tar.gz';
    case UpdatePlatform.ios:
    case UpdatePlatform.other:
      return null;
  }
}
