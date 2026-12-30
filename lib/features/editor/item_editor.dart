import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/models/schedule_item.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/sync_targets.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/common.dart';

/// v0.3.0：日程/任务编辑器（恢复 V1 增删改查并适配 V2 中介模型）。
/// - 新建必须选择可双向同步的落点（CalDAV 分类或系统日历）；无可用落点时禁止保存；
/// - 任务可关闭「设置日期」，此时仅保存在本地缓存并标记未同步（不写入系统日历与远端）；
/// - 删除前二次确认，保存/删除均经 ItemActions 触发三端同步。
class ItemEditor extends ConsumerStatefulWidget {
  final ScheduleItem? item;
  final DateTime? initialDate;
  final ItemKind initialKind;
  const ItemEditor({super.key, this.item, this.initialDate, this.initialKind = ItemKind.event});

  @override
  ConsumerState<ItemEditor> createState() => _ItemEditorState();
}

class _ItemEditorState extends ConsumerState<ItemEditor> {
  late final TextEditingController _title;
  late final TextEditingController _desc;
  late final TextEditingController _location;
  late ItemKind _kind;
  late String _calendarId;
  late DateTime _start;
  late DateTime _end;
  late bool _allDay;
  late bool _hasDate;
  late int _priority;
  late int _alarm;
  late String? _rrule;
  bool _saving = false;

  static const _repeatOptions = ['不重复', '每天', '每周', '每月', '每年'];

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _title = TextEditingController(text: item?.title ?? '');
    _desc = TextEditingController(text: item?.description ?? '');
    _location = TextEditingController(text: item?.location ?? '');
    _kind = item?.kind ?? widget.initialKind;
    _calendarId = item?.calendarId ?? _defaultCalendarFor(_kind);
    final base = widget.initialDate ?? DateTime.now().copyWith(second: 0, microsecond: 0);
    _start = item == null
        ? base
        : (item.allDay ? DateUtilsX.allDayDate(item.startAt ?? item.dueAt ?? DateTime.now()) : item.startAt?.toLocal() ?? base);
    _end = item == null
        ? _start.add(const Duration(hours: 1))
        : (item.allDay
            ? DateUtilsX.allDayLastDate(item)
            : item.endAt?.toLocal() ?? item.dueAt?.toLocal() ?? _start.add(const Duration(hours: 1)));
    _allDay = item?.allDay ?? false;
    _hasDate = item == null ? true : (item.startAt ?? item.dueAt) != null;
    _priority = item?.priority ?? 0;
    _alarm = item?.alarmMinutes.isEmpty ?? true ? 15 : item!.alarmMinutes.first;
    _rrule = item?.rrule;
  }

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    _location.dispose();
    super.dispose();
  }

  /// 新建条目默认落到可用的同步落点（v0.3.8：与联系人 defaultRemoteBook 一致，
  /// 优先默认远程 CalDAV 分类，避免先落 local_work / tasks_work 再收养的过渡形态）。
  String _defaultCalendarFor(ItemKind kind) {
    final cals = ref.read(calendarsProvider).value ?? const <Map<String, Object?>>[];
    final accounts = ref.read(syncAccountsProvider).value ?? const <Map<String, Object?>>[];
    final settings = ref.read(settingsProvider).valueOrNull ?? const <String, String>{};
    final remote = SyncTargets.defaultRemoteCalendar(settings, cals, accounts, kind);
    if (remote != null) return remote['id'] as String;
    final usable = SyncTargets.usableCalendars(cals, accounts, kind);
    return usable.isEmpty ? '' : usable.first['id'] as String;
  }

  String _rruleLabel() {
    if (_rrule == null) return '不重复';
    return switch (_rrule!.split(';').first.split('=').last) {
      'DAILY' => '每天',
      'WEEKLY' => '每周',
      'MONTHLY' => '每月',
      'YEARLY' => '每年',
      _ => '不重复',
    };
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) return;
    final cals = ref.read(calendarsProvider).value ?? const <Map<String, Object?>>[];
    final accounts = ref.read(syncAccountsProvider).value ?? const <Map<String, Object?>>[];
    final usable = SyncTargets.usableCalendars(cals, accounts, _kind);
    if (usable.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('没有可用的同步落点：请先在控制台启用系统账号或添加 CalDAV 远程账户')));
      return;
    }
    var targetCal = _calendarId;
    if (!usable.any((c) => c['id'] == targetCal)) {
      final settings = ref.read(settingsProvider).valueOrNull ?? const <String, String>{};
      final remote = SyncTargets.defaultRemoteCalendar(settings, cals, accounts, _kind);
      targetCal = (remote != null && usable.any((c) => c['id'] == remote['id']))
          ? remote['id'] as String
          : usable.first['id'] as String;
    }
    setState(() => _saving = true);
    final now = DateTime.now().toUtc();
    final hasDate = _kind == ItemKind.event || _hasDate;
    final start = !hasDate
        ? null
        : (_allDay && _kind == ItemKind.event
            ? DateTime.utc(_start.year, _start.month, _start.day)
            : _start.toUtc());
    final end = !hasDate
        ? null
        : (_allDay && _kind == ItemKind.event ? start!.add(const Duration(days: 1)) : _end.toUtc());
    final base = widget.item ?? ScheduleItem.create(
      kind: _kind, title: title, calendarId: targetCal,
    );
    final item = base.copyWith(
      kind: _kind,
      title: title,
      description: _desc.text.trim(),
      location: _location.text.trim(),
      calendarId: targetCal,
      startAt: start,
      clearStartAt: start == null,
      endAt: _kind == ItemKind.event ? end : null,
      clearEndAt: _kind != ItemKind.event || end == null,
      dueAt: _kind == ItemKind.task && hasDate ? end : null,
      clearDueAt: _kind != ItemKind.task || !hasDate,
      allDay: _allDay,
      priority: _priority,
      rrule: _rrule,
      alarmMinutes: _alarm > 0 ? [_alarm] : const [],
      updatedAt: now,
    );
    await ref.read(itemActionsProvider).save(item);
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> _delete() async {
    final item = widget.item;
    if (item == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除「${item.title}」？'),
        content: const Text('将同时从系统日历（Android 系统账号 / Windows 日历）与远端 CalDAV 服务器删除该条目，'
            '缓存一并清除；此操作不可恢复。'),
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
    await ref.read(itemActionsProvider).delete(item.uid);
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final cals = ref.watch(calendarsProvider).value ?? [];
    final accounts = ref.watch(syncAccountsProvider).value ?? const <Map<String, Object?>>[];
    final kindCals = SyncTargets.usableCalendars(cals, accounts, _kind);
    if (kindCals.isNotEmpty && !kindCals.any((cal) => cal['id'] == _calendarId)) {
      _calendarId = kindCals.first['id'] as String;
    }
    final isMobile = MediaQuery.sizeOf(context).width < 600;
    final hasDate = _kind == ItemKind.event || _hasDate;

    Widget content = Container(
      width: isMobile ? null : 520,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(16)),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(widget.item == null ? '新建${_kind == ItemKind.event ? '日程' : '任务'}' : '编辑${_kind == ItemKind.event ? '日程' : '任务'}',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: c.text)),
                const Spacer(),
                IconButton(onPressed: () => Navigator.pop(context), icon: Icon(Icons.close, color: c.textSub)),
              ],
            ),
            const SizedBox(height: 12),
            SegmentedButton<ItemKind>(
              segments: const [
                ButtonSegment(value: ItemKind.event, label: Text('日程'), icon: Icon(Icons.event, size: 16)),
                ButtonSegment(value: ItemKind.task, label: Text('任务'), icon: Icon(Icons.task_alt, size: 16)),
              ],
              selected: {_kind},
              onSelectionChanged: (s) => setState(() {
                _kind = s.first;
                _calendarId = _defaultCalendarFor(_kind);
              }),
            ),
            const SizedBox(height: 16),
            _field('标题', TextField(controller: _title, autofocus: true,
                style: TextStyle(fontSize: 14, color: c.text),
                decoration: InputDecoration(hintText: '输入标题，如：Synology 同步评审'))),
            if (_kind == ItemKind.task) ...[
              Row(
                children: [
                  Switch(
                    key: const Key('task-has-date'),
                    value: _hasDate,
                    onChanged: (v) => setState(() => _hasDate = v),
                  ),
                  Expanded(
                    child: Text(
                      _hasDate ? '设置截止时间' : '无日期：仅保存在本地缓存，不同步到系统与远端',
                      style: TextStyle(fontSize: 12, color: _hasDate ? c.text : c.warning),
                    ),
                  ),
                ],
              ),
              if (!_hasDate)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: c.warning.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text('无日期任务不会写入系统日历或 CalDAV（V2 的 VTODO 需带日期才能映射）；填写日期后会自动补推。',
                        style: TextStyle(fontSize: 11, color: c.textSub, height: 1.35)),
                  ),
                ),
            ],
            if (hasDate) ...[
              _field(_kind == ItemKind.event ? '开始 / 结束' : '截止时间', Row(
                children: [
                  Expanded(child: _DatePick(label: '日期', value: _start,
                      onPick: (d) => setState(() {
                        _start = DateTime(d.year, d.month, d.day, _start.hour, _start.minute);
                        _end = DateTime(d.year, d.month, d.day, _end.hour, _end.minute);
                      }))),
                  const SizedBox(width: 10),
                  if (!_allDay || _kind == ItemKind.task)
                    Expanded(child: _TimePick(label: '时间', value: _start,
                        onPick: (t) => setState(() {
                          _start = DateTime(_start.year, _start.month, _start.day, t.hour, t.minute);
                          _end = _start.add(const Duration(hours: 1));
                        }))),
                ],
              )),
            ],
            if (_kind == ItemKind.event)
              Row(
                children: [
                  Switch(value: _allDay, onChanged: (v) => setState(() => _allDay = v)),
                  Text('全天', style: TextStyle(fontSize: 13, color: c.text)),
                  const SizedBox(width: 16),
                  if (!_allDay)
                    Expanded(child: _TimePick(label: '结束', value: _end,
                        onPick: (t) => setState(() =>
                            _end = DateTime(_end.year, _end.month, _end.day, t.hour, t.minute)))),
                ],
              ),
            _field('同步落点（日历分类）', kindCals.isEmpty
                ? Container(
                    key: const Key('item-no-target'),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.danger.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '没有可用的同步落点：请先在控制台启用系统账号（Android 系统账号 / Windows 系统日历）或添加 CalDAV 远程账户，'
                      '新建的日程与任务必须同时同步到系统与远端。',
                      style: TextStyle(fontSize: 11, color: c.danger, height: 1.35),
                    ),
                  )
                : DropdownButtonFormField<String>(
                    key: const Key('item-target-dropdown'),
                    initialValue: kindCals.any((cal) => cal['id'] == _calendarId)
                        ? _calendarId
                        : kindCals.first['id'] as String,
                    style: TextStyle(fontSize: 13, color: c.text),
                    items: [
                      for (final cal in kindCals)
                        DropdownMenuItem(
                          value: cal['id'] as String,
                          child: Text(
                            '${calendarDisplayName(cal)}${cal['source_type'] == 'caldav' ? ' · CalDAV' : ' · 系统日历'}',
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() => _calendarId = v ?? _calendarId),
                  )),
            Row(
              children: [
                Expanded(child: _field('提醒', DropdownButtonFormField<int>(
                  initialValue: _alarm,
                  style: TextStyle(fontSize: 13, color: c.text),
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('不提醒')),
                    DropdownMenuItem(value: 5, child: Text('提前 5 分钟')),
                    DropdownMenuItem(value: 10, child: Text('提前 10 分钟')),
                    DropdownMenuItem(value: 15, child: Text('提前 15 分钟')),
                    DropdownMenuItem(value: 30, child: Text('提前 30 分钟')),
                    DropdownMenuItem(value: 60, child: Text('提前 1 小时')),
                    DropdownMenuItem(value: 1440, child: Text('提前 1 天')),
                  ],
                  onChanged: (v) => setState(() => _alarm = v ?? 0),
                ))),
                const SizedBox(width: 10),
                Expanded(child: _field('重复', DropdownButtonFormField<String>(
                  initialValue: _rruleLabel(),
                  style: TextStyle(fontSize: 13, color: c.text),
                  items: [for (final r in _repeatOptions) DropdownMenuItem(value: r, child: Text(r))],
                  onChanged: (v) => setState(() => _rrule = switch (v) {
                    '每天' => 'FREQ=DAILY',
                    '每周' => 'FREQ=WEEKLY',
                    '每月' => 'FREQ=MONTHLY',
                    '每年' => 'FREQ=YEARLY',
                    _ => null,
                  }),
                ))),
              ],
            ),
            if (_kind == ItemKind.task)
              _field('优先级', DropdownButtonFormField<int>(
                initialValue: _priority,
                style: TextStyle(fontSize: 13, color: c.text),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('无')),
                  DropdownMenuItem(value: 1, child: Text('低')),
                  DropdownMenuItem(value: 2, child: Text('中')),
                  DropdownMenuItem(value: 3, child: Text('高')),
                ],
                onChanged: (v) => setState(() => _priority = v ?? 0),
              )),
            _field('地点', TextField(controller: _location,
                style: TextStyle(fontSize: 13, color: c.text),
                decoration: const InputDecoration(hintText: '可选'))),
            _field('备注', TextField(controller: _desc, maxLines: 3,
                style: TextStyle(fontSize: 13, color: c.text),
                decoration: const InputDecoration(hintText: '可选'))),
            const SizedBox(height: 16),
            Row(
              children: [
                if (widget.item != null)
                  TextButton.icon(onPressed: _delete,
                      icon: Icon(Icons.delete_outline, color: c.danger, size: 18),
                      label: Text('删除', style: TextStyle(color: c.danger))),
                const Spacer(),
                TextButton(onPressed: () => Navigator.pop(context),
                    child: Text('取消', style: TextStyle(color: c.textSub))),
                const SizedBox(width: 8),
                FilledButton(
                    onPressed: _saving || kindCals.isEmpty ? null : _save,
                    child: Text(_saving ? '保存中…' : '保存')),
              ],
            ),
          ],
        ),
      ),
    );

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(horizontal: isMobile ? 12 : 40, vertical: 24),
      child: content,
    );
  }

  Widget _field(String label, Widget child) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(padding: const EdgeInsets.only(bottom: 5),
                  child: Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
              child,
            ]),
      );
}

class _DatePick extends StatelessWidget {
  final String label;
  final DateTime value;
  final ValueChanged<DateTime> onPick;
  const _DatePick({required this.label, required this.value, required this.onPick});
  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return InkWell(
      onTap: () async {
        final d = await showDatePicker(context: context, initialDate: value,
            firstDate: DateTime(2000), lastDate: DateTime(2100));
        if (d != null) onPick(d);
      },
      child: InputDecorator(
        decoration: InputDecoration(labelText: label),
        child: Text(DateFormat('yyyy-MM-dd').format(value), style: TextStyle(fontSize: 13, color: c.text)),
      ),
    );
  }
}

class _TimePick extends StatelessWidget {
  final String label;
  final DateTime value;
  final ValueChanged<TimeOfDay> onPick;
  const _TimePick({required this.label, required this.value, required this.onPick});
  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return InkWell(
      onTap: () async {
        final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(value));
        if (t != null) onPick(t);
      },
      child: InputDecorator(
        decoration: InputDecoration(labelText: label),
        child: Text(DateUtilsX.hm(value), style: TextStyle(fontSize: 13, color: c.text)),
      ),
    );
  }
}
