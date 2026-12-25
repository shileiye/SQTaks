import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/update/app_version.dart';
import '../../core/update/update_controller.dart';
import '../../core/update/update_models.dart';
import 'update_route_selector.dart';
import 'update_section.dart';

/// 打开「软件更新」弹窗：主界面左上角升级图标与升级提示共用。
Future<void> showUpdateDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => const UpdateDialog(),
  );
}

/// 软件更新弹窗：展示新版本更新说明、大小/日期与下载安装进度，
/// 与设置页「关于与更新」共享同一个 UpdateController 状态；关闭弹窗不会中断下载。
class UpdateDialog extends ConsumerWidget {
  const UpdateDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final info = ref.watch(appInfoProvider).value ??
        AppInfo(
          version: kAppFallbackVersion,
          buildNumber: kAppFallbackBuild,
          platform: detectUpdatePlatform(),
        );
    final state = ref.watch(updateControllerProvider);
    final controller = ref.read(updateControllerProvider.notifier);
    final screen = MediaQuery.sizeOf(context);
    final width = screen.width < 600 ? screen.width - 24 : 540.0;
    final release = state.release;
    final notes = release?.notes.trim() ?? '';

    String title;
    switch (state.phase) {
      case UpdatePhase.idle:
        title = '软件更新';
      case UpdatePhase.checking:
        title = '正在检查更新…';
      case UpdatePhase.upToDate:
        title = '已是最新版本';
      case UpdatePhase.available:
        title = '发现新版本 v${release?.version ?? ''}';
      case UpdatePhase.speedTesting:
        title = '正在测速下载线路…';
      case UpdatePhase.downloading:
      case UpdatePhase.verifying:
        title = '正在下载 v${release?.version ?? ''}…';
      case UpdatePhase.readyToInstall:
        title = '安装包已就绪';
      case UpdatePhase.permissionRequired:
        title = '需要安装权限';
      case UpdatePhase.installing:
        title = '正在准备安装…';
      case UpdatePhase.error:
        title = state.failedStage == UpdateFailureStage.check ? '检查更新失败' : '更新未完成';
    }

    final parts = <String>[
      '当前 v${info.version}',
      info.platform.label,
      if (state.asset != null && state.asset!.size > 0) formatBytes(state.asset!.size),
      if (release?.publishedAt != null) _dateLabel(release!.publishedAt!),
    ];

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(12),
      child: Container(
        key: const Key('update-dialog'),
        width: width,
        constraints: BoxConstraints(maxHeight: screen.height * 0.86),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 10, 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(color: c.primary, borderRadius: BorderRadius.circular(12)),
                    child: Icon(Icons.system_update_alt, size: 20, color: c.onPrimary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            key: const Key('update-dialog-title'),
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.text)),
                        const SizedBox(height: 3),
                        Text(parts.join(' · '),
                            style: TextStyle(fontSize: 11, color: c.textSub)),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const Key('update-dialog-close'),
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, color: c.textSub),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (notes.isNotEmpty) ...[
                      Container(
                        key: const Key('update-dialog-notes'),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: c.surfaceAlt,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          notes,
                          style: TextStyle(fontSize: 11.5, color: c.textSub, height: 1.55),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    const UpdateRouteSummaryRow(keyPrefix: 'update-dialog-route'),
                    const SizedBox(height: 10),
                    UpdateStatusPanel(
                      keyPrefix: 'update-dialog',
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
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
              child: Row(
                children: [
                  TextButton(
                    key: const Key('update-dialog-release'),
                    onPressed: controller.openReleasePage,
                    child: const Text('查看发行页'),
                  ),
                  const Spacer(),
                  TextButton(
                    key: const Key('update-dialog-later'),
                    onPressed: () => Navigator.pop(context),
                    child: const Text('稍后提醒'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _dateLabel(DateTime d) {
    final l = d.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)}';
  }
}
