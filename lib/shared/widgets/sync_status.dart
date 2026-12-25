import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_status.dart';
import '../../core/theme/app_theme.dart';
import 'common.dart';

/// v0.1.0 统一同步状态胶囊：顶栏、联系人、日历清单等所有入口共用同一状态口径。
class SyncStatusPill extends ConsumerWidget {
  const SyncStatusPill({super.key, this.compact = false, this.onTap});

  final bool compact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncStatusProvider);
    final c = colorsOf(context);
    final label = formatSyncStatus(status, verbose: !compact);
    final color = status.running
        ? c.primary
        : status.hasError
            ? c.danger
            : status.latestSuccessAt == null
                ? c.textSub
                : c.success;
    final bg = status.running
        ? c.primary.withValues(alpha: 0.12)
        : status.hasError
            ? c.danger.withValues(alpha: 0.12)
            : c.surfaceAlt;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (status.running) ...[
              SizedBox(
                width: 10,
                height: 10,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(color),
                ),
              ),
              const SizedBox(width: 6),
            ] else
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
            if (!compact) const SizedBox(width: 6),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: compact ? 120 : 260),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: compact ? 10 : 11, fontWeight: FontWeight.w600, color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 实时同步状态横幅：阶段、进度、逐源状态与最近成功时间统一展示。
class SyncStatusBanner extends ConsumerWidget {
  const SyncStatusBanner({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncStatusProvider);
    final c = colorsOf(context);
    final running = status.running;
    final color = status.hasError
        ? c.danger
        : running
            ? c.primary
            : c.success;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: running ? c.primary.withValues(alpha: 0.10) : c.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (running) ...[
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(color),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  formatSyncStatus(status, verbose: true),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color),
                ),
              ),
            ],
          ),
          if (running && status.totalSources > 0) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: status.progress ?? 0,
                minHeight: 4,
                backgroundColor: c.divider,
                valueColor: AlwaysStoppedAnimation<Color>(c.primary),
              ),
            ),
          ],
          if (!compact && status.message != null && status.message!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              status.message!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: c.textSub),
            ),
          ],
          if (!compact && status.sources.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final s in status.sources.values)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(s.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: c.text)),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      switch (s.state) {
                        SourceSyncState.running => '同步中',
                        SourceSyncState.success =>
                          '已同步 ${formatLastSyncTime(s.lastSuccessAt)}',
                        SourceSyncState.error => '失败 · 保留上次成功时间',
                        SourceSyncState.idle => '待机',
                      },
                      style: TextStyle(fontSize: 10, color: switch (s.state) {
                        SourceSyncState.running => c.primary,
                        SourceSyncState.success => c.success,
                        SourceSyncState.error => c.danger,
                        SourceSyncState.idle => c.textSub,
                      }),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
