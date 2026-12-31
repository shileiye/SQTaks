import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/navigation/navigation_provider.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/app_shell.dart';
import '../../shared/widgets/sq.dart';

/// 「更多」主页：二级页导航入口，按重要性与频次排列。
class MoreHome extends ConsumerWidget {
  const MoreHome({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = colorsOf(context);
    final stats = ref.watch(cacheStatsProvider).value ?? const {};
    final conflicts = stats['conflicts'] ?? 0;
    final accounts = ref.watch(syncAccountsProvider).value ?? const [];

    final items = <_MoreItem>[
      _MoreItem(
        id: 'sources',
        icon: Icons.cloud_sync_outlined,
        label: '同步源',
        desc: '系统账号、远程 CalDAV / CardDAV 与配对二维码',
        trailing: accounts.isEmpty ? null : SqTag('${accounts.length} 个来源', color: c.primary),
      ),
      _MoreItem(
        id: 'review',
        icon: Icons.compare_arrows_rounded,
        label: '差异审阅',
        desc: '系统与远端冲突逐条裁决，不静默覆盖',
        badge: conflicts > 0 ? conflicts : null,
      ),
      _MoreItem(
        id: 'cache',
        icon: Icons.inventory_2_outlined,
        label: '缓存检索',
        desc: '只读检索日程、任务与联系人，清理脏数据',
      ),
      _MoreItem(
        id: 'calendars',
        icon: Icons.layers_outlined,
        label: '日历分类',
        desc: '同步开关、显示、颜色与排序',
      ),
      _MoreItem(
        id: 'addressbooks',
        icon: Icons.import_contacts_outlined,
        label: '通讯录分类',
        desc: '通讯录启停、别名与默认写入',
      ),
      _MoreItem(
        id: 'settings',
        icon: Icons.settings_outlined,
        label: '设置',
        desc: '同步、外观、通知、字段映射、桌面与更新',
      ),
    ];

    return SqPageBody(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SqPageHeader(title: '更多', subtitle: '管理同步来源、分类与全部配置'),
        ...items.map((it) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SqCard(
                onTap: () => ref.read(moreRouteProvider.notifier).state = it.id,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                child: Row(children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: c.tint,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(it.icon, size: 21, color: c.primary),
                  ),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(it.label, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: c.text)),
                      const SizedBox(height: 3),
                      Text(it.desc, style: TextStyle(fontSize: 11.5, color: c.textFaint)),
                    ]),
                  ),
                  if (it.badge != null) ...[
                    const SizedBox(width: 8),
                    SqBadge(it.badge!),
                  ],
                  if (it.trailing != null) ...[
                    const SizedBox(width: 8),
                    it.trailing!,
                  ],
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded, color: c.textFaint, size: 22),
                ]),
              ),
            )),
      ]),
    );
  }
}

class _MoreItem {
  const _MoreItem({
    required this.id,
    required this.icon,
    required this.label,
    required this.desc,
    this.badge,
    this.trailing,
  });
  final String id;
  final IconData icon;
  final String label;
  final String desc;
  final int? badge;
  final Widget? trailing;
}

/// 二级页通用包装：圆形返回键 + 标题，点击返回更多主页。
class MoreSubPage extends ConsumerWidget {
  const MoreSubPage({super.key, required this.title, this.subtitle, this.actions, required this.body});
  final String title;
  final String? subtitle;
  final List<Widget>? actions;
  final Widget body;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wide = MediaQuery.sizeOf(context).width >= AppShell.wideBreakpoint;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: EdgeInsets.fromLTRB(wide ? 28 : 16, wide ? 24 : 14, wide ? 28 : 0, 0),
        child: SqPageHeader(
          title: title,
          subtitle: subtitle,
          leading: SqIconButton(
            icon: Icons.arrow_back_rounded,
            tooltip: '返回',
            onTap: () => ref.read(moreRouteProvider.notifier).state = null,
          ),
          actions: actions,
        ),
      ),
      Expanded(child: body),
    ]);
  }
}
