import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/update/app_version.dart';
import '../../core/update/update_controller.dart';
import '../../core/utils/date_utils.dart';
import '../../features/calendars/calendar_lists_dialog.dart';
import '../../features/settings/update_dialog.dart';
import 'common.dart';

enum AppView { calendar, contacts, agenda, tasks, timeline, sync, settings }

extension AppViewX on AppView {
  String get label => switch (this) {
        AppView.calendar => '日历',
        AppView.contacts => '联系人',
        AppView.agenda => '日程',
        AppView.tasks => '任务',
        AppView.timeline => '时间线',
        AppView.sync => '同步',
        AppView.settings => '设置',
      };
  IconData get icon => switch (this) {
        AppView.calendar => Icons.calendar_month_outlined,
        AppView.contacts => Icons.contacts_outlined,
        AppView.agenda => Icons.view_agenda_outlined,
        AppView.tasks => Icons.checklist_outlined,
        AppView.timeline => Icons.timeline_outlined,
        AppView.sync => Icons.sync_outlined,
        AppView.settings => Icons.settings_outlined,
      };
}

class AdaptiveScaffold extends ConsumerWidget {
  final AppView view;
  final ValueChanged<AppView> onViewChanged;
  final VoidCallback onQuickAdd;
  final Widget child;
  final String title;
  final List<Widget>? actions;
  final Widget? rightPanel;
  final int? calendarMode; // 0=日 1=周 2=月 3=年
  final ValueChanged<int>? onCalendarModeChanged;
  final DateTime anchor;
  final VoidCallback? onToday;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final ValueChanged<DateTime>? onDatePicked;
  final String? searchQuery;
  final ValueChanged<String>? onSearchChanged;

  const AdaptiveScaffold({
    super.key,
    required this.view,
    required this.onViewChanged,
    required this.onQuickAdd,
    required this.child,
    required this.title,
    this.actions,
    this.rightPanel,
    this.calendarMode,
    this.onCalendarModeChanged,
    required this.anchor,
    this.onToday,
    this.onPrev,
    this.onNext,
    this.onDatePicked,
    this.searchQuery,
    this.onSearchChanged,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final width = MediaQuery.sizeOf(context).width;
    final isMobile = width < 600;
    final isPad = width >= 600 && width < 1100;
    final c = colorsOf(context);
    final syncState = ref.watch(syncControllerProvider);
    final accounts = ref.watch(syncAccountsProvider).value ?? const <Map<String, Object?>>[];
    int? latestSync;
    for (final a in accounts) {
      final t = a['last_sync_at'] as int?;
      if (t != null && (latestSync == null || t > latestSync)) latestSync = t;
    }
    final syncLabel = syncState.running
        ? '同步中…'
        : latestSync == null
            ? '本地模式'
            : '已同步 ${formatLastSyncTime(latestSync)}';
    final mobileNav = <AppView>[
      AppView.calendar, AppView.contacts, AppView.tasks, AppView.timeline, AppView.agenda
    ];

    if (isMobile) {
      return Scaffold(
        backgroundColor: c.bg,
        appBar: AppBar(
          backgroundColor: c.surface,
          surfaceTintColor: Colors.transparent,
          // 日历视图的周期标题由下方 MobileDateNavBar 展示，顶栏保持页面名避免重复
          title: Text(view == AppView.calendar ? '日历' : title,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
          actions: [
            if (view == AppView.calendar && calendarMode != null)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: _ModeSwitch(
                  mode: calendarMode!,
                  background: c.surfaceAlt,
                  primary: c.primary,
                  text: c.textSub,
                  onChanged: onCalendarModeChanged,
                  compact: true,
                ),
              ),
            ...?actions,
            PopupMenuButton<AppView>(
              tooltip: '更多',
              icon: Icon(Icons.more_vert, color: c.textSub),
              onSelected: onViewChanged,
              itemBuilder: (_) => [
                for (final v in [AppView.agenda, AppView.timeline, AppView.sync, AppView.settings])
                  PopupMenuItem(
                    value: v,
                    child: Row(children: [
                      Icon(v.icon, size: 18, color: c.textSub),
                      const SizedBox(width: 8),
                      Text(v.label, style: TextStyle(fontSize: 13, color: c.text)),
                    ]),
                  ),
              ],
            ),
          ],
        ),
        floatingActionButton: FloatingActionButton(
          onPressed: onQuickAdd,
          backgroundColor: c.primary,
          foregroundColor: c.onPrimary,
          child: const Icon(Icons.add),
        ),
        bottomNavigationBar: NavigationBar(
          height: 68,
          backgroundColor: c.surface,
          indicatorColor: c.surfaceAlt,
          selectedIndex: mobileNav.contains(view) ? mobileNav.indexOf(view) : 0,
          onDestinationSelected: (i) => onViewChanged(mobileNav[i]),
          destinations: mobileNav.map((v) =>
              NavigationDestination(icon: Icon(v.icon), label: v.label)).toList(),
        ),
        body: SafeArea(
          child: view == AppView.calendar
              ? Column(
                  children: [
                    MobileDateNavBar(
                      title: title,
                      isToday: DateUtilsX.isSameDay(anchor, DateTime.now()),
                      onPrev: onPrev,
                      onNext: onNext,
                      onToday: onToday,
                      onPickDate: onDatePicked == null
                          ? null
                          : () async {
                              final picked = await showDatePicker(
                                context: context,
                                initialDate: anchor,
                                firstDate: DateTime(1970, 1, 1),
                                lastDate: DateTime(2100, 12, 31),
                              );
                              if (picked != null) onDatePicked!(picked);
                            },
                    ),
                    Expanded(child: child),
                  ],
                )
              : child,
        ),
      );
    }

    return Scaffold(
      backgroundColor: c.bg,
      body: Row(
        children: [
          SizedBox(
            width: isPad ? 72 : 240,
            child: Container(
              color: c.sidebar,
              padding: EdgeInsets.symmetric(vertical: 16, horizontal: isPad ? 8 : 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      _Logo(color: c.primary),
                      if (!isPad) ...[
                        const SizedBox(width: 10),
                        Expanded(child: Text('神奇日程', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text))),
                        _SidebarUpgrade(c: c, compact: false),
                      ] else
                        _SidebarUpgrade(c: c, compact: true),
                    ],
                  ),
                  const SizedBox(height: 18),
                  FilledButton.icon(
                    onPressed: onQuickAdd,
                    icon: const Icon(Icons.add, size: 18),
                    label: isPad ? const SizedBox.shrink() : const Text('新建日程'),
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                  ),
                  const SizedBox(height: 18),
                  for (final v in [AppView.calendar, AppView.contacts, AppView.agenda, AppView.tasks, AppView.timeline, AppView.sync, AppView.settings])
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _NavItem(
                        view: v,
                        selected: view == v,
                        compact: isPad,
                        primary: c.primary,
                        surface: c.surface,
                        text: c.text,
                        textSub: c.textSub,
                        onTap: () => onViewChanged(v),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Expanded(child: _CalendarLegend(c: c, compact: isPad)),
                ],
              ),
            ),
          ),
          Expanded(
            child: Column(
              children: [
                Container(
                  height: 64,
                  color: c.surface,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Text(title, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.text)),
                      const SizedBox(width: 12),
                      if (view == AppView.calendar) ...[
                        _ArrowButton(icon: Icons.chevron_left, color: c.textSub, onTap: onPrev),
                        if (onToday != null)
                          TextButton(onPressed: onToday, child: Text('今天', style: TextStyle(color: c.primary))),
                        _ArrowButton(icon: Icons.chevron_right, color: c.textSub, onTap: onNext),
                      ],
                      if (view == AppView.calendar && calendarMode != null) ...[
                        const SizedBox(width: 12),
                        _ModeSwitch(
                          mode: calendarMode!,
                          background: c.surfaceAlt,
                          primary: c.primary,
                          text: c.textSub,
                          onChanged: onCalendarModeChanged,
                        ),
                      ],
                      const Spacer(),
                      if (onSearchChanged != null &&
                          view != AppView.contacts &&
                          view != AppView.sync &&
                          view != AppView.settings)
                        _SearchField(
                          width: isPad ? 150 : 210,
                          textColor: c.text,
                          iconColor: c.textSub,
                          onChanged: onSearchChanged,
                        ),
                      const SizedBox(width: 10),
                      StatusChip(
                        label: syncLabel,
                        color: syncState.running ? c.warning : (latestSync != null ? c.success : c.textSub),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: '立即同步',
                        onPressed: () => ref.read(syncControllerProvider.notifier).syncAll(),
                        icon: Icon(Icons.sync, size: 19, color: c.textSub),
                      ),
                      ...?actions,
                    ],
                  ),
                ),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: child),
                      if (rightPanel != null && !isPad && width >= 1280)
                        SizedBox(width: 320, child: rightPanel),
                    ],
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

/// 独立有状态搜索框：保持 TextEditingController / FocusNode 实例稳定，
/// 避免父组件 setState 重建时输入框失焦。
class _SearchField extends StatefulWidget {
  final double width;
  final Color textColor;
  final Color iconColor;
  final ValueChanged<String>? onChanged;
  const _SearchField({
    required this.width,
    required this.textColor,
    required this.iconColor,
    required this.onChanged,
  });

  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: widget.width,
        height: 34,
        child: TextField(
          controller: _controller,
          focusNode: _focusNode,
          onChanged: widget.onChanged,
          style: TextStyle(fontSize: 12, color: widget.textColor),
          decoration: InputDecoration(
            hintText: '搜索日程或任务',
            prefixIcon: Icon(Icons.search, size: 16, color: widget.iconColor),
            isDense: true,
          ),
        ),
      );
}

class _Logo extends StatelessWidget {
  final Color color;
  const _Logo({required this.color});
  @override
  Widget build(BuildContext context) => Container(
        width: 32, height: 32,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(9)),
        child: const Icon(Icons.calendar_today, size: 17, color: Colors.white),
      );
}

class _NavItem extends StatelessWidget {
  final AppView view;
  final bool selected;
  final bool compact;
  final Color primary, surface, text, textSub;
  final VoidCallback onTap;
  const _NavItem({required this.view, required this.selected, required this.compact,
    required this.primary, required this.surface, required this.text, required this.textSub, required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: compact ? Alignment.center : Alignment.centerLeft,
          decoration: BoxDecoration(
            color: selected ? surface : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
            children: [
              Icon(view.icon, size: 18, color: selected ? primary : textSub),
              if (!compact) ...[
                const SizedBox(width: 10),
                Text(view.label, style: TextStyle(fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? primary : text)),
              ],
            ],
          ),
        ),
      );
}

class _ModeSwitch extends StatelessWidget {
  final int mode;
  final Color background, primary, text;
  final ValueChanged<int>? onChanged;
  final bool compact;
  const _ModeSwitch({required this.mode, required this.background, required this.primary,
    required this.text, required this.onChanged, this.compact = false});
  @override
  Widget build(BuildContext context) => Container(
        height: 32,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(8)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in ['日', '周', '月', '年'].asMap().entries)
              InkWell(
                onTap: () => onChanged?.call(e.key),
                child: Container(
                  width: compact ? 30 : 40,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: e.key == mode ? primary : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(e.value, style: TextStyle(fontSize: 12,
                      fontWeight: e.key == mode ? FontWeight.w600 : FontWeight.w400,
                      color: e.key == mode ? Colors.white : text)),
                ),
              ),
          ],
        ),
      );
}

class _ArrowButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;
  const _ArrowButton({required this.icon, required this.color, this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(width: 28, height: 28, alignment: Alignment.center,
            child: Icon(icon, size: 19, color: color)),
      );
}

class _CalendarLegend extends ConsumerWidget {
  final ScheduleColors c;
  final bool compact;
  const _CalendarLegend({required this.c, required this.compact});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (compact) return const SizedBox.shrink();
    final cals = ref.watch(calendarsProvider).value ?? const <Map<String, Object?>>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('我的日历', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSub)),
            const Spacer(),
            InkWell(
              onTap: () => showCalendarListsDialog(context, ref),
              borderRadius: BorderRadius.circular(4),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  children: [
                    Icon(Icons.tune, size: 12, color: c.primary),
                    const SizedBox(width: 3),
                    Text('管理', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: c.primary)),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Expanded(
          child: cals.isEmpty
              ? Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('暂无日历清单', style: TextStyle(fontSize: 11, color: c.textSub)),
                )
              : ReorderableListView.builder(
                  key: const Key('calendar-legend-list'),
                  padding: EdgeInsets.zero,
                  buildDefaultDragHandles: false,
                  itemCount: cals.length,
                  proxyDecorator: (child, index, animation) => Material(
                    color: c.sidebar,
                    elevation: 4,
                    borderRadius: BorderRadius.circular(8),
                    child: child,
                  ),
                  onReorderItem: (oldIndex, newIndex) {
                    final ids = cals.map((e) => e['id'] as String).toList();
                    final moved = ids.removeAt(oldIndex);
                    ids.insert(newIndex, moved);
                    ref.read(calendarActionsProvider).reorder(ids);
                  },
                  itemBuilder: (context, index) {
                    final cal = cals[index];
                    final visible = (cal['visible'] as int? ?? 1) == 1;
                    final isTask = cal['kind'] == 'task';
                    return ReorderableDelayedDragStartListener(
                      key: ValueKey('legend-${cal['id']}'),
                      index: index,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => ref
                            .read(calendarActionsProvider)
                            .toggleVisible(cal['id'] as String, !visible),
                        child: SizedBox(
                          height: 30,
                          child: Row(
                            children: [
                              Icon(Icons.drag_indicator, size: 13, color: c.divider),
                              const SizedBox(width: 2),
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: c.calendarColor(cal['color_hex'] as String?, 0),
                                ),
                              ),
                              const SizedBox(width: 7),
                              if (isTask) ...[
                                Icon(Icons.checklist, size: 11, color: c.textSub),
                                const SizedBox(width: 3),
                              ],
                              Expanded(
                                child: Text(
                                  calendarDisplayName(cal),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: visible ? c.text : c.textSub,
                                    decoration: visible ? null : TextDecoration.lineThrough,
                                  ),
                                ),
                              ),
                              if (visible)
                                Icon(Icons.check, size: 13, color: c.success)
                              else
                                Icon(Icons.circle_outlined, size: 11, color: c.divider),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}


/// 移动端日期导航条（v0.0.8）：仅日历视图使用，位于顶栏正下方。
/// `‹ 上一周期` · 周期标题（点击弹出日期选择） · `› 下一周期` · `今天` 胶囊（锚点非今天时高亮）。
class MobileDateNavBar extends StatelessWidget {
  final String title;
  final bool isToday;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final VoidCallback? onToday;
  final VoidCallback? onPickDate;

  const MobileDateNavBar({
    super.key,
    required this.title,
    required this.isToday,
    this.onPrev,
    this.onNext,
    this.onToday,
    this.onPickDate,
  });

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.divider)),
      ),
      child: Row(
        children: [
          IconButton(
            key: const Key('mobile-date-prev'),
            tooltip: '上一页',
            visualDensity: VisualDensity.compact,
            onPressed: onPrev,
            icon: Icon(Icons.chevron_left, color: c.text),
          ),
          Expanded(
            child: InkWell(
              key: const Key('mobile-date-title'),
              borderRadius: BorderRadius.circular(8),
              onTap: onPickDate,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.text)),
                    ),
                    const SizedBox(width: 2),
                    Icon(Icons.arrow_drop_down, size: 18, color: c.textSub),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            key: const Key('mobile-date-next'),
            tooltip: '下一页',
            visualDensity: VisualDensity.compact,
            onPressed: onNext,
            icon: Icon(Icons.chevron_right, color: c.text),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8, left: 2),
            child: InkWell(
              key: const Key('mobile-date-today'),
              borderRadius: BorderRadius.circular(100),
              onTap: isToday ? null : onToday,
              child: Container(
                height: 28,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isToday ? c.surfaceAlt : c.primary,
                  borderRadius: BorderRadius.circular(100),
                ),
                child: Text('今天',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: isToday ? c.textSub : c.onPrimary)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 侧栏版本号与升级图标：检测到可用新版本（或正在下载/待安装）时在版本号后显示升级图标，
/// 点击弹出「软件更新」弹窗查看更新内容并下载安装。
class _SidebarUpgrade extends ConsumerWidget {
  final ScheduleColors c;
  final bool compact;
  const _SidebarUpgrade({required this.c, required this.compact});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = ref.watch(appInfoProvider).value;
    final state = ref.watch(updateControllerProvider);
    final version = info?.version ?? kAppFallbackVersion;
    final showIcon = state.phase == UpdatePhase.available ||
        state.phase == UpdatePhase.downloading ||
        state.phase == UpdatePhase.verifying ||
        state.phase == UpdatePhase.readyToInstall ||
        state.phase == UpdatePhase.permissionRequired;
    final releaseVersion = state.release?.version.toString();
    final tooltip = releaseVersion != null && releaseVersion.isNotEmpty
        ? '发现新版本 v$releaseVersion，点击查看更新'
        : '查看软件更新';
    final button = InkWell(
      key: const Key('sidebar-update-button'),
      borderRadius: BorderRadius.circular(100),
      onTap: () => showUpdateDialog(context),
      child: Tooltip(
        message: tooltip,
        child: Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: c.primary.withValues(alpha: 0.12),
            shape: BoxShape.circle,
          ),
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              Icon(Icons.system_update_alt, size: 13, color: c.primary),
              Positioned(
                top: -1,
                right: -1,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(color: c.danger, shape: BoxShape.circle),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (compact) {
      return showIcon ? button : const SizedBox.shrink();
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('v$version', style: TextStyle(fontSize: 10, color: c.textSub)),
        if (showIcon) ...[
          const SizedBox(width: 4),
          button,
        ],
      ],
    );
  }
}
