import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/models/schedule_item.dart';
import '../../core/providers/app_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../shared/widgets/common.dart';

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
            : item.endAt?.toLocal() ?? _start.add(const Duration(hours: 1)));
    _allDay = item?.allDay ?? false;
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

  /// 新建条目默认落到可同步的 CalDAV 清单（若已配置），确保本地新增后实时同步到服务端；
  /// 未配置同步清单时退回本地清单。
  String _defaultCalendarFor(ItemKind kind) {
    final cals = ref.read(calendarsProvider).value ?? const <Map<String, Object?>>[];
    final remote = cals.where((cal) =>
        cal['kind'] == kind.value &&
        cal['source_type'] == 'caldav' &&
        (cal['sync_enabled'] as int? ?? 1) == 1).toList();
    if (remote.isNotEmpty) return remote.first['id'] as String;
    return kind == ItemKind.task ? 'tasks_work' : 'local_work';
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
    setState(() => _saving = true);
    final now = DateTime.now().toUtc();
    final start = _allDay && _kind == ItemKind.event
        ? DateTime.utc(_start.year, _start.month, _start.day)
        : _start.toUtc();
    final end = _allDay && _kind == ItemKind.event
        ? start.add(const Duration(days: 1))
        : _end.toUtc();
    final item = (widget.item ?? ScheduleItem.create(
      kind: _kind, title: title, calendarId: _calendarId,
    )).copyWith(
      kind: _kind,
      title: title,
      description: _desc.text.trim(),
      location: _location.text.trim(),
      calendarId: _calendarId,
      startAt: start,
      endAt: _kind == ItemKind.event ? end : null,
      dueAt: _kind == ItemKind.task ? end : null,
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
    if (widget.item == null) return;
    await ref.read(itemActionsProvider).delete(widget.item!.uid);
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final cals = ref.watch(calendarsProvider).value ?? [];
    final kindCals = cals.where((cal) => cal['kind'] == _kind.value).toList();
    final isMobile = MediaQuery.sizeOf(context).width < 600;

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
            _field('开始 / 截止', Row(
              children: [
                Expanded(child: _DatePick(label: '日期', value: _start,
                    onPick: (d) => setState(() {
                      _start = DateTime(d.year, d.month, d.day, _start.hour, _start.minute);
                      _end = DateTime(d.year, d.month, d.day, _end.hour, _end.minute);
                    }))),
                const SizedBox(width: 10),
                if (!_allDay)
                  Expanded(child: _TimePick(label: '时间', value: _start,
                      onPick: (t) => setState(() {
                        _start = DateTime(_start.year, _start.month, _start.day, t.hour, t.minute);
                        _end = _start.add(const Duration(hours: 1));
                      }))),
              ],
            )),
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
            _field('所属日历 / 清单', DropdownButtonFormField<String>(
              initialValue: _calendarId,
              style: TextStyle(fontSize: 13, color: c.text),
              items: [
                for (final cal in kindCals)
                  DropdownMenuItem(value: cal['id'] as String, child: Text(calendarDisplayName(cal))),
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
                FilledButton(onPressed: _saving ? null : _save,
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
