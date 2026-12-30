import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/app_providers.dart';
import '../../core/sync/contact_schedule_sync.dart';
import '../../core/sync/sync_status.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';

const kCalendarPalette = [
  '#2563EB',
  '#16806A',
  '#C2790A',
  '#B45373',
  '#0E7490',
  '#6D4AC4',
  '#B45309',
  '#3B729F',
];

/// 日历清单管理：本地清单与 CalDAV 同步清单的新建、重命名、改色、显隐与删除。
/// 每次修改先写 SQLite 立即刷新界面，再通过实时同步队列传播到服务端。
Future<void> showCalendarListsDialog(BuildContext context, WidgetRef ref) {
  return showDialog<void>(
    context: context,
    builder: (_) => const _CalendarListsDialog(),
  );
}

class _CalendarListsDialog extends ConsumerStatefulWidget {
  const _CalendarListsDialog();

  @override
  ConsumerState<_CalendarListsDialog> createState() => _CalendarListsDialogState();
}

class _CalendarListsDialogState extends ConsumerState<_CalendarListsDialog> {
  String? _error;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _error = null);
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final cals = ref.watch(calendarsProvider).value ?? [];
    final accounts = ref.watch(syncAccountsProvider).value ?? [];
    final calDavAccounts = accounts
        .where((a) => a['protocol'] == 'caldav' && (a['enabled'] as int? ?? 1) == 1)
        .toList();
    final width = MediaQuery.sizeOf(context).width;
    final dialogWidth = width < 600 ? width - 24 : 560.0;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(16),
      child: Container(
        width: dialogWidth,
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.86),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('日历清单管理',
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.text)),
                        const SizedBox(height: 3),
                        Text('长按整行或左侧把手拖动调整顺序；修改立即生效，CalDAV 清单会实时同步到服务端',
                            style: TextStyle(fontSize: 11, color: c.textSub)),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, color: c.textSub),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.danger.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(_error!, style: TextStyle(fontSize: 11, color: c.danger)),
                ),
              ),
            if (cals.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: EmptyState(
                  title: '还没有日历清单',
                  subtitle: '新建本地清单，或同步到已有 CalDAV 账户',
                  onAction: () => _createList(context, ref, calDavAccounts),
                  actionLabel: '新建清单',
                ),
              )
            else
              Flexible(
                child: ReorderableListView.builder(
                  key: const Key('calendar-lists-reorder'),
                  shrinkWrap: true,
                  buildDefaultDragHandles: false,
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                  itemCount: cals.length,
                  proxyDecorator: (child, index, animation) => Material(
                    color: Colors.transparent,
                    elevation: 4,
                    borderRadius: BorderRadius.circular(10),
                    child: child,
                  ),
                  onReorderItem: (oldIndex, newIndex) {
                    final ids = cals.map((e) => e['id'] as String).toList();
                    final moved = ids.removeAt(oldIndex);
                    ids.insert(newIndex, moved);
                    _run(() => ref.read(calendarActionsProvider).reorder(ids));
                  },
                  itemBuilder: (context, index) {
                    final cal = cals[index];
                    return ReorderableDelayedDragStartListener(
                      key: ValueKey('cal-row-${cal['id']}'),
                      index: index,
                      child: _CalendarRow(
                        cal: cal,
                        accounts: accounts,
                        c: c,
                        onToggleVisible: (v) => _run(() =>
                            ref.read(calendarActionsProvider).toggleVisible(cal['id'] as String, v)),
                        onToggleSync: (v) => _run(() =>
                            ref.read(calendarActionsProvider).setSyncEnabled(cal['id'] as String, v)),
                        onBindRemote: cal['id'] == ContactScheduleSync.birthdayCalendarId
                            ? () => _bindBirthday(context, ref, calDavAccounts)
                            : null,
                        onRename: () => _renameList(context, ref, cal),
                        onAlias: isRemoteCal(cal) ? () => _aliasList(context, ref, cal) : null,
                        onRecolor: (hex) {
                          if (hex == null) return;
                          _run(() => ref.read(calendarActionsProvider).recolor(cal['id'] as String, hex));
                        },
                        onDelete: () => _deleteList(context, ref, cal),
                      ),
                    );
                  },
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
              child: Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const Key('new-remote-list'),
                    onPressed: calDavAccounts.isEmpty
                        ? null
                        : () => _createList(context, ref, calDavAccounts, preferRemote: true),
                    icon: const Icon(Icons.cloud_sync_outlined, size: 18),
                    label: const Text('新建 CalDAV 同步清单'),
                  ),
                  if (calDavAccounts.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('尚未配置 CalDAV 账户：v0.3.0 起新建分类必须绑定远程集合作为同步落点。',
                          style: TextStyle(fontSize: 11, color: c.textSub)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// v0.3.0：「生日与纪念日」派生分类首次启用/绑定远程集合作为同步落点。
  Future<void> _bindBirthday(BuildContext context, WidgetRef ref,
      List<Map<String, Object?>> calDavAccounts) async {
    if (calDavAccounts.isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('需要先配置 CalDAV 账户'),
          content: const Text('生日与纪念日派生事件需要同步到远程日历集合；请先在控制台添加 CalDAV 远程账户。'),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('知道了'))],
        ),
      );
      return;
    }
    final picked = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('绑定生日与纪念日同步落点'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('将在一个 CalDAV 账户下创建「生日与纪念日」远程日历集合，派生事件会同时同步到系统日历与该集合。',
                style: TextStyle(fontSize: 12)),
            const SizedBox(height: 12),
            for (final a in calDavAccounts)
              ListTile(
                dense: true,
                leading: const Icon(Icons.cloud_outlined, size: 18),
                title: Text('CalDAV · ${a['display_name']}', style: const TextStyle(fontSize: 13)),
                onTap: () => Navigator.pop(ctx, a),
              ),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消'))],
      ),
    );
    if (picked == null) return;
    await _run(() => ref.read(calendarActionsProvider).bindBirthdayRemote(picked));
  }

  Future<void> _renameList(BuildContext context, WidgetRef ref, Map<String, Object?> cal) async {
    final oldName = cal['name'] as String? ?? '';
    final name = await showDialog<String>(
      context: context,
      builder: (_) => TextPromptDialog(
        title: '重命名清单',
        label: '清单名称',
        initialValue: oldName,
        maxLength: 40,
        requiredMessage: '清单名称不能为空',
      ),
    );
    if (name == null || name.isEmpty || name == oldName) return;
    await _run(() => ref.read(calendarActionsProvider).rename(cal['id'] as String, name, oldName));
  }

  Future<void> _aliasList(BuildContext context, WidgetRef ref, Map<String, Object?> cal) async {
    final current = (cal['alias'] as String?) ?? '';
    final value = await showDialog<String>(
      context: context,
      builder: (_) => TextPromptDialog(
        title: '设置清单别名',
        description: '原名称：${cal['name'] ?? ''}',
        label: '别名（留空恢复原名称）',
        hintText: '如：家庭、工作',
        helperText: '别名仅影响本机显示，不会修改服务端清单名称。',
        initialValue: current,
        allowClear: true,
      ),
    );
    if (value == null) return;
    if (value == current) return;
    await _run(() => ref.read(calendarActionsProvider).setAlias(cal['id'] as String, value));
  }

  Future<void> _deleteList(BuildContext context, WidgetRef ref, Map<String, Object?> cal) async {
    if (cal['id'] == ContactScheduleSync.birthdayCalendarId) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('专用日历不可删除'),
          content: const Text('「生日与纪念日」用于承载联系人同步生成的生日与事件；'
              '可在联系人详情中关闭生日/事件同步，或在「日历清单管理」中隐藏它。'),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('知道了'))],
        ),
      );
      return;
    }
    final isRemote = cal['source_type'] == 'caldav';
    final count = ref
        .read(itemsProvider)
        .value
        ?.where((i) => i.calendarId == cal['id'] && !i.deleted)
        .length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除清单「${calendarDisplayName(cal)}」？'),
        content: Text(isRemote
            ? '将同时删除其中的 ${count ?? 0} 项日程/任务，并尝试从 CalDAV 服务端移除该清单；'
                '若服务端不支持删除集合，会在本设备忽略该清单并停止同步。此操作不可恢复。'
            : '将同时删除其中的 ${count ?? 0} 项日程/任务。此操作不可恢复。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: colorsOf(context).danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() => ref.read(calendarActionsProvider).delete(cal['id'] as String));
  }
}

class _CalendarRow extends ConsumerWidget {
  final Map<String, Object?> cal;
  final List<Map<String, Object?>> accounts;
  final ScheduleColors c;
  final ValueChanged<bool> onToggleVisible;
  final ValueChanged<bool> onToggleSync;
  final VoidCallback? onBindRemote;
  final VoidCallback onRename;
  final VoidCallback? onAlias;
  final ValueChanged<String?> onRecolor;
  final VoidCallback onDelete;

  const _CalendarRow({
    required this.cal,
    required this.accounts,
    required this.c,
    required this.onToggleVisible,
    required this.onToggleSync,
    this.onBindRemote,
    required this.onRename,
    this.onAlias,
    required this.onRecolor,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = cal['id'] as String? ?? '';
    final isRemote = cal['source_type'] == 'caldav';
    final accountId = cal['source_account'] as String?;
    Map<String, Object?>? account;
    for (final a in accounts) {
      if (a['id'] == accountId) {
        account = a;
        break;
      }
    }
    final visible = (cal['visible'] as int? ?? 1) == 1;
    final syncEnabled = (cal['sync_enabled'] as int? ?? 1) == 1;
    final healthy = cal['color_hex'] as String? ?? '#2563EB';
    final syncStatus = ref.watch(syncStatusProvider);
    final lastSync = syncStatus.running
        ? formatSyncStatus(syncStatus)
        : formatLastSyncTime(
            cal['last_synced_at'] ?? account?['last_sync_at'] ?? syncStatus.latestSuccessAt,
          );
    final isBirthday = id == ContactScheduleSync.birthdayCalendarId;
    final alias = (cal['alias'] as String?)?.trim() ?? '';
    final displayName = calendarDisplayName(cal);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      decoration: BoxDecoration(
        color: visible ? c.bg : c.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.divider),
      ),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 2),
            child: Icon(Icons.drag_indicator, size: 16, color: c.textSub),
          ),
          PopupMenuButton<String>(
            tooltip: '修改颜色',
            onSelected: onRecolor,
            itemBuilder: (_) => [
              for (final hex in kCalendarPalette)
                PopupMenuItem(
                  value: hex,
                  child: Row(
                    children: [
                      Container(
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(color: _hex(hex), shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 8),
                      Text(hex, style: TextStyle(fontSize: 12, color: c.text)),
                    ],
                  ),
                ),
            ],
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(color: _hex(healthy), shape: BoxShape.circle),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: c.surfaceAlt,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        isRemote ? 'CalDAV · ${cal['kind'] == 'task' ? '任务' : '日程'}' : '本地',
                        style: TextStyle(fontSize: 9, color: c.textSub),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                if (alias.isNotEmpty)
                  Text(
                    '原名：${cal['name'] ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 9, color: c.textSub),
                  ),
                Text(
                  !syncEnabled
                      ? '已停用同步 · 缓存保留并隐藏，不再拉取/推送/镜像'
                      : isRemote
                          ? '上次成功同步：$lastSync${account != null ? ' · ${account['display_name']}' : ''}'
                          : (isBirthday
                              ? (onBindRemote != null ? '未绑定远程集合 · 点击右侧链接图标绑定' : '仅本地存储')
                              : '仅本地存储'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 10,
                      color: !syncEnabled
                          ? c.warning
                          : (isRemote ? c.success : c.textSub)),
                ),
              ],
            ),
          ),
          if (isBirthday && !isRemote && onBindRemote != null)
            IconButton(
              key: const Key('cal-bind-remote'),
              tooltip: '绑定远程集合',
              visualDensity: VisualDensity.compact,
              onPressed: onBindRemote,
              icon: Icon(Icons.link, size: 18, color: c.primary),
            ),
          if (!isBirthday && onAlias != null)
            IconButton(
              tooltip: '设置别名',
              visualDensity: VisualDensity.compact,
              onPressed: onAlias,
              icon: Icon(Icons.label_outline, size: 17, color: c.textSub),
            ),
          if (!isBirthday)
            IconButton(
              tooltip: '重命名',
              visualDensity: VisualDensity.compact,
              onPressed: onRename,
              icon: Icon(Icons.edit_outlined, size: 17, color: c.textSub),
            ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('同步', style: TextStyle(fontSize: 9, color: c.textSub)),
                  Transform.scale(
                    scale: 0.7,
                    child: Switch(
                      key: Key('cal-sync-$id'),
                      value: syncEnabled,
                      onChanged: isRemote || isBirthday ? onToggleSync : null,
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('显示', style: TextStyle(fontSize: 9, color: c.textSub)),
                  Transform.scale(
                    scale: 0.7,
                    child: Switch(value: visible, onChanged: onToggleVisible),
                  ),
                ],
              ),
            ],
          ),
          if (!isBirthday)
            IconButton(
              tooltip: '删除清单',
              visualDensity: VisualDensity.compact,
              onPressed: onDelete,
              icon: Icon(Icons.delete_outline, size: 18, color: c.danger),
            ),
        ],
      ),
    );
  }
}

bool isRemoteCal(Map<String, Object?> cal) => cal['source_type'] == 'caldav';

Future<void> _createList(BuildContext context, WidgetRef ref,
    List<Map<String, Object?>> calDavAccounts, {bool preferRemote = false}) async {
  final result = await showDialog<_NewCalendarResult>(
    context: context,
    builder: (_) => _CreateCalendarDialog(
      calDavAccounts: calDavAccounts,
      preferRemote: preferRemote,
    ),
  );
  if (result == null) return;
  final account = result.accountId == null
      ? null
      : calDavAccounts.where((a) => a['id'] == result.accountId).firstOrNull;
  await ref.read(calendarActionsProvider).create(
        name: result.name,
        colorHex: result.colorHex,
        syncAccount: account,
      );
}

class _NewCalendarResult {
  final String name;
  final String colorHex;
  final String? accountId;
  const _NewCalendarResult(this.name, this.colorHex, this.accountId);
}

class _CreateCalendarDialog extends StatefulWidget {
  final List<Map<String, Object?>> calDavAccounts;
  final bool preferRemote;
  const _CreateCalendarDialog({required this.calDavAccounts, required this.preferRemote});

  @override
  State<_CreateCalendarDialog> createState() => _CreateCalendarDialogState();
}

class _CreateCalendarDialogState extends State<_CreateCalendarDialog> {
  final TextEditingController _nameCtrl = TextEditingController();
  String _color = kCalendarPalette.first;
  String? _accountId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _accountId = widget.calDavAccounts.isNotEmpty
        ? widget.calDavAccounts.first['id'] as String?
        : null;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return AlertDialog(
      title: const Text('新建日历清单'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const Key('new-list-name'),
                controller: _nameCtrl,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: '清单名称',
                  hintText: '如：工作日程',
                  errorText: _error,
                ),
              ),
              const SizedBox(height: 14),
              Text('颜色', style: TextStyle(fontSize: 11, color: c.textSub)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final hex in kCalendarPalette)
                    InkWell(
                      onTap: () => setState(() => _color = hex),
                      borderRadius: BorderRadius.circular(100),
                      child: Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: _hex(hex),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _color == hex ? c.text : Colors.transparent,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              if (widget.calDavAccounts.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text('同步落点（必选）', style: TextStyle(fontSize: 11, color: c.textSub)),
                const SizedBox(height: 6),
                DropdownButtonFormField<String?>(
                  key: const Key('new-list-target'),
                  initialValue: _accountId,
                  isExpanded: true,
                  style: TextStyle(fontSize: 12, color: c.text),
                  items: [
                    for (final a in widget.calDavAccounts)
                      DropdownMenuItem<String?>(
                        value: a['id'] as String?,
                        child: Text('CalDAV · ${a['display_name']}'),
                      ),
                  ],
                  onChanged: (v) => setState(() => _accountId = v),
                ),
                const SizedBox(height: 4),
                Text('v0.3.0 起新建分类必须绑定远程集合：将在所选 CalDAV 账户下创建日历集合并实时双向同步，不再提供「仅本地」清单。',
                    style: TextStyle(fontSize: 10, color: c.textSub)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          key: const Key('new-list-save'),
          onPressed: () {
            final v = _nameCtrl.text.trim();
            if (v.isEmpty) {
              setState(() => _error = '清单名称不能为空');
              return;
            }
            if (_accountId == null) {
              setState(() => _error = '请选择同步落点（CalDAV 账户）');
              return;
            }
            Navigator.pop(context, _NewCalendarResult(v, _color, _accountId));
          },
          child: const Text('创建'),
        ),
      ],
    );
  }
}

Color _hex(String? hex) {
  if (hex == null) return const Color(0xFF2563EB);
  final s = hex.replaceFirst('#', '');
  final v = int.tryParse(s.length == 6 ? 'FF$s' : s, radix: 16);
  return v == null ? const Color(0xFF2563EB) : Color(v);
}
