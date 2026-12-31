import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_status.dart';
import '../../core/theme/app_theme.dart';
import 'adaptive_scaffold.dart';

/// v0.4.0 应用壳层（设计稿「纸窗导航」）：
/// - 宽屏 ≥900：左侧 232px 侧栏（品牌 + 版本胶囊 + 更新金点 + 五项导航 + 同步状态）；
/// - 窄屏：顶部品牌栏 + 底部悬浮胶囊导航（内容区为导航预留空间）。
class AppShell extends ConsumerWidget {
  const AppShell({
    super.key,
    required this.view,
    required this.onViewChanged,
    required this.child,
    this.conflictCount = 0,
    this.onSyncNow,
    this.versionText,
    this.hasUpdate = false,
    this.onTapVersion,
  });

  final AppView view;
  final ValueChanged<AppView> onViewChanged;
  final Widget child;
  final int conflictCount;
  final VoidCallback? onSyncNow;
  final String? versionText;
  final bool hasUpdate;
  final VoidCallback? onTapVersion;

  static const wideBreakpoint = 900.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final wide = MediaQuery.sizeOf(context).width >= wideBreakpoint;
    final sync = ref.watch(syncStatusProvider);

    final nav = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final v in AppView.values)
          _NavButton(
            c: c,
            view: v,
            selected: v == view,
            wide: wide,
            badge: v == AppView.more ? conflictCount : 0,
            onTap: () => onViewChanged(v),
          ),
      ],
    );

    final brand = Padding(
      padding: EdgeInsets.symmetric(horizontal: wide ? 4 : 8),
      child: _BrandRow(c: c, versionText: versionText, hasUpdate: hasUpdate, onTapVersion: onTapVersion, compact: !wide),
    );

    if (wide) {
      return Scaffold(
        backgroundColor: c.bg,
        body: Row(children: [
          Container(
            width: 232,
            decoration: BoxDecoration(
              color: c.sidebar,
              border: Border(right: BorderSide(color: c.divider, width: 1)),
            ),
            padding: const EdgeInsets.fromLTRB(16, 22, 16, 18),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              brand,
              const SizedBox(height: 26),
              nav,
              const Spacer(),
              if (onSyncNow != null)
                _SyncFooter(c: c, status: sync, onSyncNow: onSyncNow!),
            ]),
          ),
          Expanded(child: child),
        ]),
      );
    }

    return Scaffold(
      backgroundColor: c.bg,
      body: Column(children: [
        Container(
          color: c.surface,
          padding: EdgeInsets.only(
              top: MediaQuery.paddingOf(context).top + 8, left: 16, right: 16, bottom: 10),
          child: brand,
        ),
        Expanded(child: child),
      ]),
      bottomNavigationBar: _BottomPillNav(c: c, view: view, onViewChanged: onViewChanged, badge: conflictCount),
    );
  }
}

class _BrandRow extends StatelessWidget {
  const _BrandRow({
    required this.c,
    this.versionText,
    this.hasUpdate = false,
    this.onTapVersion,
    this.compact = false,
  });

  final ScheduleColors c;
  final String? versionText;
  final bool hasUpdate;
  final VoidCallback? onTapVersion;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      MountainMark(size: compact ? 30 : 34),
      const SizedBox(width: 10),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('神奇日程', style: TextStyle(
              fontSize: compact ? 16 : 18, fontWeight: FontWeight.w700, color: c.text, letterSpacing: 1.5)),
          if (!compact)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text('系统 · 缓存 · 远程 同步中介',
                  style: TextStyle(fontSize: 10.5, color: c.textFaint)),
            ),
        ]),
      ),
      _VersionChip(c: c, text: versionText ?? 'v0.4.0', hasUpdate: hasUpdate, onTap: onTapVersion),
    ]);
  }
}

/// 页头版本胶囊：正常可点进入「关于与更新」；检测到更新时金色提示 + 呼吸点。
class _VersionChip extends StatefulWidget {
  const _VersionChip({required this.c, required this.text, this.hasUpdate = false, this.onTap});
  final ScheduleColors c;
  final String text;
  final bool hasUpdate;
  final VoidCallback? onTap;
  @override
  State<_VersionChip> createState() => _VersionChipState();
}

class _VersionChipState extends State<_VersionChip> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))
        ..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final chip = InkWell(
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(99),
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: widget.hasUpdate ? c.gold.withValues(alpha: 0.16) : c.surfaceAlt,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: widget.hasUpdate ? c.gold.withValues(alpha: 0.5) : c.divider),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(widget.text,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600,
                  color: widget.hasUpdate ? c.gold : c.textSub, letterSpacing: 0.3)),
          if (widget.hasUpdate) ...[
            const SizedBox(width: 5),
            FadeTransition(
              opacity: Tween(begin: 0.35, end: 1.0).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
              child: Icon(Icons.arrow_upward_rounded, size: 12, color: c.gold),
            ),
          ],
        ]),
      ),
    );
    return chip;
  }
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.c,
    required this.view,
    required this.selected,
    required this.wide,
    required this.badge,
    required this.onTap,
  });

  final ScheduleColors c;
  final AppView view;
  final bool selected;
  final bool wide;
  final int badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? c.primary : c.textSub;
    return Padding(
      padding: EdgeInsets.only(bottom: wide ? 6 : 0),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          height: wide ? 44 : double.infinity,
          padding: EdgeInsets.symmetric(horizontal: wide ? 12 : 2),
          decoration: BoxDecoration(
            color: selected ? c.tint : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? c.primary.withValues(alpha: 0.35) : Colors.transparent),
          ),
          child: wide
              ? Row(children: [
                  Icon(selected ? view.iconActive : view.icon, size: 20, color: fg),
                  const SizedBox(width: 10),
                  Expanded(child: Text(view.label, style: TextStyle(
                      fontSize: 14, fontWeight: selected ? FontWeight.w700 : FontWeight.w500, color: fg))),
                  if (badge > 0) _Badge(c: c, count: badge),
                ])
              : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Stack(clipBehavior: Clip.none, children: [
                    Icon(selected ? view.iconActive : view.icon, size: 22, color: fg),
                    if (badge > 0)
                      Positioned(top: -4, right: -8, child: _Badge(c: c, count: badge)),
                  ]),
                  const SizedBox(height: 3),
                  Text(view.label, style: TextStyle(fontSize: 10, fontWeight:
                      selected ? FontWeight.w700 : FontWeight.w500, color: fg)),
                ]),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.c, required this.count});
  final ScheduleColors c;
  final int count;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
        decoration: BoxDecoration(color: c.gold, borderRadius: BorderRadius.circular(99)),
        constraints: const BoxConstraints(minWidth: 18),
        child: Text(count > 99 ? '99+' : '$count', textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Colors.white)),
      );
}

class _BottomPillNav extends StatelessWidget {
  const _BottomPillNav({
    required this.c,
    required this.view,
    required this.onViewChanged,
    required this.badge,
  });
  final ScheduleColors c;
  final AppView view;
  final ValueChanged<AppView> onViewChanged;
  final int badge;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: Theme.of(context).copyWith(splashFactory: NoSplash.splashFactory),
      child: SafeArea(
        top: false,
        child: Container(
          margin: const EdgeInsets.fromLTRB(14, 4, 14, 10),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: c.divider),
            boxShadow: [
              BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 18, offset: const Offset(0, 6)),
            ],
          ),
          height: 64,
          child: Row(children: [
            for (final v in AppView.values)
              Expanded(
                child: InkWell(
                  onTap: () => onViewChanged(v),
                  borderRadius: BorderRadius.circular(16),
                  child: _NavButton(c: c, view: v, selected: v == view, wide: false,
                      badge: v == AppView.more ? badge : 0, onTap: () => onViewChanged(v)),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class _SyncFooter extends StatelessWidget {
  const _SyncFooter({required this.c, required this.status, required this.onSyncNow});
  final ScheduleColors c;
  final SyncStatus status;
  final VoidCallback onSyncNow;

  @override
  Widget build(BuildContext context) {
    final text = formatSyncStatus(status);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.divider),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          status.running
              ? SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 2, color: c.primary))
              : Icon(status.hasError ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
                  size: 15, color: status.hasError ? c.warning : c.success),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(fontSize: 11.5, color: c.textSub, fontWeight: FontWeight.w600),
              maxLines: 1, overflow: TextOverflow.ellipsis)),
        ]),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          height: 36,
          child: FilledButton.icon(
            onPressed: status.running ? null : onSyncNow,
            icon: Icon(status.running ? Icons.hourglass_top_rounded : Icons.sync_rounded, size: 16),
            label: Text(status.running ? '同步中…' : '立即同步', style: const TextStyle(fontSize: 13)),
            style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
          ),
        ),
      ]),
    );
  }
}
