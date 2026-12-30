import 'package:material_ui/material_ui.dart';

import '../../core/database/app_database.dart';
import '../../core/models/contact_type_mapping.dart';
import '../../core/theme/app_theme.dart';

/// 打开联系人字段类型映射管理弹窗，返回保存后的映射表；取消返回 null。
Future<ContactTypeMappings?> showContactTypeMappingDialog(
    BuildContext context, {ContactTypeMappings? initial}) async {
  var current = initial;
  if (current == null) {
    final raw = await AppDatabase.instance.getSetting('contact_type_mappings', '');
    current = ContactTypeMappings.decode(raw);
  }
  if (!context.mounted) return null;
  return showDialog<ContactTypeMappings>(
    context: context,
    builder: (_) => _ContactTypeMappingDialog(initial: current!),
  );
}

class _MappingRow {
  final TextEditingController raw;
  final TextEditingController display;
  _MappingRow(String r, String d)
      : raw = TextEditingController(text: r),
        display = TextEditingController(text: d);
  void dispose() {
    raw.dispose();
    display.dispose();
  }
}

class _ContactTypeMappingDialog extends StatefulWidget {
  final ContactTypeMappings initial;
  const _ContactTypeMappingDialog({required this.initial});

  @override
  State<_ContactTypeMappingDialog> createState() => _ContactTypeMappingDialogState();
}

class _ContactTypeMappingDialogState extends State<_ContactTypeMappingDialog> {
  late final List<_MappingRow> _rows;
  final _newRaw = TextEditingController();
  final _newDisplay = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _rows = [
      for (final m in widget.initial.items) _MappingRow(m.raw, m.display),
    ];
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.dispose();
    }
    _newRaw.dispose();
    _newDisplay.dispose();
    super.dispose();
  }

  void _addRow() {
    final raw = _newRaw.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = '请填写原始文字');
      return;
    }
    final display = _newDisplay.text.trim().isEmpty ? raw : _newDisplay.text.trim();
    setState(() {
      _error = null;
      final key = raw.toLowerCase();
      final existing = _rows.where((r) => r.raw.text.trim().toLowerCase() == key).firstOrNull;
      if (existing != null) {
        existing.raw.text = raw;
        existing.display.text = display;
      } else {
        _rows.insert(0, _MappingRow(raw, display));
      }
      _newRaw.clear();
      _newDisplay.clear();
    });
  }

  void _resetDefaults() {
    setState(() {
      _error = null;
      for (final r in _rows) {
        r.dispose();
      }
      _rows
        ..clear()
        ..addAll([
          for (final m in ContactTypeMappings.defaultItems) _MappingRow(m.raw, m.display),
        ]);
    });
  }

  void _save() {
    final seen = <String>{};
    final items = <ContactTypeMapping>[];
    for (final r in _rows) {
      final raw = r.raw.text.trim();
      if (raw.isEmpty) continue;
      final key = raw.toLowerCase();
      if (!seen.add(key)) continue;
      final display = r.display.text.trim().isEmpty ? raw : r.display.text.trim();
      items.add(ContactTypeMapping(raw: raw, display: display));
    }
    if (items.isEmpty) {
      setState(() => _error = '至少保留一条映射，或点击「恢复默认」');
      return;
    }
    Navigator.pop(context, ContactTypeMappings(items));
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return AlertDialog(
      key: const Key('contact-mapping-dialog'),
      backgroundColor: c.surface,
      title: Text('联系人字段类型映射',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.text)),
      content: SizedBox(
        width: 540,
        height: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '原始文字为 vCard / 系统通讯录的统一存储值（如 home、blog、qq、wechat），显示文字用于下拉选项与联系人详情（如 住宅、博客、QQ、微信）。'
              '仅影响显示，不改变写入 vCard / 系统通讯录的原始值；未配置的原始文字与自定义类型按原文显示。',
              style: TextStyle(fontSize: 11, color: c.textSub, height: 1.45),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: c.bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.divider),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('contact-mapping-new-raw'),
                      controller: _newRaw,
                      style: TextStyle(fontSize: 12, color: c.text),
                      decoration: const InputDecoration(isDense: true, labelText: '原始文字（如 home）'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: const Key('contact-mapping-new-display'),
                      controller: _newDisplay,
                      style: TextStyle(fontSize: 12, color: c.text),
                      decoration: const InputDecoration(isDense: true, labelText: '显示文字（留空=原始文字）'),
                    ),
                  ),
                  const SizedBox(width: 6),
                  FilledButton.tonal(
                    key: const Key('contact-mapping-add'),
                    onPressed: _addRow,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    child: const Text('添加', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_error!, style: TextStyle(fontSize: 11, color: c.danger)),
              ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.separated(
                itemCount: _rows.length,
                separatorBuilder: (_, __) => Divider(height: 1, color: c.divider),
                itemBuilder: (context, i) {
                  final r = _rows[i];
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 170,
                          child: TextField(
                            key: Key('contact-mapping-raw-$i'),
                            controller: r.raw,
                            style: TextStyle(fontSize: 12, color: c.text),
                            decoration: const InputDecoration(isDense: true, labelText: '原始'),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Icon(Icons.arrow_forward, size: 14, color: c.textSub),
                        ),
                        Expanded(
                          child: TextField(
                            key: Key('contact-mapping-display-$i'),
                            controller: r.display,
                            style: TextStyle(fontSize: 12, color: c.text),
                            decoration: const InputDecoration(isDense: true, labelText: '显示'),
                          ),
                        ),
                        IconButton(
                          key: Key('contact-mapping-delete-$i'),
                          tooltip: '删除映射',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => setState(() {
                            final removed = _rows.removeAt(i);
                            removed.dispose();
                          }),
                          icon: Icon(Icons.delete_outline, size: 18, color: c.danger),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('contact-mapping-reset'),
          onPressed: _resetDefaults,
          child: const Text('恢复默认'),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          key: const Key('contact-mapping-save'),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
