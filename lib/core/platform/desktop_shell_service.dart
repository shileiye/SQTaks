import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../../shared/widgets/adaptive_scaffold.dart';
import '../database/app_database.dart';
import 'desktop_integration.dart';

/// 桌面壳层生命周期：关闭到托盘、托盘左键恢复、右键菜单（打开软件 / 软件设置 / 同步设置 / 退出软件）
/// 以及 `--autostart` 启动到托盘。页面状态由 `appViewProvider` 维护，恢复窗口时保持关闭前页面。
class DesktopShellService with TrayListener, WindowListener {
  DesktopShellService._();
  static final DesktopShellService instance = DesktopShellService._();

  bool _initialized = false;
  bool _quitting = false;
  bool _trayReady = false;
  bool _hidden = false;
  void Function(AppView view)? _onNavigate;
  bool startHiddenRequested = false;

  static const menuOpen = 'open_app';
  static const menuSettings = 'open_settings';
  static const menuSync = 'open_sync';
  static const menuQuit = 'quit_app';

  bool get isTrayReady => _trayReady;
  bool get isHidden => _hidden;

  Future<void> init({
    required void Function(AppView view) onNavigate,
    bool? startHidden,
  }) async {
    if (!DesktopIntegration.isDesktop || _initialized) return;
    _initialized = true;
    _onNavigate = onNavigate;

    try {
      await windowManager.setPreventClose(true);
      windowManager.addListener(this);
    } catch (e) {
      debugPrint('Window close hook init failed: $e');
    }

    try {
      final iconPath = Platform.isWindows ? 'assets/tray_icon.ico' : 'assets/tray_icon.png';
      await trayManager.setIcon(iconPath);
      await trayManager.setToolTip('神奇日程管理');
      await trayManager.setContextMenu(Menu(items: [
        MenuItem(key: menuOpen, label: '打开软件'),
        MenuItem.separator(),
        MenuItem(key: menuSettings, label: '软件设置'),
        MenuItem(key: menuSync, label: '同步设置'),
        MenuItem.separator(),
        MenuItem(key: menuQuit, label: '退出软件'),
      ]));
      trayManager.addListener(this);
      _trayReady = true;
    } catch (e) {
      debugPrint('Tray init failed: $e');
      _trayReady = false;
    }

    if (startHidden ?? startHiddenRequested) {
      if (_trayReady) {
        await hideToTray();
      } else {
        // 托盘不可用时兜底显示窗口，避免应用启动后完全不可见
        await showWindow();
      }
    }
  }

  Future<void> showWindow() async {
    try {
      await windowManager.setSkipTaskbar(false);
      await windowManager.show();
      await windowManager.focus();
      _hidden = false;
    } catch (e) {
      debugPrint('Show window failed: $e');
    }
  }

  Future<void> hideToTray() async {
    try {
      await windowManager.setSkipTaskbar(true);
      await windowManager.hide();
      _hidden = true;
    } catch (e) {
      debugPrint('Hide to tray failed: $e');
    }
  }

  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    try {
      await windowManager.setPreventClose(false);
    } catch (_) {}
    try {
      if (_trayReady) {
        trayManager.removeListener(this);
        await trayManager.destroy();
        _trayReady = false;
      }
    } catch (_) {}
    try {
      await windowManager.destroy();
    } catch (_) {
      exit(0);
    }
    // 若窗口销毁未立即结束进程，兜底退出
    Timer(const Duration(milliseconds: 1200), () => exit(0));
  }

  Future<void> _handleWindowClose() async {
    if (_quitting) return;
    var closeToTray = true;
    try {
      closeToTray = (await AppDatabase.instance.getSetting('close_to_tray', '1')) == '1';
    } catch (_) {}
    if (closeToTray && _trayReady) {
      await hideToTray();
    } else {
      await quit();
    }
  }

  // ---------- WindowListener ----------
  @override
  void onWindowClose() {
    if (_quitting) return;
    unawaited(_handleWindowClose());
  }

  // ---------- TrayListener ----------
  @override
  void onTrayIconMouseDown() {
    // 左键点击托盘图标：恢复窗口并保持关闭前页面
    unawaited(showWindow());
  }

  @override
  void onTrayIconRightMouseDown() {
    if (!Platform.isWindows) {
      unawaited(trayManager.popUpContextMenu());
    }
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case menuOpen:
        unawaited(showWindow());
      case menuSettings:
        unawaited(showWindow());
        _onNavigate?.call(AppView.settings);
      case menuSync:
        unawaited(showWindow());
        _onNavigate?.call(AppView.sync);
      case menuQuit:
        unawaited(quit());
      default:
        break;
    }
  }
}
