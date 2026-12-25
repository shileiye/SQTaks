import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/update/app_version.dart';
import '../../core/update/update_controller.dart';
import '../../core/update/update_models.dart';
import '../../core/update/update_routes.dart';
import 'update_route_selector.dart';

/// 设置页「关于与更新」：版本信息、按平台检测 GitHub 最新发行版、多线路自动下载与安装。
class UpdateSection extends ConsumerStatefulWidget {
  const UpdateSection({super.key});

  @override
  ConsumerState<UpdateSection> createState() => _UpdateSectionState();
}

class _UpdateSectionState extends ConsumerState<UpdateSection> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(updateControllerProvider.notifier).scheduleAutoCheck();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final settings = ref.watch(settingsProvider).value ?? const <String, String>{};
    final info = ref.watch(appInfoProvider).value ??
        AppInfo(
          version: kAppFallbackVersion,
          buildNumber: kAppFallbackBuild,
          platform: detectUpdatePlatform(),
        );
    final state = ref.watch(updateControllerProvider);
    final controller = ref.read(updateControllerProvider.notifier);
    final actions = ref.read(itemActionsProvider);
    final autoCheck = (settings['auto_update_check'] ?? '1') != '0';
    final preferMirrors = (settings['update_prefer_mirrors'] ?? '1') != '0';

    return Container(
      key: const Key('update-section'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: c.primary,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.calendar_today, size: 18, color: c.onPrimary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('关于与更新',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
                    Text('神奇日程管理 · 本地优先的跨平台日程与任务管理',
                        style: TextStyle(fontSize: 11, color: c.textSub)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _InfoPill(
                key: const Key('app-version-label'),
                icon: Icons.info_outline,
                label: '当前版本 ${info.versionLabel}',
                c: c,
              ),
              _InfoPill(
                key: const Key('app-platform-label'),
                icon: Icons.devices_outlined,
                label: info.platform.label,
                c: c,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text('更新将从 GitHub Releases 获取最新正式版，并按当前平台自动选择安装包。',
              style: TextStyle(fontSize: 11, color: c.textSub, height: 1.4)),
          const SizedBox(height: 12),
          UpdateStatusPanel(
            c: c,
            info: info,
            state: state,
            onCheck: controller.checkForUpdate,
            onDownload: controller.downloadAndInstall,
            onCancel: controller.cancelDownload,
            onInstall: controller.installDownloaded,
            onRetry: controller.retry,
            onReleasePage: controller.openReleasePage,
            onOpenLocation: controller.openDownloadLocation,
            onOpenPermission: controller.openInstallPermissionSettings,
          ),
          const SizedBox(height: 10),
          const UpdateRouteSummaryRow(),
          if (state.phase == UpdatePhase.available &&
              state.release != null &&
              state.release!.notes.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 160),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.surfaceAlt,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SingleChildScrollView(
                child: Text(
                  state.release!.notes.trim(),
                  style: TextStyle(fontSize: 11, color: c.textSub, height: 1.45),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          _OptionSwitch(
            key: const Key('update-auto-check-switch'),
            title: '打开设置页时自动检查更新',
            subtitle: '静默检查新版本并在上方展示，不会自动下载或安装',
            value: autoCheck,
            c: c,
            onChanged: (v) => actions.updateSetting('auto_update_check', v ? '1' : '0'),
          ),
          _OptionSwitch(
            key: const Key('update-mirror-switch'),
            title: '优先使用国内加速线路',
            subtitle: '开启后先尝试国内加速线路再直连 GitHub；关闭后直连优先，失败仍自动切换备用线路',
            value: preferMirrors,
            c: c,
            onChanged: (v) => actions.updateSetting('update_prefer_mirrors', v ? '1' : '0'),
          ),
          const SizedBox(height: 6),
          Text(
            '下载自动尝试多条国内加速线路与 GitHub 直连，单线路超时、失败或校验不通过时自动切换；'
            '安装包将核对官方 SHA-256 摘要。镜像仅代理公开文件，不发送任何账号信息。',
            style: TextStyle(fontSize: 10, color: c.textSub, height: 1.45),
          ),
        ],
      ),
    );
  }
}

class _InfoPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final ScheduleColors c;
  const _InfoPill({super.key, required this.icon, required this.label, required this.c});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: BorderRadius.circular(100),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: c.primary),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.text)),
          ],
        ),
      );
}

/// 版本状态面板：设置页「关于与更新」与主界面「软件更新」弹窗复用同一组件与状态机。
class UpdateStatusPanel extends StatelessWidget {
  final ScheduleColors c;
  final AppInfo info;
  final UpdateState state;
  final VoidCallback onCheck;
  final VoidCallback onDownload;
  final VoidCallback onCancel;
  final VoidCallback onInstall;
  final VoidCallback onRetry;
  final VoidCallback onReleasePage;
  final VoidCallback onOpenLocation;
  final VoidCallback onOpenPermission;
  /// 按钮 Key 前缀：设置页用 `update`，弹窗用 `update-dialog`，避免两处同时存在时冲突。
  final String keyPrefix;

  const UpdateStatusPanel({
    super.key,
    required this.c,
    required this.info,
    required this.state,
    required this.onCheck,
    required this.onDownload,
    required this.onCancel,
    required this.onInstall,
    required this.onRetry,
    required this.onReleasePage,
    required this.onOpenLocation,
    required this.onOpenPermission,
    this.keyPrefix = 'update',
  });

  String get _checkedTime {
    final t = state.lastCheckedAt;
    if (t == null) return '';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}';
  }

  String get _sizeLabel {
    final size = state.asset?.size ?? 0;
    return size > 0 ? formatBytes(size) : '';
  }

  @override
  Widget build(BuildContext context) {
    final phase = state.phase;
    final release = state.release;
    final versionText = release != null ? 'v${release.version}' : '';

    String title;
    String subtitle;
    IconData icon = Icons.cloud_download_outlined;
    Color iconColor = c.primary;

    switch (phase) {
      case UpdatePhase.idle:
        title = '尚未检查更新';
        subtitle = '点击「检查更新」获取 GitHub 最新版本';
      case UpdatePhase.checking:
        icon = Icons.hourglass_top;
        title = '正在检查新版本…';
        subtitle = '正在按当前平台（${info.platform.label}）与版本 v${info.version} 查询 GitHub Releases';
      case UpdatePhase.upToDate:
        icon = Icons.check_circle_outline;
        iconColor = c.success;
        title = '已是最新版本';
        subtitle = '当前 ${info.versionLabel}（${info.platform.label}）为最新正式版'
            '${_checkedTime.isNotEmpty ? ' · 上次检查 $_checkedTime' : ''}';
      case UpdatePhase.available:
        icon = Icons.system_update_alt;
        title = '发现新版本 $versionText';
        final parts = <String>[
          '当前 v${info.version} → 最新 $versionText',
          if (_sizeLabel.isNotEmpty) _sizeLabel,
          if (release?.publishedAt != null) _dateLabel(release!.publishedAt!),
        ];
        subtitle = parts.join(' · ');
        if (state.asset == null) {
          subtitle = '$subtitle\n当前平台暂无匹配安装包，请前往发行页手动下载';
        }
      case UpdatePhase.speedTesting:
        icon = Icons.hourglass_top;
        iconColor = c.primary;
        title = '正在测试下载线路…';
        subtitle = state.message ?? '并发测速全部加速线路与直连，选择最快线路下载';
      case UpdatePhase.downloading:
        icon = Icons.downloading;
        title = '正在下载 $versionText…';
        subtitle = '';
      case UpdatePhase.verifying:
        icon = Icons.verified_outlined;
        title = '正在校验安装包…';
        subtitle = state.message ?? '正在核对官方 SHA-256 摘要，确保下载完整安全';
      case UpdatePhase.readyToInstall:
        icon = Icons.download_done_outlined;
        iconColor = c.success;
        title = state.verified ? '安装包已下载并校验' : '安装包已下载';
        subtitle = state.message ?? '准备安装';
      case UpdatePhase.permissionRequired:
        icon = Icons.security_outlined;
        iconColor = c.warning;
        title = '需要安装权限';
        subtitle = state.message ?? '需要允许本应用安装未知应用';
      case UpdatePhase.installing:
        icon = Icons.hourglass_top;
        title = '正在准备安装…';
        subtitle = state.message ?? '请稍候';
      case UpdatePhase.error:
        icon = Icons.error_outline;
        iconColor = c.danger;
        title = switch (state.failedStage) {
          UpdateFailureStage.download => '下载失败',
          UpdateFailureStage.install => '安装失败',
          _ => '检查更新失败',
        };
        subtitle = state.error ?? '未知错误';
    }

    final progress = state.progress;
    final isProgressPhase = phase == UpdatePhase.speedTesting ||
        phase == UpdatePhase.downloading ||
        phase == UpdatePhase.verifying;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.divider.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: iconColor),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.text)),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(subtitle,
                          style: TextStyle(fontSize: 11, color: c.textSub, height: 1.4)),
                    ],
                    if (phase == UpdatePhase.available &&
                        state.message != null &&
                        state.message!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(state.message!,
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.primary)),
                    ],
                    if (phase == UpdatePhase.error && state.attemptsCount > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          '已自动尝试 ${state.attemptsCount} 条线路（国内加速线路 + GitHub 直连），可重试或前往 Release 页面手动下载。',
                          style: TextStyle(fontSize: 10, color: c.textSub, height: 1.4),
                        ),
                      ),
                    if (phase == UpdatePhase.error &&
                        state.failedStage == UpdateFailureStage.check &&
                        state.diagnosticText.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Container(
                          key: const Key('update-diagnostics'),
                          width: double.infinity,
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: c.surface,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('诊断信息',
                                  style: TextStyle(
                                      fontSize: 10, fontWeight: FontWeight.w600, color: c.textSub)),
                              const SizedBox(height: 2),
                              Text('首个失败原因：${state.diagnosticText}',
                                  style: TextStyle(fontSize: 10, color: c.textSub, height: 1.45)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (state.routeResults.isNotEmpty) ...[
            const SizedBox(height: 8),
            _RouteSpeedList(c: c, results: state.routeResults),
          ],
          if (isProgressPhase) ...[
            const SizedBox(height: 10),
            if (phase == UpdatePhase.verifying || phase == UpdatePhase.speedTesting)
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: const LinearProgressIndicator(minHeight: 6),
              )
            else ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  minHeight: 6,
                  value: progress?.fraction,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      progress == null
                          ? '正在连接下载线路…'
                          : '${formatBytes(progress.received)} / ${formatBytes(progress.total)}'
                              ' · ${progress.percent}%'
                              '${formatSpeed(progress.bytesPerSecond).isNotEmpty ? ' · ${formatSpeed(progress.bytesPerSecond)}' : ''}',
                      style: TextStyle(fontSize: 10, color: c.textSub),
                    ),
                  ),
                  if (progress != null)
                    Text(
                      '线路 ${progress.attemptIndex + 1}/${progress.attemptCount} · ${progress.host}',
                      style: TextStyle(fontSize: 10, color: c.textSub),
                    ),
                ],
              ),
            ],
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _actions(phase),
          ),
        ],
      ),
    );
  }

  String _dateLabel(DateTime d) {
    final l = d.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)}';
  }

  List<Widget> _actions(UpdatePhase phase) {
    final asset = state.asset;
    final canDownload = asset != null && info.platform.supportsDownload;
    switch (phase) {
      case UpdatePhase.idle:
      case UpdatePhase.upToDate:
        return [
          FilledButton.tonalIcon(
            key: Key('$keyPrefix-check-button'),
            onPressed: onCheck,
            icon: const Icon(Icons.refresh, size: 16),
            label: const Text('检查更新'),
          ),
        ];
      case UpdatePhase.checking:
        return [
          FilledButton.tonalIcon(
            key: Key('$keyPrefix-check-button'),
            onPressed: null,
            icon: const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            label: const Text('检查中…'),
          ),
        ];
      case UpdatePhase.available:
        return [
          if (canDownload)
            FilledButton.icon(
              key: Key('$keyPrefix-download-button'),
              onPressed: onDownload,
              icon: const Icon(Icons.download, size: 16),
              label: Text(info.platform.supportsAutoInstall ? '下载并安装' : '下载更新'),
            ),
          OutlinedButton.icon(
            key: Key('$keyPrefix-release-page'),
            onPressed: onReleasePage,
            icon: const Icon(Icons.open_in_new, size: 15),
            label: const Text('查看发行页'),
          ),
        ];
      case UpdatePhase.speedTesting:
        return [
          OutlinedButton.icon(
            key: Key('$keyPrefix-cancel-button'),
            onPressed: onCancel,
            icon: const Icon(Icons.close, size: 16),
            label: const Text('取消测速'),
          ),
        ];
      case UpdatePhase.downloading:
      case UpdatePhase.verifying:
        return [
          OutlinedButton.icon(
            key: Key('$keyPrefix-cancel-button'),
            onPressed: onCancel,
            icon: const Icon(Icons.close, size: 16),
            label: const Text('取消下载'),
          ),
        ];
      case UpdatePhase.readyToInstall:
        return [
          FilledButton.icon(
            key: Key('$keyPrefix-install-button'),
            onPressed: onInstall,
            icon: const Icon(Icons.system_update_alt, size: 16),
            label: Text(switch (info.platform) {
              UpdatePlatform.windows => '安装并重启',
              UpdatePlatform.android => '重新安装 / 打开安装器',
              _ => '打开所在文件夹',
            }),
          ),
          OutlinedButton.icon(
            key: Key('$keyPrefix-release-page'),
            onPressed: onReleasePage,
            icon: const Icon(Icons.open_in_new, size: 15),
            label: const Text('查看发行页'),
          ),
        ];
      case UpdatePhase.permissionRequired:
        return [
          FilledButton.icon(
            key: Key('$keyPrefix-permission-button'),
            onPressed: onOpenPermission,
            icon: const Icon(Icons.security, size: 16),
            label: const Text('前往授权'),
          ),
          OutlinedButton.icon(
            key: Key('$keyPrefix-install-button'),
            onPressed: onInstall,
            icon: const Icon(Icons.refresh, size: 16),
            label: const Text('重新安装'),
          ),
        ];
      case UpdatePhase.installing:
        return [
          FilledButton.icon(
            key: Key('$keyPrefix-installing-button'),
            onPressed: null,
            icon: const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            label: const Text('安装中…'),
          ),
        ];
      case UpdatePhase.error:
        return [
          FilledButton.icon(
            key: Key('$keyPrefix-retry-button'),
            onPressed: onRetry,
            icon: const Icon(Icons.refresh, size: 16),
            label: const Text('重试'),
          ),
          OutlinedButton.icon(
            key: Key('$keyPrefix-release-page'),
            onPressed: onReleasePage,
            icon: const Icon(Icons.open_in_new, size: 15),
            label: const Text('查看发行页 / 手动下载'),
          ),
        ];
    }
  }
}

class _OptionSwitch extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ScheduleColors c;
  final ValueChanged<bool> onChanged;

  const _OptionSwitch({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.c,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
                  Text(subtitle, style: TextStyle(fontSize: 10, color: c.textSub, height: 1.35)),
                ],
              ),
            ),
            Switch(value: value, onChanged: onChanged),
          ],
        ),
      );
}

/// v0.1.1 测速结果列表：逐线路展示测速中/速率与延迟/失败原因，并标记最快线路。
class _RouteSpeedList extends StatelessWidget {
  final ScheduleColors c;
  final List<RouteSpeedResult> results;

  const _RouteSpeedList({required this.c, required this.results});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('update-route-results'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.divider.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final r in results)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: r.status == RouteProbeStatus.success
                          ? (r.selected ? c.primary : c.success)
                          : r.status == RouteProbeStatus.failed
                              ? c.danger
                              : c.textSub,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      r.route.isDirect
                          ? 'GitHub 直连 · github.com'
                          : r.route.isCustom
                              ? '自定义线路 · ${r.route.host}'
                              : '${r.route.label} · ${r.route.host}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: r.selected ? FontWeight.w700 : FontWeight.w500,
                        color: r.selected ? c.primary : c.text,
                      ),
                    ),
                  ),
                  if (r.selected)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: c.primary.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(100),
                        ),
                        child: Text('最快',
                            style: TextStyle(
                                fontSize: 8.5, fontWeight: FontWeight.w700, color: c.primary)),
                      ),
                    ),
                  Text(
                    switch (r.status) {
                      RouteProbeStatus.testing => '测速中…',
                      RouteProbeStatus.success =>
                        '${formatSpeed(r.speedBytesPerSecond ?? 0)}'
                            '${r.latencyMs != null ? ' · ${r.latencyMs}ms' : ''}',
                      RouteProbeStatus.failed => r.error ?? '失败',
                    },
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w600,
                      color: r.status == RouteProbeStatus.failed
                          ? c.danger
                          : r.status == RouteProbeStatus.success
                              ? (r.selected ? c.primary : c.primary)
                              : c.textSub,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
