import 'package:flutter/services.dart';

/// v0.3.5：Android 相机权限桥接（扫码页显式检查/申请/跳转设置，避免 mobile_scanner 静默黑屏）。
class CameraPermission {
  static const MethodChannel _channel = MethodChannel('com.magicschedule/camera_permission');

  /// 检查 CAMERA 权限；非 Android / 通道不可用时按已授权处理，交由扫码组件自行报错。
  static Future<bool> check() async {
    try {
      final ok = await _channel.invokeMethod<bool>('check');
      return ok ?? true;
    } on MissingPluginException {
      return true;
    } catch (_) {
      return true;
    }
  }

  /// 申请 CAMERA 权限；返回是否授权。
  static Future<bool> request() async {
    try {
      final ok = await _channel.invokeMethod<bool>('request');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 打开本应用系统设置页（用于权限被永久拒绝后手动开启）。
  static Future<bool> openSettings() async {
    try {
      final ok = await _channel.invokeMethod<bool>('openSettings');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
