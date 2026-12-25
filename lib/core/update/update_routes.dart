import 'update_mirrors.dart';

/// v0.1.1 更新线路模型：内置加速镜像 / GitHub 直连 / 用户自定义前缀代理。
enum UpdateRouteKind { direct, mirror, custom }

class UpdateRoute {
  /// 存储与 UI 识别键：`direct`、镜像前缀、`custom`。
  final String key;
  final String label;
  /// 代理前缀；GitHub 直连为空字符串。
  final String prefix;
  final UpdateRouteKind kind;

  const UpdateRoute({
    required this.key,
    required this.label,
    required this.prefix,
    required this.kind,
  });

  String get host => prefix.isEmpty ? 'github.com' : (Uri.tryParse(prefix)?.host ?? prefix);

  bool get isDirect => kind == UpdateRouteKind.direct;
  bool get isCustom => kind == UpdateRouteKind.custom;
}

const Map<String, String> kMirrorRouteLabels = {
  'https://github.cnxiaobai.com/': 'cnxiaobai 加速',
  'https://gh-proxy.org/': 'gh-proxy.org',
  'https://ghproxy.net/': 'ghproxy.net',
  'https://v6.gh-proxy.org/': 'gh-proxy IPv6',
  'https://ghproxy.oscode.top/': 'oscode 加速',
  'https://fastgit.cc/': 'FastGit 加速',
  'https://xsadwsd.kdns.fr/': 'KDNS 加速',
  'https://tvv.tw/': 'tvv.tw',
  'https://gh-proxy.com/': 'gh-proxy.com',
};

UpdateRoute directRoute() => const UpdateRoute(
      key: 'direct',
      label: 'GitHub 直连',
      prefix: '',
      kind: UpdateRouteKind.direct,
    );

UpdateRoute mirrorRoute(String prefix) => UpdateRoute(
      key: prefix,
      label: kMirrorRouteLabels[prefix] ?? (Uri.tryParse(prefix)?.host ?? prefix),
      prefix: prefix,
      kind: UpdateRouteKind.mirror,
    );

UpdateRoute customRoute(String normalizedPrefix) => UpdateRoute(
      key: 'custom',
      label: '自定义线路',
      prefix: normalizedPrefix,
      kind: UpdateRouteKind.custom,
    );

/// 内置线路（加速镜像 + GitHub 直连）。
List<UpdateRoute> builtinRoutes({bool preferMirrors = true}) {
  final mirrors = kAssetMirrorPrefixes.map(mirrorRoute).toList();
  return preferMirrors ? [...mirrors, directRoute()] : [directRoute(), ...mirrors];
}

/// 规范化自定义线路前缀：
/// - 去除首尾空白；缺少协议时自动补 `https://`；
/// - 仅接受 http / https 且包含 host 的地址，拒绝查询串/片段/空白；
/// - 确保以 `/` 结尾，保证 `前缀 + 原始地址` 拼接正确。
String? normalizeCustomRoutePrefix(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return null;
  if (s.contains(RegExp(r'\s'))) return null;
  if (s.contains('://')) {
    if (!s.startsWith('http://') && !s.startsWith('https://')) return null;
  } else {
    s = 'https://$s';
  }
  final uri = Uri.tryParse(s);
  if (uri == null || uri.host.isEmpty) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  if (uri.hasQuery || uri.hasFragment) return null;
  if (!s.endsWith('/')) s = '$s/';
  return s;
}

String routeLabelForKey(String? key, {String? customPrefix}) {
  if (key == null || key.isEmpty) return '未知线路';
  if (key == 'direct') return 'GitHub 直连';
  if (key == 'custom') return '自定义线路';
  final label = kMirrorRouteLabels[key];
  if (label != null) return label;
  if (customPrefix != null && key == customPrefix) return '自定义线路';
  return Uri.tryParse(key)?.host ?? key;
}

/// 用户线路选择（持久化于设置项 `update_route_mode` / `update_custom_route`）。
class UpdateRouteSelection {
  /// `auto` | `direct` | 内置镜像前缀 | `custom`
  final String mode;
  final String? customPrefix;
  final bool preferMirrors;

  const UpdateRouteSelection({
    this.mode = 'auto',
    this.customPrefix,
    this.preferMirrors = true,
  });

  factory UpdateRouteSelection.fromSettings(Map<String, String> settings) {
    final rawMode = (settings['update_route_mode'] ?? 'auto').trim();
    final custom = normalizeCustomRoutePrefix(settings['update_custom_route'] ?? '');
    final prefer = (settings['update_prefer_mirrors'] ?? '1') != '0';
    if (rawMode == 'auto' || rawMode == 'direct') {
      return UpdateRouteSelection(mode: rawMode, customPrefix: custom, preferMirrors: prefer);
    }
    if (rawMode == 'custom') {
      // 自定义地址无效时回退到自动测速，避免更新完全不可用
      if (custom == null) {
        return UpdateRouteSelection(mode: 'auto', customPrefix: null, preferMirrors: prefer);
      }
      return UpdateRouteSelection(mode: 'custom', customPrefix: custom, preferMirrors: prefer);
    }
    if (kAssetMirrorPrefixes.contains(rawMode)) {
      return UpdateRouteSelection(mode: rawMode, customPrefix: custom, preferMirrors: prefer);
    }
    return UpdateRouteSelection(mode: 'auto', customPrefix: custom, preferMirrors: prefer);
  }

  bool get isAuto => mode == 'auto';

  /// 明确指定的线路；自动模式返回 null。
  UpdateRoute? get explicitRoute {
    if (isAuto) return null;
    if (mode == 'direct') return directRoute();
    if (mode == 'custom') {
      final custom = customPrefix;
      if (custom == null) return null;
      return customRoute(custom);
    }
    return mirrorRoute(mode);
  }

  /// 自动模式下参与测速与候选下载的全部线路（镜像 + 自定义 + 直连）。
  List<UpdateRoute> get autoRoutes {
    final out = <UpdateRoute>[];
    if (preferMirrors) {
      for (final p in kAssetMirrorPrefixes) {
        out.add(mirrorRoute(p));
      }
      final custom = customPrefix;
      if (custom != null) out.add(customRoute(custom));
      out.add(directRoute());
    } else {
      out.add(directRoute());
      final custom = customPrefix;
      if (custom != null) out.add(customRoute(custom));
      for (final p in kAssetMirrorPrefixes) {
        out.add(mirrorRoute(p));
      }
    }
    return out;
  }

  /// 摘要文案（设置页/更新弹窗显示当前选择）。
  String get summaryLabel {
    if (isAuto) return customPrefix == null ? '自动测速（最快）' : '自动测速（含自定义线路）';
    if (mode == 'direct') return '指定线路 · GitHub 直连';
    if (mode == 'custom') return '自定义线路 · ${Uri.tryParse(customPrefix ?? '')?.host ?? '未设置'}';
    return '指定线路 · ${routeLabelForKey(mode)}';
  }
}

enum RouteProbeStatus { testing, success, failed }

/// 单条线路测速结果 / 测速过程事件。
class RouteSpeedResult {
  final UpdateRoute route;
  final RouteProbeStatus status;
  final double? speedBytesPerSecond;
  final int? latencyMs;
  final String? error;
  final bool selected;

  const RouteSpeedResult({
    required this.route,
    required this.status,
    this.speedBytesPerSecond,
    this.latencyMs,
    this.error,
    this.selected = false,
  });

  bool get ok => status == RouteProbeStatus.success;

  RouteSpeedResult copyWith({
    RouteProbeStatus? status,
    double? speedBytesPerSecond,
    int? latencyMs,
    String? error,
    bool? selected,
  }) =>
      RouteSpeedResult(
        route: route,
        status: status ?? this.status,
        speedBytesPerSecond: speedBytesPerSecond ?? this.speedBytesPerSecond,
        latencyMs: latencyMs ?? this.latencyMs,
        error: error ?? this.error,
        selected: selected ?? this.selected,
      );
}
