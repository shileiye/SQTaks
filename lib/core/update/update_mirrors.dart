/// GitHub Releases 更新线路常量（2026-12-25 实测筛选）。
/// 国内公益镜像可能变化，统一集中在此维护；任何线路失败都会自动切换下一条。
const String kUpdateRepoOwner = 'shileiye';
const String kUpdateRepoName = 'SQTaks';

const String kGithubApiLatest =
    'https://api.github.com/repos/$kUpdateRepoOwner/$kUpdateRepoName/releases/latest';
const String kGithubReleasesLatest =
    'https://github.com/$kUpdateRepoOwner/$kUpdateRepoName/releases/latest';
const String kGithubReleasesAtom =
    'https://github.com/$kUpdateRepoOwner/$kUpdateRepoName/releases.atom';
const String kReleaseDownloadBase =
    'https://github.com/$kUpdateRepoOwner/$kUpdateRepoName/releases/download';
const String kReleasePageLatest =
    'https://github.com/$kUpdateRepoOwner/$kUpdateRepoName/releases/latest';

/// 支持代理 GitHub API 的加速线路（按实测优先级排序）。
const List<String> kApiMirrorPrefixes = [
  'https://github.cnxiaobai.com/',
  'https://gh-proxy.org/',
  'https://v6.gh-proxy.org/',
  'https://tvv.tw/',
  'https://gh-proxy.com/',
];

/// 支持代理 Releases 资产下载的加速线路（按实测优先级排序）。
const List<String> kAssetMirrorPrefixes = [
  'https://github.cnxiaobai.com/',
  'https://gh-proxy.org/',
  'https://ghproxy.net/',
  'https://v6.gh-proxy.org/',
  'https://ghproxy.oscode.top/',
  'https://fastgit.cc/',
  'https://xsadwsd.kdns.fr/',
  'https://tvv.tw/',
  'https://gh-proxy.com/',
];

/// 线路标识：直连用 'direct' 存储（空字符串在设置项中不便于区分）。
String mirrorKeyOf(String prefix) => prefix.isEmpty ? 'direct' : prefix;

String? prefixFromMirrorKey(String? key) {
  if (key == null || key.isEmpty) return null;
  if (key == 'direct') return '';
  if (key.startsWith('https://')) return key;
  return null;
}

String applyMirrorPrefix(String prefix, String originalUrl) =>
    prefix.isEmpty ? originalUrl : '$prefix$originalUrl';

/// 生成版本检查 API 候选地址（带前缀的镜像 + 直连）。
List<String> apiEndpointCandidates({bool preferMirrors = true}) {
  final mirrors = kApiMirrorPrefixes.map((p) => '$p$kGithubApiLatest').toList();
  if (preferMirrors) return [...mirrors, kGithubApiLatest];
  return [kGithubApiLatest, ...mirrors];
}

/// 生成下载候选前缀顺序：上次成功线路 →（国内镜像 / 直连按偏好）→ 其余兜底。
List<String> assetPrefixOrder({bool preferMirrors = true, String? lastGoodMirrorKey}) {
  final out = <String>[];
  void add(String prefix) {
    if (!out.contains(prefix)) out.add(prefix);
  }

  final last = prefixFromMirrorKey(lastGoodMirrorKey);
  if (last != null) add(last);
  if (preferMirrors) {
    for (final p in kAssetMirrorPrefixes) {
      add(p);
    }
    add('');
  } else {
    add('');
    for (final p in kAssetMirrorPrefixes) {
      add(p);
    }
  }
  return out;
}

List<String> assetUrlCandidates(
  String originalUrl, {
  bool preferMirrors = true,
  String? lastGoodMirrorKey,
}) {
  return assetPrefixOrder(
    preferMirrors: preferMirrors,
    lastGoodMirrorKey: lastGoodMirrorKey,
  ).map((prefix) => applyMirrorPrefix(prefix, originalUrl)).toList();
}
