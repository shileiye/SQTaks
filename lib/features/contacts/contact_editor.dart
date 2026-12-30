import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/database/app_database.dart';
import '../../core/models/contact.dart';
import '../../core/models/contact_type_mapping.dart';
import '../../core/platform/system_account.dart';
import '../../core/providers/app_providers.dart';
import '../../core/sync/contact_schedule_sync.dart';
import '../../core/sync/sync_targets.dart';
import '../../core/sync/system_contact_cache.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/common.dart';
import 'address_books_dialog.dart';

Future<bool?> showContactEditorDialog(BuildContext context, {Contact? contact}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ContactEditorDialog(contact: contact),
  );
}

const _kPhoneTypeOptions = ['cell', 'work', 'home', 'custom'];
const _kEmailTypeOptions = ['home', 'work', 'other', 'custom'];
const _kSocialPresets = ContactTypeMappings.socialProtocolRaws;
const _kUrlPresets = ['profile', 'blog', 'home', 'work', 'other'];

class _ValueRow {
  final TextEditingController value;
  final TextEditingController custom;
  String type;
  _ValueRow(String initial, this.type, {String? label})
      : value = TextEditingController(text: initial),
        custom = TextEditingController(text: label ?? '');
  void dispose() {
    value.dispose();
    custom.dispose();
  }
}

_ValueRow _valueRowFrom(ContactValue e, List<String> options) {
  final t = e.type.trim();
  if (options.contains(t)) return _ValueRow(e.value, t, label: e.label);
  final label = (e.label ?? '').trim();
  return _ValueRow(e.value, 'custom', label: label.isNotEmpty ? label : t);
}

class _EventRow {
  final TextEditingController label;
  ContactDate? date;
  _EventRow({String label = '', this.date}) : label = TextEditingController(text: label);
  void dispose() => label.dispose();
}

/// 动态字段编辑行：支持 ADR 七段结构化地址、URL、社交账号与任意自定义属性。
class _DynamicRow {
  ContactField base;
  String type;
  final TextEditingController keyCtrl;
  final TextEditingController label;
  final TextEditingController value;
  final TextEditingController customType;
  final List<TextEditingController>? parts;
  final String originalType;

  _DynamicRow(ContactField f)
      : base = f,
        type = (f.isAddress && (f.type ?? '').trim().isEmpty) ? 'home' : (f.type ?? ''),
        originalType = f.type ?? '',
        keyCtrl = TextEditingController(text: f.key),
        label = TextEditingController(text: f.label ?? ''),
        value = TextEditingController(text: f.components == null ? f.value : f.displayValue),
        parts = f.isAddress ? _adrParts(f) : null,
        customType = TextEditingController(
          text: (f.category == 'social' &&
                  !_kSocialPresets.contains((f.type ?? '').trim().toLowerCase()))
              ? ((f.type ?? '').trim().isNotEmpty
                  ? f.type!.trim()
                  : (f.key.startsWith('X-') ? f.key.substring(2).toLowerCase() : ''))
              : '',
        );

  static List<TextEditingController> _adrParts(ContactField f) {
    final src = f.components ?? (f.value.contains(';') ? f.value.split(';') : ['', '', f.value]);
    return List.generate(7, (i) => TextEditingController(text: (i < src.length ? src[i] : '').trim()));
  }

  _DynamicRow.create(String key, {this.type = ''})
      : base = ContactField(key: key),
        originalType = '',
        keyCtrl = TextEditingController(text: key),
        label = TextEditingController(),
        value = TextEditingController(),
        customType = TextEditingController(),
        parts = key == 'ADR' ? List.generate(7, (_) => TextEditingController()) : null;

  String get category => base.category;

  ContactField? build() {
    String? labelText;
    final l = label.text.trim();
    if (l.isNotEmpty) labelText = l;
    if (parts != null) {
      if (!parts!.any((c) => c.text.trim().isNotEmpty)) return null;
      return base.copyWith(
        type: type.trim().isEmpty ? null : type.trim(),
        label: labelText,
        components: parts!.map((c) => c.text.trim()).toList(),
        value: parts!.map((c) => c.text.trim()).join(' '),
      );
    }
    final v = value.text.trim();
    if (v.isEmpty) return null;
    var key = base.key;
    var outType = type.trim();
    if (category == 'other') {
      key = ContactField.normalizeKey(keyCtrl.text);
      if (key.isEmpty) return null;
    }
    if (category == 'social') {
      if (outType == 'custom') outType = customType.text.trim();
      outType = ContactTypeMappings.canonicalProtocol(outType);
      if (type != originalType) {
        key = 'IMPP';
        if (outType.isEmpty || outType == 'custom') outType = 'other';
      }
    }
    if (key == 'N') {
      final segs = v.split(';').map((s) => s.trim()).toList();
      while (segs.length < 5) {
        segs.add('');
      }
      return base.copyWith(
        components: segs.sublist(0, 5),
        value: segs.sublist(0, 5).join(';'),
        type: outType.isEmpty ? null : outType,
        label: labelText,
      );
    }
    return base.copyWith(
      key: key,
      value: v,
      components: null,
      type: outType.isEmpty ? null : outType,
      label: labelText,
    );
  }

  void dispose() {
    keyCtrl.dispose();
    label.dispose();
    value.dispose();
    customType.dispose();
    if (parts != null) {
      for (final c in parts!) {
        c.dispose();
      }
    }
  }
}

class ContactEditorDialog extends ConsumerStatefulWidget {
  final Contact? contact;
  const ContactEditorDialog({super.key, this.contact});

  @override
  ConsumerState<ContactEditorDialog> createState() => _ContactEditorDialogState();
}

class _ContactEditorDialogState extends ConsumerState<ContactEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _family;
  late final TextEditingController _middle;
  late final TextEditingController _given;
  late final TextEditingController _nickname;
  late final TextEditingController _company;
  late final TextEditingController _department;
  late final TextEditingController _title;
  late final TextEditingController _note;
  String _avatar = '';
  late final List<_ValueRow> _phones;
  late final List<_ValueRow> _emails;
  late final List<_EventRow> _events;
  late final List<_DynamicRow> _dynamicRows;
  ContactDate? _birthday;
  bool _syncBirthday = true;
  bool _syncEvents = true;
  bool _saving = false;
  String? _error;
  Set<String> _selectedBooks = <String>{};
  bool _booksInitialized = false;
  /// v0.3.3：新建联系人时选择「系统通讯录账号（缓存）」而非远程同步通讯录。
  bool _systemTargetMode = false;
  String _systemAccountBookId = '${SystemContactCacheBooks.idPrefix}local';

  @override
  void initState() {
    super.initState();
    final c = widget.contact;
    _name = TextEditingController(text: displayContactName(c?.displayName ?? ''));
    _family = TextEditingController(text: c?.familyName ?? '');
    _middle = TextEditingController(text: c?.middleName ?? '');
    _given = TextEditingController(text: c?.givenName ?? '');
    _nickname = TextEditingController(text: c?.nickname ?? '');
    _company = TextEditingController(text: c?.company ?? '');
    _department = TextEditingController(text: c?.department ?? '');
    _title = TextEditingController(text: c?.title ?? '');
    _note = TextEditingController(text: c?.note ?? '');
    _avatar = c?.avatar ?? '';
    _phones = (c?.phones ?? const <ContactValue>[])
        .map((e) => _valueRowFrom(e, _kPhoneTypeOptions))
        .toList();
    _emails = (c?.emails ?? const <ContactValue>[])
        .map((e) => _valueRowFrom(e, _kEmailTypeOptions))
        .toList();
    if (_phones.isEmpty) _phones.add(_ValueRow('', 'cell'));
    if (_emails.isEmpty) _emails.add(_ValueRow('', 'home'));
    _family.addListener(_autoComposeName);
    _middle.addListener(_autoComposeName);
    _given.addListener(_autoComposeName);
    _events = (c?.events ?? const <ContactEvent>[])
        .map((e) => _EventRow(label: e.label, date: e.date))
        .toList();
    _dynamicRows = (c?.extraFields ?? const <ContactField>[])
        .map(_DynamicRow.new)
        .toList();
    _birthday = c?.birthday;
    _syncBirthday = c?.syncBirthday ?? true;
    _syncEvents = c?.syncEvents ?? true;
  }

  @override
  void dispose() {
    _family.removeListener(_autoComposeName);
    _middle.removeListener(_autoComposeName);
    _given.removeListener(_autoComposeName);
    _name.dispose();
    _family.dispose();
    _middle.dispose();
    _given.dispose();
    _nickname.dispose();
    _company.dispose();
    _department.dispose();
    _title.dispose();
    _note.dispose();
    for (final p in _phones) {
      p.dispose();
    }
    for (final e in _emails) {
      e.dispose();
    }
    for (final e in _events) {
      e.dispose();
    }
    for (final d in _dynamicRows) {
      d.dispose();
    }
    super.dispose();
  }

  /// 填写姓氏/中间名/名字时自动拼出全名；只改全名时不反向联动。
  void _autoComposeName() {
    final full = composeContactFullName(_family.text, _middle.text, _given.text);
    if (full.isEmpty) return;
    _name.text = full;
  }

  Future<void> _pickAvatar() async {
    try {
      final group = XTypeGroup(label: '图片', extensions: const ['jpg', 'jpeg', 'png', 'webp', 'gif']);
      final file = await openFile(acceptedTypeGroups: [group]);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final decoded = img.decodeImage(bytes);
      if (decoded == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('无法解析所选图片')));
        }
        return;
      }
      var out = decoded;
      const maxSide = 512;
      if (decoded.width > maxSide || decoded.height > maxSide) {
        out = decoded.width >= decoded.height
            ? img.copyResize(decoded, width: maxSide)
            : img.copyResize(decoded, height: maxSide);
      }
      final jpg = img.encodeJpg(out, quality: 82);
      if (!mounted) return;
      setState(() => _avatar = 'data:image/jpeg;base64,${base64Encode(jpg)}');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('选择头像失败：$e')));
      }
    }
  }

  Future<void> _save() async {
    final name = displayContactName(_name.text);
    if (name.isEmpty) {
      setState(() => _error = '请填写联系人姓名');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final phones = _phones
        .where((e) => e.value.text.trim().isNotEmpty)
        .map((e) {
          final label = e.custom.text.trim();
          return ContactValue(e.value.text.trim(), type: e.type, label: label.isEmpty ? null : label);
        })
        .toList();
    final emails = _emails
        .where((e) => e.value.text.trim().isNotEmpty)
        .map((e) {
          final label = e.custom.text.trim();
          return ContactValue(e.value.text.trim(), type: e.type, label: label.isEmpty ? null : label);
        })
        .toList();
    final extraFields = _dynamicRows
        .map((r) => r.build())
        .whereType<ContactField>()
        .toList();
    final events = <ContactEvent>[];
    for (final e in _events) {
      final date = e.date;
      if (date == null || !date.isValid) continue;
      final label = e.label.text.trim().isEmpty ? '纪念日' : e.label.text.trim();
      events.add(ContactEvent(label: label, date: date));
    }
    // v0.3.3：区分「系统账号缓存联系人」与「远程同步联系人」两种保存路径
    final existing = widget.contact;
    final editingCache = existing?.isSystemCached ?? false;
    final createSystem = existing == null && _systemTargetMode;
    final accounts = ref.read(syncAccountsProvider).value ?? const <Map<String, Object?>>[];
    final systemContacts = SyncTargets.systemContactsAvailable(accounts);
    Map<String, String>? systemAccount;
    if (createSystem) {
      final registry = SystemContactCacheBooks.accountsFromSettings(
        ref.read(settingsProvider).valueOrNull ?? const {},
      );
      final chosen = registry[_systemAccountBookId];
      systemAccount = {'name': chosen?['name'] ?? '', 'type': chosen?['type'] ?? ''};
    } else if (!editingCache && !systemContacts && _selectedBooks.isEmpty) {
      setState(() {
        _saving = false;
        _error = '没有可用的同步落点：请先在控制台添加 CardDAV 远程账户（桌面端无系统通讯录通道）';
      });
      return;
    }
    // v0.3.0：开启生日/事件派生时，「生日与纪念日」分类必须已绑定远程集合（系统缓存联系人不参与）
    final wantsDerived = !editingCache &&
        !createSystem &&
        ((_syncBirthday && _birthday != null && _birthday!.isValid) ||
            (_syncEvents && events.isNotEmpty));
    if (wantsDerived) {
      final bound = await _ensureBirthdayBound();
      if (!bound) {
        if (mounted) setState(() => _saving = false);
        return;
      }
    }
    final contact = existing == null
        ? Contact.create(
            displayName: name,
            givenName: _given.text.trim(),
            middleName: _middle.text.trim(),
            familyName: _family.text.trim(),
            nickname: _nickname.text.trim(),
            phones: phones,
            emails: emails,
            company: _company.text.trim(),
            department: _department.text.trim(),
            title: _title.text.trim(),
            avatar: _avatar,
            note: _note.text.trim(),
            birthday: _birthday,
            events: events,
            extraFields: extraFields,
            syncBirthday: !createSystem && _syncBirthday,
            syncEvents: !createSystem && _syncEvents,
          )
        : existing.copyWith(
            displayName: name,
            givenName: _given.text.trim(),
            middleName: _middle.text.trim(),
            familyName: _family.text.trim(),
            nickname: _nickname.text.trim(),
            phones: phones,
            emails: emails,
            company: _company.text.trim(),
            department: _department.text.trim(),
            title: _title.text.trim(),
            avatar: _avatar,
            note: _note.text.trim(),
            birthday: _birthday,
            clearBirthday: _birthday == null,
            events: events,
            extraFields: extraFields,
            syncBirthday: !editingCache && _syncBirthday,
            syncEvents: !editingCache && _syncEvents,
          );
    try {
      await ref.read(contactActionsProvider).save(
            contact,
            bookIds: editingCache || createSystem ? null : _selectedBooks,
            systemAccount: systemAccount,
          );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存失败：$e';
        });
      }
    }
  }

  /// v0.3.0：确保「生日与纪念日」派生分类已绑定远程集合；未绑定时引导选择 CalDAV 账户并新建集合。
  Future<bool> _ensureBirthdayBound() async {
    final cal = await AppDatabase.instance.getCalendar(ContactScheduleSync.birthdayCalendarId);
    final bound = cal != null &&
        cal['source_type'] == 'caldav' &&
        (cal['external_url'] as String? ?? '').isNotEmpty;
    if (bound) return true;
    if (!mounted) return false;
    final accounts = (ref.read(syncAccountsProvider).value ?? const <Map<String, Object?>>[])
        .where((a) =>
            a['protocol'] == 'caldav' && (a['enabled'] as int? ?? 1) == 1)
        .toList();
    if (accounts.isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('需要先配置 CalDAV 账户'),
          content: const Text('生日/纪念日派生事件会写入「生日与纪念日」分类，该分类需要绑定一个 CalDAV 远程集合作为同步落点。'
              '请先在控制台添加 CalDAV 远程账户，或关闭这两个开关后保存。'),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('知道了'))],
        ),
      );
      return false;
    }
    final picked = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('绑定「生日与纪念日」同步落点'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('将在一个 CalDAV 账户下创建「生日与纪念日」远程日历集合，派生事件会同时同步到系统日历与该集合。',
                style: TextStyle(fontSize: 12)),
            const SizedBox(height: 12),
            for (final a in accounts)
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
    if (picked == null) return false;
    try {
      await ref.read(calendarActionsProvider).bindBirthdayRemote(picked);
      return true;
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '绑定生日与纪念日远程集合失败：$e';
        });
      }
      return false;
    }
  }

  Future<void> _delete() async {
    final existing = widget.contact;
    if (existing == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除联系人「${existing.displayName}」？'),
        content: Text(existing.isSystemCached
            ? '将同时从手机系统通讯录对应账号中删除该联系人并清除本地缓存；'
                '远程通讯录中的独立副本不受影响。此操作不可恢复。'
            : '将同时从系统通讯录（Android 系统账号）与所有所属 CardDAV 远程通讯录删除该联系人，'
                '并移除由该联系人生成的生日/事件日程；此操作不可恢复。'),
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
    try {
      await ref.read(contactActionsProvider).delete(existing);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：$e')));
      }
      return;
    }
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final isMobile = MediaQuery.sizeOf(context).width < 600;
    final editing = widget.contact != null;
    final booksAsync = ref.watch(addressBooksProvider);
    final books = booksAsync.value ?? const <Map<String, Object?>>[];
    final accounts = ref.watch(syncAccountsProvider).value ?? const <Map<String, Object?>>[];
    final systemContacts = SyncTargets.systemContactsAvailable(accounts);
    // v0.3.3：系统通讯录分账号缓存联系人（编辑写回系统）与新建系统联系人目标
    final editingCache = widget.contact?.isSystemCached ?? false;
    final showSystemTargetToggle = !editing && SystemAccountBridge.instance.isSupported;
    final sysRegistry = SystemContactCacheBooks.accountsFromSettings(
      ref.watch(settingsProvider).valueOrNull ?? const {},
    );
    final sysAccountOptions = <Map<String, String>>[
      {'name': '', 'type': '', 'label': '本机'},
      ...sysRegistry.values.where((e) => (e['name'] ?? '').isNotEmpty || (e['type'] ?? '').isNotEmpty),
    ];
    // v0.3.0：只有启用且可写的 CardDAV 通讯录可作为编辑落点；本地/系统通讯录不作为独立数据落点
    final selectableBooks = SyncTargets.usableContactBooks(books);
    if (!_booksInitialized && booksAsync.hasValue) {
      _booksInitialized = true;
      final selectableIds = selectableBooks.map((b) => b['id'] as String).toSet();
      if (editing) {
        _selectedBooks = widget.contact!.bookIds.where(selectableIds.contains).toSet();
      } else {
        _selectedBooks = selectableIds.isEmpty ? <String>{} : {selectableIds.first};
      }
    }
    final hasTarget = editingCache || (showSystemTargetToggle && _systemTargetMode) ||
        systemContacts || _selectedBooks.isNotEmpty;
    final preservedCount = editing
        ? widget.contact!.bookIds
            .where((id) => !selectableBooks.any((b) => b['id'] == id))
            .length
        : 0;
    final allSelected = selectableBooks.isNotEmpty &&
        selectableBooks.every((b) => _selectedBooks.contains(b['id']));
    final dynamicRows = _dynamicRows;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(horizontal: isMobile ? 12 : 40, vertical: 24),
      child: Container(
        width: isMobile ? double.infinity : 580,
        constraints: const BoxConstraints(maxHeight: 760),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 18, 12, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(editing ? '编辑联系人' : '新建联系人',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: c.text)),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, color: c.textSub),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.danger.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(_error!, style: TextStyle(fontSize: 12, color: c.danger)),
                ),
              ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        _EditorAvatar(avatar: _avatar, size: 64),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('头像',
                                  style: TextStyle(
                                      fontSize: 11, fontWeight: FontWeight.w600, color: c.textSub)),
                              const SizedBox(height: 3),
                              Row(
                                children: [
                                  OutlinedButton.icon(
                                    key: const Key('contact-avatar-pick'),
                                    onPressed: _saving ? null : _pickAvatar,
                                    icon: const Icon(Icons.image_outlined, size: 15),
                                    label: Text(_avatar.isEmpty ? '选择头像' : '更换头像',
                                        style: const TextStyle(fontSize: 12)),
                                    style: OutlinedButton.styleFrom(
                                      minimumSize: const Size(0, 32),
                                      padding: const EdgeInsets.symmetric(horizontal: 10),
                                    ),
                                  ),
                                  if (_avatar.isNotEmpty) ...[
                                    const SizedBox(width: 6),
                                    TextButton(
                                      key: const Key('contact-avatar-remove'),
                                      onPressed: _saving
                                          ? null
                                          : () => setState(() => _avatar = ''),
                                      child: const Text('移除', style: TextStyle(fontSize: 12)),
                                    ),
                                  ],
                                ],
                              ),
                              Text('同步到 CardDAV 与系统通讯录（自动缩放压缩）',
                                  style: TextStyle(fontSize: 10, color: c.textSub)),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                            child: _field(
                                '姓氏',
                                _input(_family,
                                    hint: '可选',
                                    key: const Key('contact-family-name-field')),
                                c)),
                        const SizedBox(width: 8),
                        Expanded(
                            child: _field(
                                '中间名',
                                _input(_middle,
                                    hint: '可选',
                                    key: const Key('contact-middle-name-field')),
                                c)),
                        const SizedBox(width: 8),
                        Expanded(
                            child: _field(
                                '名字',
                                _input(_given,
                                    hint: '可选',
                                    key: const Key('contact-given-name-field')),
                                c)),
                      ],
                    ),
                    _field('全名 *',
                        TextField(
                          key: const Key('contact-display-name-field'),
                          controller: _name,
                          autofocus: true,
                          style: TextStyle(fontSize: 14, color: c.text),
                          decoration: const InputDecoration(
                              hintText: '填写姓氏/中间名/名字会自动拼接；也可直接输入'),
                        ),
                        c),
                    Row(
                      children: [
                        Expanded(child: _field('昵称', _input(_nickname, hint: '可选'), c)),
                        const SizedBox(width: 10),
                        Expanded(child: _field('公司', _input(_company, hint: '可选'), c)),
                      ],
                    ),
                    Row(
                      children: [
                        Expanded(
                            child: _field('部门',
                                TextField(
                                  key: const Key('contact-department-field'),
                                  controller: _department,
                                  style: TextStyle(fontSize: 13, color: c.text),
                                  decoration: const InputDecoration(hintText: '多级用 ; 分隔'),
                                ),
                                c)),
                        const SizedBox(width: 10),
                        Expanded(child: _field('职位', _input(_title, hint: '可选'), c)),
                      ],
                    ),
                    _field('生日', _DateSelector(
                      value: _birthday,
                      c: c,
                      emptyLabel: '未设置生日',
                      onChanged: (v) => setState(() => _birthday = v),
                    ), c),
                    _sectionTitle('电话', c),
                    for (var i = 0; i < _phones.length; i++) _valueRow(_phones, i, isPhone: true),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _phones.add(_ValueRow('', 'cell'))),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加电话'),
                      ),
                    ),
                    _sectionTitle('邮箱', c),
                    for (var i = 0; i < _emails.length; i++) _valueRow(_emails, i, isPhone: false),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _emails.add(_ValueRow('', 'home'))),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加邮箱'),
                      ),
                    ),
                    _sectionTitle('地址（动态字段）', c),
                    for (var i = 0; i < dynamicRows.length; i++)
                      if (dynamicRows[i].category == 'address') _addressRow(dynamicRows[i], i),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _dynamicRows.add(_DynamicRow.create('ADR', type: 'home'))),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加地址'),
                      ),
                    ),
                    _sectionTitle('网址（动态字段）', c),
                    for (var i = 0; i < dynamicRows.length; i++)
                      if (dynamicRows[i].category == 'url') _simpleDynamicRow(dynamicRows[i], i, '网址'),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _dynamicRows.add(_DynamicRow.create('URL'))),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加网址'),
                      ),
                    ),
                    _sectionTitle('社交工具 / 即时通讯（动态字段）', c),
                    for (var i = 0; i < dynamicRows.length; i++)
                      if (dynamicRows[i].category == 'social') _socialRow(dynamicRows[i], i),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _dynamicRows.add(_DynamicRow.create('IMPP', type: 'qq'))),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加社交工具'),
                      ),
                    ),
                    _sectionTitle('其它自定义字段', c),
                    for (var i = 0; i < dynamicRows.length; i++)
                      if (dynamicRows[i].category == 'other') _customDynamicRow(dynamicRows[i], i),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _dynamicRows.add(_DynamicRow.create('X-CUSTOM'))),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加自定义字段'),
                      ),
                    ),
                    _sectionTitle('事件 / 纪念日', c),
                    if (_events.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text('添加如「结婚纪念日」「相识纪念日」等每年重复事件，可同步到日程。',
                            style: TextStyle(fontSize: 11, color: c.textSub)),
                      ),
                    for (var i = 0; i < _events.length; i++) _eventRow(i),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _events.add(_EventRow())),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加事件'),
                      ),
                    ),
                    _field('备注', TextField(
                      controller: _note,
                      maxLines: 2,
                      style: TextStyle(fontSize: 13, color: c.text),
                      decoration: const InputDecoration(hintText: '可选'),
                    ), c),
                    const SizedBox(height: 4),
                    if (showSystemTargetToggle) ...[
                      _sectionTitle('写入方式', c),
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: c.bg,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.divider),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: ChoiceChip(
                                label: const Text('远程通讯录（同步）'),
                                selected: !_systemTargetMode,
                                onSelected: (_) => setState(() => _systemTargetMode = false),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: ChoiceChip(
                                key: const Key('contact-system-target-chip'),
                                label: const Text('系统账号（缓存）'),
                                selected: _systemTargetMode,
                                onSelected: (_) => setState(() => _systemTargetMode = true),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (editingCache) ...[
                      _sectionTitle('系统通讯录缓存', c),
                      Container(
                        key: const Key('contact-system-cache-note'),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: c.primary.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.divider),
                        ),
                        child: Text(
                          '来源账号：${SystemContactCacheBooks.labelFor(widget.contact!.nativeAccountType ?? '', widget.contact!.nativeAccountName ?? '')}。'
                          '此联系人仅作为系统通讯录缓存，编辑与删除会写回系统对应账号，不参与远程通讯录自动同步；'
                          '如需推送到远程，请点详情中的「复制到远程通讯录」生成独立副本。',
                          style: TextStyle(fontSize: 11, color: c.textSub, height: 1.5),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (showSystemTargetToggle && _systemTargetMode) ...[
                      _sectionTitle('写入系统通讯录账号', c),
                      Container(
                        key: const Key('contact-system-accounts'),
                        padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
                        decoration: BoxDecoration(
                          color: c.bg,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.divider),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final acc in sysAccountOptions)
                              InkWell(
                                key: Key('contact-system-account-${acc['label']}'),
                                onTap: () => setState(() {
                                  _systemAccountBookId = SystemContactCacheBooks.bookIdFor(
                                      acc['type'] ?? '', acc['name'] ?? '');
                                }),
                                child: SizedBox(
                                  height: 36,
                                  child: Row(
                                    children: [
                                      Icon(
                                        _systemAccountBookId ==
                                                SystemContactCacheBooks.bookIdFor(
                                                    acc['type'] ?? '', acc['name'] ?? '')
                                            ? Icons.radio_button_checked
                                            : Icons.radio_button_unchecked,
                                        size: 18,
                                        color: _systemAccountBookId ==
                                                SystemContactCacheBooks.bookIdFor(
                                                    acc['type'] ?? '', acc['name'] ?? '')
                                            ? c.primary
                                            : c.textSub,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(acc['label'] ?? '本机',
                                            style: TextStyle(fontSize: 12, color: c.text)),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.only(top: 2, bottom: 4),
                              child: Text(
                                '仅写入手机系统通讯录对应账号并作为缓存；不会推送到远程 CardDAV。'
                                '若所选账号受系统限制无法写入，将自动降级为本机账号。',
                                style: TextStyle(fontSize: 10, color: c.textSub, height: 1.4),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    _sectionTitle('所属通讯录', c),
                    if (!editingCache && !(showSystemTargetToggle && _systemTargetMode))
                      Container(
                      key: const Key('contact-books-section'),
                      padding: const EdgeInsets.fromLTRB(12, 6, 8, 8),
                      decoration: BoxDecoration(
                        color: c.bg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.divider),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  selectableBooks.isEmpty
                                      ? (systemContacts ? '仅系统通讯录（神奇日程账号）' : '暂无可选远程通讯录')
                                      : '选择保存后要同步到的通讯录',
                                  style: TextStyle(fontSize: 11, color: c.textSub),
                                ),
                              ),
                              if (selectableBooks.isNotEmpty)
                                TextButton(
                                  key: const Key('contact-books-select-all'),
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(0, 28),
                                    padding: const EdgeInsets.symmetric(horizontal: 8),
                                    textStyle: const TextStyle(fontSize: 11),
                                  ),
                                  onPressed: () => setState(() {
                                    if (allSelected) {
                                      _selectedBooks.clear();
                                    } else {
                                      _selectedBooks.addAll(
                                          selectableBooks.map((b) => b['id'] as String));
                                    }
                                  }),
                                  child: Text(allSelected ? '取消全选' : '全选'),
                                ),
                            ],
                          ),
                          if (systemContacts)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child: Row(
                                children: [
                                  Icon(Icons.phone_android, size: 14, color: c.success),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text('系统通讯录（神奇日程账号）· 必选同步落点',
                                        style: TextStyle(fontSize: 11, color: c.text)),
                                  ),
                                  Text('系统',
                                      style: TextStyle(fontSize: 9, color: c.success)),
                                ],
                              ),
                            ),
                          for (final b in selectableBooks)
                            InkWell(
                              key: Key('contact-book-option-${b['id']}'),
                              borderRadius: BorderRadius.circular(8),
                              onTap: () => setState(() {
                                final id = b['id'] as String;
                                if (!_selectedBooks.remove(id)) _selectedBooks.add(id);
                              }),
                              child: SizedBox(
                                height: 34,
                                child: Row(
                                  children: [
                                    Checkbox(
                                      value: _selectedBooks.contains(b['id']),
                                      onChanged: (_) => setState(() {
                                        final id = b['id'] as String;
                                        if (!_selectedBooks.remove(id)) _selectedBooks.add(id);
                                      }),
                                      visualDensity: VisualDensity.compact,
                                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    const SizedBox(width: 2),
                                    Container(
                                      width: 8,
                                      height: 8,
                                      decoration: BoxDecoration(
                                        color: bookColor(b['color_hex'] as String?),
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(addressBookDisplayName(b),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              fontSize: 12, fontWeight: FontWeight.w500, color: c.text)),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(bookKindLabel(b, withReadOnly: false),
                                        style: TextStyle(fontSize: 9, color: c.textSub)),
                                  ],
                                ),
                              ),
                            ),
                          if (preservedCount > 0)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text('已关联 $preservedCount 个只读/系统通讯录（保留，不随此处修改移除）',
                                  style: TextStyle(fontSize: 10, color: c.textSub)),
                            ),
                          if (selectableBooks.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                '加入 CardDAV 通讯录会在保存后同步上传；取消勾选会从对应远程通讯录移除。'
                                '${systemContacts ? '系统通讯录始终同步；全部取消远程通讯录时仅保留系统通讯录落点。' : '桌面端无系统通讯录通道，至少需勾选一个 CardDAV 通讯录。'}',
                                style: TextStyle(fontSize: 10, color: c.textSub, height: 1.35),
                              ),
                            ),
                          if (!hasTarget)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Container(
                                key: const Key('contact-no-target'),
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: c.danger.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '没有可用的同步落点：请先在控制台添加 CardDAV 远程账户'
                                  '${systemContacts ? '' : '（桌面端无系统通讯录通道）'}，新建联系人必须能同步到系统或远端。',
                                  style: TextStyle(fontSize: 11, color: c.danger, height: 1.35),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    _sectionTitle('同步到日程', c),
                    if (editingCache || (showSystemTargetToggle && _systemTargetMode))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text('系统通讯录缓存联系人不参与生日/事件派生；复制到远程通讯录后的独立副本可按需开启。',
                            style: TextStyle(fontSize: 10, color: c.textSub, height: 1.4)),
                      ),
                    _SyncSwitch(
                      title: '生日同步到日程',
                      subtitle: _birthday == null
                          ? '设置生日后生效：在「生日与纪念日」生成每年全天事件'
                          : '每年 ${_birthday!.format()} 生成全天事件；关闭将移除已生成事件',
                      value: _syncBirthday,
                      c: c,
                      onChanged: editingCache || (showSystemTargetToggle && _systemTargetMode)
                          ? null
                          : (v) => setState(() => _syncBirthday = v),
                    ),
                    _SyncSwitch(
                      title: '事件同步到日程',
                      subtitle: _events.isEmpty
                          ? '添加事件后生效：每个事件生成每年全天事件'
                          : '为 ${_events.where((e) => e.date != null).length} 个事件生成每年全天事件；关闭将移除已生成事件',
                      value: _syncEvents,
                      c: c,
                      onChanged: editingCache || (showSystemTargetToggle && _systemTargetMode)
                          ? null
                          : (v) => setState(() => _syncEvents = v),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '仅在日程中生成单向副本：修改或删除日程事件不会回写联系人；关闭开关或删除联系人才会移除生成的事件。',
                      style: TextStyle(fontSize: 10, color: c.textSub, height: 1.4),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 18),
              child: Row(
                children: [
                  if (editing)
                    TextButton.icon(
                      onPressed: _saving ? null : _delete,
                      icon: Icon(Icons.delete_outline, size: 18, color: c.danger),
                      label: Text('删除', style: TextStyle(color: c.danger)),
                    ),
                  const Spacer(),
                  TextButton(
                    onPressed: _saving ? null : () => Navigator.pop(context),
                    child: Text('取消', style: TextStyle(color: c.textSub)),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _saving || !hasTarget ? null : _save,
                    child: Text(_saving ? '保存中…' : '保存'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _input(TextEditingController ctrl, {String? hint, Key? key}) => TextField(
        key: key,
        controller: ctrl,
        style: TextStyle(fontSize: 13, color: colorsOf(context).text),
        decoration: InputDecoration(hintText: hint),
      );

  Widget _field(String label, Widget child, ScheduleColors c) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSub)),
            ),
            child,
          ],
        ),
      );

  Widget _sectionTitle(String text, ScheduleColors c) => Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 6),
        child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.text)),
      );

  Widget _valueRow(List<_ValueRow> rows, int index, {required bool isPhone}) {
    final c = colorsOf(context);
    final mappings = ref.watch(contactTypeMappingsProvider).value ?? ContactTypeMappings.defaults;
    final row = rows[index];
    final types = isPhone ? _kPhoneTypeOptions : _kEmailTypeOptions;
    final selected = types.contains(row.type) ? row.type : 'custom';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 88,
            child: DropdownButtonFormField<String>(
              key: Key('contact-${isPhone ? 'phone' : 'email'}-type-$index'),
              initialValue: selected,
              isExpanded: true,
              style: TextStyle(fontSize: 12, color: c.text),
              decoration: const InputDecoration(
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 10)),
              items: [
                for (final t in types)
                  DropdownMenuItem(value: t, child: Text(mappings.label(t))),
              ],
              onChanged: (v) => setState(() {
                row.type = v ?? types.first;
                if (row.type != 'custom') row.custom.clear();
              }),
            ),
          ),
          if (selected == 'custom') ...[
            const SizedBox(width: 6),
            SizedBox(
              width: 76,
              child: TextField(
                key: Key('contact-${isPhone ? 'phone' : 'email'}-custom-$index'),
                controller: row.custom,
                style: TextStyle(fontSize: 11, color: c.text),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '自定义',
                  contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              key: Key('contact-${isPhone ? 'phone' : 'email'}-value-$index'),
              controller: row.value,
              keyboardType: isPhone ? TextInputType.phone : TextInputType.emailAddress,
              style: TextStyle(fontSize: 13, color: c.text),
              decoration: InputDecoration(
                isDense: true,
                hintText: isPhone ? '电话号码' : 'name@example.com',
              ),
            ),
          ),
          IconButton(
            tooltip: '移除',
            onPressed: () => setState(() {
              final removed = rows.removeAt(index);
              removed.dispose();
              if (rows.isEmpty) rows.add(_ValueRow('', isPhone ? 'cell' : 'home'));
            }),
            icon: Icon(Icons.remove_circle_outline, size: 18, color: c.textSub),
          ),
        ],
      ),
    );
  }

  Widget _addressRow(_DynamicRow row, int index) {
    final c = colorsOf(context);
    final mappings = ref.watch(contactTypeMappingsProvider).value ?? ContactTypeMappings.defaults;
    const addrTypes = ['home', 'work', 'other', 'custom'];
    // 编辑/新增顺序：类型（下拉）→ 国家、省份、城市、地址、地址2、邮编
    const order = [6, 4, 3, 2, 1, 5];
    const partLabels = {6: '国家', 4: '省份', 3: '城市', 2: '地址', 1: '地址2', 5: '邮编'};
    final selected = addrTypes.contains(row.type) ? row.type : 'custom';
    return Container(
      key: Key('contact-adr-row-$index'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 100,
                child: DropdownButtonFormField<String>(
                  key: Key('contact-adr-type-$index'),
                  initialValue: selected,
                  isExpanded: true,
                  style: TextStyle(fontSize: 11, color: c.text),
                  decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 8)),
                  items: [
                    for (final t in addrTypes) DropdownMenuItem(value: t, child: Text(mappings.label(t))),
                  ],
                  onChanged: (v) => setState(() {
                    row.type = v ?? 'home';
                    if (row.type != 'custom') row.label.clear();
                  }),
                ),
              ),
              if (selected == 'custom' || row.label.text.trim().isNotEmpty) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: Key('contact-adr-label-$index'),
                    controller: row.label,
                    style: TextStyle(fontSize: 12, color: c.text),
                    decoration: const InputDecoration(isDense: true, hintText: '自定义分类'),
                  ),
                ),
              ] else
                const Spacer(),
              IconButton(
                tooltip: '移除地址',
                onPressed: () => setState(() {
                  row.dispose();
                  _dynamicRows.removeAt(index);
                }),
                icon: Icon(Icons.close, size: 17, color: c.textSub),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final i in order)
                SizedBox(
                  width: (i == 2 || i == 1) ? 184 : 120,
                  child: TextField(
                    key: Key('contact-adr-$i-$index'),
                    controller: row.parts![i],
                    style: TextStyle(fontSize: 11, color: c.text),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: partLabels[i],
                      labelStyle: TextStyle(fontSize: 9, color: c.textSub),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _simpleDynamicRow(_DynamicRow row, int index, String hint) {
    final c = colorsOf(context);
    final mappings = ref.watch(contactTypeMappingsProvider).value ?? ContactTypeMappings.defaults;
    final current = row.label.text.trim().toLowerCase();
    final isPreset = _kUrlPresets.contains(current);
    final selected = current.isEmpty ? 'other' : (isPreset ? current : 'custom');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 100,
            child: DropdownButtonFormField<String>(
              key: Key('contact-url-type-$index'),
              initialValue: selected,
              isExpanded: true,
              style: TextStyle(fontSize: 11, color: c.text),
              decoration: const InputDecoration(
                  isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 8)),
              items: [
                for (final t in [..._kUrlPresets, 'custom'])
                  DropdownMenuItem(value: t, child: Text(mappings.label(t))),
              ],
              onChanged: (v) => setState(() {
                final next = v ?? 'other';
                if (next == 'custom') {
                  row.label.text = '';
                } else {
                  row.label.text = next;
                }
              }),
            ),
          ),
          if (selected == 'custom') ...[
            const SizedBox(width: 6),
            SizedBox(
              width: 84,
              child: TextField(
                key: Key('contact-url-custom-$index'),
                controller: row.label,
                style: TextStyle(fontSize: 11, color: c.text),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '分类名',
                  contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              key: Key('contact-url-value-$index'),
              controller: row.value,
              style: TextStyle(fontSize: 13, color: c.text),
              decoration: InputDecoration(isDense: true, hintText: hint),
            ),
          ),
          IconButton(
            tooltip: '移除',
            onPressed: () => setState(() {
              row.dispose();
              _dynamicRows.removeAt(index);
            }),
            icon: Icon(Icons.remove_circle_outline, size: 18, color: c.textSub),
          ),
        ],
      ),
    );
  }

  Widget _socialRow(_DynamicRow row, int index) {
    final c = colorsOf(context);
    final mappings = ref.watch(contactTypeMappingsProvider).value ?? ContactTypeMappings.defaults;
    const protocols = [..._kSocialPresets, 'custom'];
    final current = row.type.trim().isNotEmpty
        ? ContactTypeMappings.canonicalProtocol(row.type)
        : ContactTypeMappings.canonicalProtocol(
            row.base.key.startsWith('X-') ? row.base.key.substring(2) : '');
    final isPreset = _kSocialPresets.contains(current);
    final selected = isPreset ? current : 'custom';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 96,
            child: DropdownButtonFormField<String>(
              key: Key('contact-social-type-$index'),
              initialValue: selected,
              isExpanded: true,
              style: TextStyle(fontSize: 11, color: c.text),
              decoration: const InputDecoration(
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 8)),
              items: [
                for (final t in protocols)
                  DropdownMenuItem(value: t, child: Text(mappings.label(t))),
              ],
              onChanged: (v) => setState(() {
                final next = v ?? 'other';
                row.type = next;
                if (next != 'custom') row.customType.clear();
              }),
            ),
          ),
          if (selected == 'custom') ...[
            const SizedBox(width: 6),
            SizedBox(
              width: 80,
              child: TextField(
                key: Key('contact-social-custom-$index'),
                controller: row.customType,
                style: TextStyle(fontSize: 11, color: c.text),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '协议名',
                  contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                ),
                onChanged: (_) {
                  if (row.type != 'custom') setState(() => row.type = 'custom');
                },
              ),
            ),
          ],
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              key: Key('contact-social-value-$index'),
              controller: row.value,
              style: TextStyle(fontSize: 13, color: c.text),
              decoration: InputDecoration(isDense: true, hintText: '账号 / 号码（${row.base.key}）'),
            ),
          ),
          IconButton(
            tooltip: '移除',
            onPressed: () => setState(() {
              row.dispose();
              _dynamicRows.removeAt(index);
            }),
            icon: Icon(Icons.remove_circle_outline, size: 18, color: c.textSub),
          ),
        ],
      ),
    );
  }

  Widget _customDynamicRow(_DynamicRow row, int index) {
    final c = colorsOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 96,
            child: TextField(
              controller: row.keyCtrl,
              style: TextStyle(fontSize: 11, color: c.text),
              decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 8)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: row.value,
              style: TextStyle(fontSize: 13, color: c.text),
              decoration: InputDecoration(isDense: true, hintText: '${row.base.key} 的值'),
            ),
          ),
          IconButton(
            tooltip: '移除字段',
            onPressed: () => setState(() {
              row.dispose();
              _dynamicRows.removeAt(index);
            }),
            icon: Icon(Icons.remove_circle_outline, size: 18, color: c.textSub),
          ),
        ],
      ),
    );
  }

  Widget _eventRow(int index) {
    final c = colorsOf(context);
    final row = _events[index];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
      decoration: BoxDecoration(color: c.bg, borderRadius: BorderRadius.circular(10), border: Border.all(color: c.divider)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: row.label,
                  style: TextStyle(fontSize: 13, color: c.text),
                  decoration: const InputDecoration(isDense: true, hintText: '事件名称，如：结婚纪念日'),
                ),
              ),
              IconButton(
                tooltip: '移除事件',
                onPressed: () => setState(() {
                  final removed = _events.removeAt(index);
                  removed.dispose();
                }),
                icon: Icon(Icons.close, size: 18, color: c.textSub),
              ),
            ],
          ),
          const SizedBox(height: 4),
          _DateSelector(
            value: row.date,
            c: c,
            emptyLabel: '选择事件日期',
            onChanged: (v) => setState(() => row.date = v),
          ),
        ],
      ),
    );
  }
}

class _DateSelector extends StatelessWidget {
  final ContactDate? value;
  final ScheduleColors c;
  final String emptyLabel;
  final ValueChanged<ContactDate?> onChanged;
  const _DateSelector({
    required this.value,
    required this.c,
    required this.emptyLabel,
    required this.onChanged,
  });

  Future<void> _pick(BuildContext context) async {
    final current = value;
    final initial = current == null
        ? DateTime.now()
        : DateTime(current.year ?? DateTime.now().year, current.month, current.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100),
      helpText: '选择日期（年份可稍后设为不显示）',
    );
    if (picked == null) return;
    onChanged(ContactDate(
      year: current != null && !current.hasYear ? null : picked.year,
      month: picked.month,
      day: picked.day,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final v = value;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.divider),
      ),
      child: Row(
        children: [
          Icon(Icons.cake_outlined, size: 16, color: c.textSub),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              v == null ? emptyLabel : '${v.format()}${v.hasYear ? '' : '（每年，不显示年份）'}',
              style: TextStyle(fontSize: 12, color: v == null ? c.textSub : c.text),
            ),
          ),
          if (v != null)
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => onChanged(v.hasYear
                  ? ContactDate(month: v.month, day: v.day)
                  : ContactDate(year: DateTime.now().year, month: v.month, day: v.day)),
              child: Text(v.hasYear ? '不含年份' : '补年份',
                  style: TextStyle(fontSize: 11, color: c.primary)),
            ),
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => _pick(context),
            child: Text(v == null ? '选择' : DateFormat('M月d日').format(
                DateTime(v.year ?? 2000, v.month, v.day)),
                style: TextStyle(fontSize: 12, color: c.primary, fontWeight: FontWeight.w600)),
          ),
          if (v != null)
            InkWell(
              onTap: () => onChanged(null),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(Icons.close, size: 15, color: c.textSub),
              ),
            ),
        ],
      ),
    );
  }
}

class _SyncSwitch extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ScheduleColors c;
  final ValueChanged<bool>? onChanged;
  const _SyncSwitch({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.c,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        decoration: BoxDecoration(color: c.bg, borderRadius: BorderRadius.circular(10)),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: TextStyle(fontSize: 10, color: c.textSub, height: 1.35)),
                ],
              ),
            ),
            Switch(value: value, onChanged: onChanged),
          ],
        ),
      );
}

class _EditorAvatar extends StatelessWidget {
  final String avatar;
  final double size;
  const _EditorAvatar({required this.avatar, required this.size});

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final bytes = decodeAvatarBytes(avatar);
    Widget fallback() => Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c.surfaceAlt,
            borderRadius: BorderRadius.circular(size * 0.28),
          ),
          child: Icon(Icons.person_outline, size: size * 0.5, color: c.textSub),
        );
    if (bytes != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.28),
        child: Image.memory(bytes,
            width: size, height: size, fit: BoxFit.cover, gaplessPlayback: true,
            errorBuilder: (_, __, ___) => fallback()),
      );
    }
    if (avatar.trim().startsWith('http')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.28),
        child: Image.network(avatar.trim(),
            width: size, height: size, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => fallback()),
      );
    }
    return fallback();
  }
}
