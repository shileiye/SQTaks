import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// 内置兜底版本：package_info 不可用（如单元测试环境）时使用，与 pubspec.yaml 保持一致。
const String kAppFallbackVersion = '0.0.9';
const String kAppFallbackBuild = '7';

enum UpdatePlatform { windows, android, macos, ios, linux, other }

UpdatePlatform detectUpdatePlatform() {
  if (kIsWeb) return UpdatePlatform.other;
  if (Platform.isWindows) return UpdatePlatform.windows;
  if (Platform.isAndroid) return UpdatePlatform.android;
  if (Platform.isMacOS) return UpdatePlatform.macos;
  if (Platform.isIOS) return UpdatePlatform.ios;
  if (Platform.isLinux) return UpdatePlatform.linux;
  return UpdatePlatform.other;
}

extension UpdatePlatformX on UpdatePlatform {
  String get key => switch (this) {
        UpdatePlatform.windows => 'windows',
        UpdatePlatform.android => 'android',
        UpdatePlatform.macos => 'macos',
        UpdatePlatform.ios => 'ios',
        UpdatePlatform.linux => 'linux',
        UpdatePlatform.other => 'other',
      };

  String get label => switch (this) {
        UpdatePlatform.windows => 'Windows x64',
        UpdatePlatform.android => 'Android',
        UpdatePlatform.macos => 'macOS',
        UpdatePlatform.ios => 'iOS',
        UpdatePlatform.linux => 'Linux',
        UpdatePlatform.other => '当前平台',
      };

  /// 是否支持全自动替换/安装并重启（Windows 替换脚本、Android 系统安装器）。
  bool get supportsAutoInstall =>
      this == UpdatePlatform.windows || this == UpdatePlatform.android;

  /// iOS 不允许侧载自更新，仅检测并跳转发行页。
  bool get supportsDownload => this != UpdatePlatform.ios && this != UpdatePlatform.other;
}

class AppInfo {
  final String version;
  final String buildNumber;
  final UpdatePlatform platform;

  const AppInfo({
    required this.version,
    required this.buildNumber,
    required this.platform,
  });

  AppVersion get parsedVersion =>
      AppVersion.tryParse(version) ?? const AppVersion(major: 0, minor: 0, patch: 0);

  String get versionLabel =>
      'v$version${buildNumber.isNotEmpty ? '（构建 $buildNumber）' : ''}';
}

class AppInfoService {
  /// 读取当前版本与运行平台；任何异常均回退内置版本，保证设置页可展示。
  static Future<AppInfo> load({UpdatePlatform? platform}) async {
    final p = platform ?? detectUpdatePlatform();
    var version = kAppFallbackVersion;
    var build = kAppFallbackBuild;
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.trim().isNotEmpty) version = info.version.trim();
      if (info.buildNumber.trim().isNotEmpty) build = info.buildNumber.trim();
    } catch (_) {}
    return AppInfo(version: version, buildNumber: build, platform: p);
  }
}

/// 语义化版本：支持 `v1.2.3`、`1.2`、`1.2.3-beta.1`、`0.0.6+6`。
class AppVersion implements Comparable<AppVersion> {
  final int major;
  final int minor;
  final int patch;
  final String? prerelease;
  final int? build;

  const AppVersion({
    required this.major,
    required this.minor,
    required this.patch,
    this.prerelease,
    this.build,
  });

  static AppVersion? tryParse(String? raw) {
    if (raw == null) return null;
    var s = raw.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
    int? build;
    final plus = s.indexOf('+');
    if (plus >= 0) {
      build = int.tryParse(s.substring(plus + 1));
      s = s.substring(0, plus);
    }
    String? pre;
    final dash = s.indexOf('-');
    if (dash >= 0) {
      pre = s.substring(dash + 1).trim();
      if (pre.isEmpty) pre = null;
      s = s.substring(0, dash);
    }
    final parts = s.split('.');
    if (parts.isEmpty || parts.length > 3) return null;
    final nums = <int>[];
    for (final part in parts) {
      final n = int.tryParse(part);
      if (n == null || n < 0) return null;
      nums.add(n);
    }
    return AppVersion(
      major: nums[0],
      minor: nums.length > 1 ? nums[1] : 0,
      patch: nums.length > 2 ? nums[2] : 0,
      prerelease: pre,
      build: build,
    );
  }

  bool get isPrerelease => prerelease != null && prerelease!.isNotEmpty;

  @override
  int compareTo(AppVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    // 正式版高于同号预发布版
    if (prerelease == null && other.prerelease == null) return 0;
    if (prerelease == null) return 1;
    if (other.prerelease == null) return -1;
    final a = prerelease!.split('.');
    final b = other.prerelease!.split('.');
    final len = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < len; i++) {
      if (i >= a.length) return -1;
      if (i >= b.length) return 1;
      final na = int.tryParse(a[i]);
      final nb = int.tryParse(b[i]);
      int cmp;
      if (na != null && nb != null) {
        cmp = na.compareTo(nb);
      } else if (na != null) {
        cmp = -1; // 数字标识符优先级低于字符标识符（SemVer 2.0）
      } else if (nb != null) {
        cmp = 1;
      } else {
        cmp = a[i].compareTo(b[i]);
      }
      if (cmp != 0) return cmp;
    }
    return 0;
  }

  bool isNewerThan(AppVersion other) => compareTo(other) > 0;

  @override
  String toString() =>
      '$major.$minor.$patch${prerelease != null ? '-$prerelease' : ''}${build != null ? '+$build' : ''}';

  @override
  bool operator ==(Object other) =>
      other is AppVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch, prerelease);
}
