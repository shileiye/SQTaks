import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/services.dart';

import '../models/contact.dart';

/// v0.0.8：Android 系统账号接入（参照 DAVx⁵ 的 AccountManager + SyncAdapter 模式）。
/// 桌面端（Windows/macOS/Linux）不启用系统账号，仍走 `NativeCalendarBridge` 原生日历桥接。
const String kSystemAccountName = '神奇日程';
const String kSystemAccountType = 'com.magicschedule.magic_schedule.account';
/// v0.3.1：联系人镜像使用独立账号「神奇通讯录」，与日历账号「神奇日程」分离，
/// 这样 MIUI 通讯录的账号列表会单独展示「神奇通讯录」，日历只展示「神奇日程」。
const String kContactsAccountName = '神奇通讯录';
const String kContactsAccountType = 'com.magicschedule.magic_schedule.contacts';
const String kSystemAccountChannel = 'com.magicschedule/system_account';

/// 只读导入的「系统其他日历」在本应用中的内置日历清单。
const String kNativeImportCalendarId = 'native_other';
const String kNativeImportCalendarName = '系统日历（仅导入）';
const String kNativeImportCalendarColor = '#0E7490';
const String kNativeImportUidPrefix = 'android_cal_';

class SystemAccountStatus {
  final bool supported;
  final bool accountExists;
  final String accountName;
  final String accountType;
  final int? calendarId;

  /// v0.0.9：系统日历显示名（null/非「神奇日程」表示系统侧名称异常，需要修复）。
  final String? calendarDisplayName;
  final int contactsCount;
  final int eventsCount;
  final bool contactsSyncable;
  final bool calendarSyncable;
  final bool autoSync;
  final bool pendingContacts;
  final bool pendingCalendar;
  final String? lastError;

  /// v0.3.1：「神奇通讯录」联系人账号是否存在（旧版原生未上报时按日历账号推断）。
  final bool contactsAccountExists;
  final String contactsAccountName;

  /// v0.3.1：是否已授予读/写通讯录权限；false 时联系人同步必须整体跳过（不得当作系统侧为空）。
  final bool contactsPermission;

  /// v0.3.2（v0.3.5 起不再主动写入 Settings，保留字段兼容旧诊断）：协议默认 true。
  final bool contactsSettingsVisible;

  /// v0.3.4（v0.3.5 起不再主动建立分组，保留字段兼容旧诊断）：协议默认 true。
  final bool contactsGroupVisible;

  const SystemAccountStatus({
    this.supported = false,
    this.accountExists = false,
    this.accountName = kSystemAccountName,
    this.accountType = kSystemAccountType,
    this.calendarId,
    this.calendarDisplayName,
    this.contactsCount = 0,
    this.eventsCount = 0,
    this.contactsSyncable = false,
    this.calendarSyncable = false,
    this.autoSync = false,
    this.pendingContacts = false,
    this.pendingCalendar = false,
    this.lastError,
    this.contactsAccountExists = true,
    this.contactsAccountName = kContactsAccountName,
    this.contactsPermission = true,
    this.contactsSettingsVisible = true,
    this.contactsGroupVisible = true,
  });

  factory SystemAccountStatus.fromMap(Map<Object?, Object?> m) => SystemAccountStatus(
        supported: m['supported'] == true,
        accountExists: m['accountExists'] == true,
        accountName: m['accountName']?.toString() ?? kSystemAccountName,
        accountType: m['accountType']?.toString() ?? kSystemAccountType,
        calendarId: (m['calendarId'] as num?)?.toInt(),
        calendarDisplayName: m['calendarDisplayName']?.toString(),
        contactsCount: (m['contactsCount'] as num?)?.toInt() ?? 0,
        eventsCount: (m['eventsCount'] as num?)?.toInt() ?? 0,
        contactsSyncable: m['contactsSyncable'] == true,
        calendarSyncable: m['calendarSyncable'] == true,
        autoSync: m['autoSync'] == true,
        pendingContacts: m['pendingContacts'] == true,
        pendingCalendar: m['pendingCalendar'] == true,
        lastError: m['lastError']?.toString(),
        contactsAccountExists: m['contactsAccountExists'] == true ||
            (m['contactsAccountExists'] == null && m['accountExists'] == true),
        contactsAccountName: m['contactsAccountName']?.toString() ?? kContactsAccountName,
        contactsPermission: m['contactsPermission'] != false,
        contactsSettingsVisible: m['contactsSettingsVisible'] != false,
        contactsGroupVisible: m['contactsGroupVisible'] != false,
      );
}

/// 系统通讯录中「神奇日程」账号下的联系人（org ContactsContract RawContact / Data）。
class SystemContactRow {
  final String sourceId; // RawContacts.SOURCE_ID = 本地联系人 uid
  final String providerId; // ContactsContract 联系人 ID
  final String displayName;
  final String givenName;
  final String middleName;
  final String familyName;
  final String nickname;
  final List<ContactValue> phones;
  final List<ContactValue> emails;
  final String company;
  final String department;
  final String title;
  final List<ContactField> extraFields;
  final String avatar;
  final String note;
  final ContactDate? birthday;
  final int? updatedAt;

  /// v0.3.3：其他账号联系人来源 raw contact ID 与系统账号（本机账号时两者为空）。
  final String rawContactId;
  final String accountName;
  final String accountType;

  const SystemContactRow({
    required this.sourceId,
    required this.providerId,
    required this.displayName,
    this.givenName = '',
    this.middleName = '',
    this.familyName = '',
    this.nickname = '',
    this.phones = const [],
    this.emails = const [],
    this.company = '',
    this.department = '',
    this.title = '',
    this.extraFields = const [],
    this.avatar = '',
    this.note = '',
    this.birthday,
    this.updatedAt,
    this.rawContactId = '',
    this.accountName = '',
    this.accountType = '',
  });

  factory SystemContactRow.fromMap(Map<Object?, Object?> m) {
    List<ContactValue> values(Object? v, String defaultType) {
      if (v is! List) return const [];
      return v
          .whereType<Map>()
          .map((e) => ContactValue(
                e['value']?.toString() ?? '',
                type: e['type']?.toString() ?? defaultType,
                label: e['label']?.toString(),
              ))
          .where((e) => e.value.trim().isNotEmpty)
          .toList();
    }

    final extra = <ContactField>[];
    if (m['extraFields'] is List) {
      for (final item in m['extraFields'] as List) {
        if (item is! Map) continue;
        final key = ContactField.normalizeKey(item['key']?.toString() ?? '');
        if (key.isEmpty) continue;
        final comps = (item['components'] as List?)
            ?.map((e) => e?.toString() ?? '')
            .toList();
        extra.add(ContactField(
          key: key,
          value: item['value']?.toString() ?? '',
          components: comps,
          type: item['type']?.toString(),
          label: item['label']?.toString(),
        ));
      }
    }
    return SystemContactRow(
      sourceId: m['sourceId']?.toString() ?? '',
      providerId: m['providerId']?.toString() ?? '',
      displayName: m['displayName']?.toString() ?? '',
      givenName: m['givenName']?.toString() ?? '',
      middleName: m['middleName']?.toString() ?? '',
      familyName: m['familyName']?.toString() ?? '',
      nickname: m['nickname']?.toString() ?? '',
      phones: values(m['phones'], 'cell'),
      emails: values(m['emails'], 'home'),
      company: m['company']?.toString() ?? '',
      department: m['department']?.toString() ?? '',
      title: m['title']?.toString() ?? '',
      extraFields: extra,
      avatar: m['avatar']?.toString() ?? '',
      note: m['note']?.toString() ?? '',
      birthday: ContactDate.parseVCard(m['birthday']?.toString()),
      updatedAt: (m['updatedAt'] as num?)?.toInt(),
      rawContactId: m['rawContactId']?.toString() ?? '',
      accountName: m['accountName']?.toString() ?? '',
      accountType: m['accountType']?.toString() ?? '',
    );
  }
}

/// 系统日历事件（CalendarContract.Events），含「神奇日程」账号日历与其他日历（导入）。
class SystemEventRow {
  final String uid; // Events.SYNC_DATA1（本应用 uid）；其他日历导入用 providerId 派生
  final String providerId;
  final String title;
  final String description;
  final String location;
  final String rrule;
  final int? startMs;
  final int? endMs;
  final bool allDay;
  final String calendarName;
  final String accountName;
  final bool dirty;

  const SystemEventRow({
    required this.uid,
    required this.providerId,
    required this.title,
    this.description = '',
    this.location = '',
    this.rrule = '',
    this.startMs,
    this.endMs,
    this.allDay = false,
    this.calendarName = '',
    this.accountName = '',
    this.dirty = false,
  });

  factory SystemEventRow.fromMap(Map<Object?, Object?> m) => SystemEventRow(
        uid: m['uid']?.toString() ?? '',
        providerId: m['providerId']?.toString() ?? '',
        title: m['title']?.toString() ?? '',
        description: m['description']?.toString() ?? '',
        location: m['location']?.toString() ?? '',
        rrule: m['rrule']?.toString() ?? '',
        startMs: (m['startMs'] as num?)?.toInt(),
        endMs: (m['endMs'] as num?)?.toInt(),
        allDay: m['allDay'] == true,
        calendarName: m['calendarName']?.toString() ?? '',
        accountName: m['accountName']?.toString() ?? '',
        dirty: m['dirty'] == true,
      );
}

/// 系统账号桥接接口（便于单元测试注入 fake）。
abstract class SystemAccountBridge {
  /// 全局可替换实例：测试中替换为 fake，用后恢复。
  static SystemAccountBridge instance = MethodChannelSystemAccountBridge();

  bool get isSupported;

  /// 注册系统侧数据变化监听（ContentObserver / SyncAdapter 回调）。
  void setOnSystemDataChanged(void Function(String area)? callback);

  Future<SystemAccountStatus> status();

  /// 创建/修复「神奇日程」系统账号与系统日历（幂等），返回最新状态。
  /// [periodSeconds] > 0 时同时下发系统周期同步间隔（秒，系统下限 900）。
  Future<SystemAccountStatus> ensureAccount({
    String accountName = kSystemAccountName,
    int periodSeconds = 0,
  });

  /// v0.0.9：按应用设置下发系统账号周期同步间隔（分钟，下限按系统约束取 15 分钟）。
  Future<void> updatePeriodicSync(int minutes);

  /// v0.0.9：注册/取消原生后台周期同步（WorkManager → 无界面引擎 → 三方同步总线）。
  Future<void> scheduleBackgroundSync({required int minutes, required bool enabled});

  /// 移除系统账号及其下联系人/日历数据（幂等）。
  Future<void> removeAccount();

  /// 把本应用联系人全量镜像到系统账号：新增 / 更新 / 删除（按 SOURCE_ID = uid 对齐）。
  /// 返回 uid → 系统联系人 providerId 映射。
  Future<Map<String, String>> pushContacts(List<Map<String, Object?>> contacts);

  /// 读取「神奇通讯录」账号下的全部联系人。
  /// v0.3.1：通道不可用/调用失败返回 null（区别于「系统侧确实没有联系人」的空列表），
  /// 调用方不得把 null 当作系统侧清空而传播删除。
  Future<List<SystemContactRow>?> pullContacts();

  /// 读取系统通讯录中其他账号的联系人（排除「神奇通讯录」与旧「神奇日程」账号），
  /// 用于系统通讯录分账号缓存；每行携带来源 rawContactId / accountName / accountType。
  Future<List<SystemContactRow>> pullOtherContacts();

  /// v0.3.3：在指定系统账号（本机账号时 [accountName]/[accountType] 为空）新建联系人。
  /// 仅写系统通讯录，不推送远程；返回实际写入的 rawContactId 与账号信息，失败返回 null。
  /// 默认实现供测试假桥安全忽略；真实通道在 [MethodChannelSystemAccountBridge] 覆写。
  Future<Map<String, String>?> createSystemContact(
    Map<String, Object?> contact, {
    String? accountName,
    String? accountType,
  }) async =>
      null;

  /// v0.3.3：按来源 rawContactId 更新系统其他账号联系人；仅写系统，不推送远程。
  Future<bool> updateSystemContact(String rawContactId, Map<String, Object?> contact) async => false;

  /// v0.3.3：按来源 rawContactId 删除系统其他账号联系人；仅写系统，不推送远程。
  Future<bool> deleteSystemContact(String rawContactId) async => false;

  /// 读取「神奇通讯录」账号下已被系统侧标记删除（DELETED=1）的 raw contact 的 SOURCE_ID。
  /// v0.3.6：用于区分「用户在系统通讯录删除联系人」与「读取异常/空结果」，支持删光与批量删除传播。
  Future<Set<String>> pullDeletedContactSourceIds() async => const <String>{};

  /// 读取「神奇日程」系统日历中已被系统侧标记删除（DELETED=1）事件的 SYNC_DATA1（uid）。
  /// v0.3.8：用于区分「用户在系统日历删除日程」与「账号/日历重建或读取异常导致的空结果」，
  /// 支持单条删除与删光/批量删除的安全传播。
  Future<Set<String>> pullDeletedEventUids() async => const <String>{};

  /// 清理系统侧已处理的 DIRTY / DELETED 标记（在拉取完成后调用）。
  Future<void> ackContacts();

  /// 把本应用事件全量镜像到「神奇日程」系统日历（按 SYNC_DATA1 = uid 对齐，全量对账）。
  Future<void> pushEvents(List<Map<String, Object?>> events);

  /// 读取「神奇日程」系统日历中的全部事件（不含已删除）。
  Future<List<SystemEventRow>> pullEvents();

  /// 读取系统其他日历（非「神奇日程」账号）在时间窗口内的事件（只读导入）。
  Future<List<SystemEventRow>> pullOtherEvents({required int fromMs, required int toMs});

  Future<void> ackEvents();

  /// 消费系统侧「有变更待同步」标记，返回是否曾有待处理变更。
  Future<bool> consumePending();

  Future<void> requestSync();

  Future<void> openAppSettings();
}

/// 通过 MethodChannel `com.magicschedule/system_account` 访问 Android 原生系统账号能力。
class MethodChannelSystemAccountBridge implements SystemAccountBridge {
  MethodChannelSystemAccountBridge({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(kSystemAccountChannel) {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  final MethodChannel _channel;
  void Function(String area)? _onSystemDataChanged;

  @override
  bool get isSupported => !kIsWeb && Platform.isAndroid;

  @override
  void setOnSystemDataChanged(void Function(String area)? callback) {
    _onSystemDataChanged = callback;
  }

  Future<Object?> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onSystemDataChanged') {
      final args = call.arguments;
      final area = args is Map ? (args['area']?.toString() ?? 'all') : 'all';
      _onSystemDataChanged?.call(area);
    }
    return null;
  }

  Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('SystemAccount.$method failed: ${e.code} ${e.message}');
      return null;
    } catch (e) {
      debugPrint('SystemAccount.$method failed: $e');
      return null;
    }
  }

  @override
  Future<SystemAccountStatus> status() async {
    final raw = await _call<Map<Object?, Object?>>('status');
    if (raw == null) return const SystemAccountStatus(supported: false);
    return SystemAccountStatus.fromMap(raw);
  }

  @override
  Future<SystemAccountStatus> ensureAccount({
    String accountName = kSystemAccountName,
    int periodSeconds = 0,
  }) async {
    final raw = await _call<Map<Object?, Object?>>('ensureAccount', {
      'accountName': accountName,
      'periodSeconds': periodSeconds,
    });
    if (raw == null) return const SystemAccountStatus(supported: false);
    return SystemAccountStatus.fromMap(raw);
  }

  @override
  Future<void> updatePeriodicSync(int minutes) async {
    await _call<Object>('updatePeriodicSync', {'minutes': minutes});
  }

  @override
  Future<void> scheduleBackgroundSync({required int minutes, required bool enabled}) async {
    await _call<Object>('scheduleBackgroundSync', {'minutes': minutes, 'enabled': enabled});
  }

  @override
  Future<void> removeAccount() async {
    await _call<Object>('removeAccount');
  }

  @override
  Future<Map<String, String>> pushContacts(List<Map<String, Object?>> contacts) async {
    final raw = await _call<Map<Object?, Object?>>('pushContacts', {'contacts': contacts});
    if (raw == null) return const {};
    return {for (final e in raw.entries) e.key.toString(): e.value?.toString() ?? ''};
  }

  @override
  Future<List<SystemContactRow>?> pullContacts() async {
    final raw = await _call<List<Object?>>('pullContacts');
    if (raw == null) return null;
    return raw.whereType<Map>().map(SystemContactRow.fromMap).toList();
  }

  @override
  Future<List<SystemContactRow>> pullOtherContacts() async {
    final raw = await _call<List<Object?>>('pullOtherContacts');
    if (raw == null) return const [];
    return raw.whereType<Map>().map(SystemContactRow.fromMap).toList();
  }

  @override
  Future<Map<String, String>?> createSystemContact(
    Map<String, Object?> contact, {
    String? accountName,
    String? accountType,
  }) async {
    final raw = await _call<Map<Object?, Object?>>('createSystemContact', {
      'contact': contact,
      'accountName': accountName ?? '',
      'accountType': accountType ?? '',
    });
    if (raw == null) return null;
    return {for (final e in raw.entries) e.key.toString(): e.value?.toString() ?? ''};
  }

  @override
  Future<bool> updateSystemContact(String rawContactId, Map<String, Object?> contact) async {
    final raw = await _call<Object>('updateSystemContact', {
      'rawContactId': rawContactId,
      'contact': contact,
    });
    return raw == true;
  }

  @override
  Future<bool> deleteSystemContact(String rawContactId) async {
    final raw = await _call<Object>('deleteSystemContact', {'rawContactId': rawContactId});
    return raw == true;
  }

  @override
  Future<Set<String>> pullDeletedContactSourceIds() async {
    final raw = await _call<List<Object?>>('pullDeletedContactSourceIds');
    if (raw == null) return const <String>{};
    return raw.map((e) => e?.toString() ?? '').where((e) => e.isNotEmpty).toSet();
  }

  @override
  Future<Set<String>> pullDeletedEventUids() async {
    final raw = await _call<List<Object?>>('pullDeletedEventUids');
    if (raw == null) return const <String>{};
    return raw.map((e) => e?.toString() ?? '').where((e) => e.isNotEmpty).toSet();
  }

  @override
  Future<void> ackContacts() async {
    await _call<Object>('ackContacts');
  }

  @override
  Future<void> pushEvents(List<Map<String, Object?>> events) async {
    await _call<Object>('pushEvents', {'events': events});
  }

  @override
  Future<List<SystemEventRow>> pullEvents() async {
    final raw = await _call<List<Object?>>('pullEvents');
    if (raw == null) return const [];
    return raw.whereType<Map>().map(SystemEventRow.fromMap).toList();
  }

  @override
  Future<List<SystemEventRow>> pullOtherEvents({required int fromMs, required int toMs}) async {
    final raw = await _call<List<Object?>>('pullOtherEvents', {'from': fromMs, 'to': toMs});
    if (raw == null) return const [];
    return raw.whereType<Map>().map(SystemEventRow.fromMap).toList();
  }

  @override
  Future<void> ackEvents() async {
    await _call<Object>('ackEvents');
  }

  @override
  Future<bool> consumePending() async {
    final raw = await _call<Object>('consumePending');
    return raw == true;
  }

  @override
  Future<void> requestSync() async {
    await _call<Object>('requestSync');
  }

  @override
  Future<void> openAppSettings() async {
    await _call<Object>('openAppSettings');
  }

  /// v0.2.0：开启/关闭 Android 后台常驻服务（不开应用也监听本地变动并自动同步）。
  Future<void> setResidentEnabled({required bool enabled, required int minutes}) async {
    await _call<Object>('setResidentEnabled', {'enabled': enabled, 'minutes': minutes});
  }
}

/// 后台常驻开关入口；仅在 Android 真实通道上生效，测试桩安全忽略。
Future<void> setResidentBackgroundSyncEnabled({
  required bool enabled,
  required int minutes,
}) async {
  final bridge = SystemAccountBridge.instance;
  if (bridge is MethodChannelSystemAccountBridge) {
    await bridge.setResidentEnabled(enabled: enabled, minutes: minutes);
  }
}
