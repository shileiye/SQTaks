import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/schedule_item.dart';
import '../utils/ical_codec.dart';

/// 与 Windows / Android / macOS / iOS 原生日历双向同步的平台通道。
/// 各端实现同一组方法：requestPermission / fetchEvents / upsertEvent / deleteEvent。
class NativeCalendarBridge {
  NativeCalendarBridge._() : _channel = const MethodChannel('com.magicschedule/native_calendar');
  static final NativeCalendarBridge instance = NativeCalendarBridge._();
  final MethodChannel _channel;

  String get platformLabel {
    if (kIsWeb) return 'Web（不支持）';
    if (defaultTargetPlatform == TargetPlatform.windows) return 'Windows 日历';
    if (defaultTargetPlatform == TargetPlatform.macOS) return 'macOS 日历';
    if (defaultTargetPlatform == TargetPlatform.iOS) return 'iOS 日历';
    if (defaultTargetPlatform == TargetPlatform.android) return 'Android 日历';
    return '系统日历';
  }

  Future<bool> requestPermission() async {
    try {
      final r = await _channel.invokeMethod<bool>('requestPermission');
      return r ?? false;
    } on PlatformException catch (e) {
      debugPrint('NativeCalendar.requestPermission: ${e.code} ${e.message}');
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<List<ScheduleItem>> fetchEvents(DateTime from, DateTime to) async {
    try {
      final raw = await _channel.invokeMethod<String>('fetchEvents', {
        'from': from.millisecondsSinceEpoch,
        'to': to.millisecondsSinceEpoch,
      });
      if (raw == null || raw.isEmpty) return [];
      // v0.0.8：修复旧版兜底到不存在的 `native_synced` 日历导致系统日程拉取后不可见的问题
      return ICalCodec.decodeCalendar(raw, fallbackCalendar: 'local_work');
    } on PlatformException catch (e) {
      debugPrint('NativeCalendar.fetchEvents: ${e.code} ${e.message}');
      return [];
    } catch (_) {
      return [];
    }
  }

  Future<String?> upsertEvent(ScheduleItem item) async {
    try {
      return await _channel.invokeMethod<String>('upsertEvent', {
        'uid': item.uid,
        'ics': ICalCodec.encodeCalendar([item]),
      });
    } on PlatformException catch (e) {
      debugPrint('NativeCalendar.upsertEvent: ${e.code} ${e.message}');
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> deleteEvent(String uid) async {
    try {
      final r = await _channel.invokeMethod<bool>('deleteEvent', {'uid': uid});
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 供平台端注册变更回调时使用的事件编码。
  static Map<String, String> encodeItem(ScheduleItem item) => {
        'uid': item.uid,
        'title': item.title,
        'payload': jsonEncode(item.toMap()),
      };
}
