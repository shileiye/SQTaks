import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../../shared/widgets/adaptive_scaffold.dart';
import '../database/app_database.dart';
import 'desktop_integration.dart';

typedef ShellAction = Future<void> Function();
typedef TrayInitializer = Future<bool> Function();
typedef SettingReader = Future<String> Function(String key, String fallback);

/// 桌面壳层生命周期：关闭到托盘、托盘左键恢复、右键菜单（打开软件 / 软件设置 / 同步设置 / 退出软件）
/// 以及 `--autostart` 启动到托盘。页面状态由 `appViewProvider` 维护，恢复窗口时保持关闭前页面。
///
/// 关闭策略（v0.0.5 修复）：
/// - 应用启动即由 `main()` 调用 `setPreventClose(true)` 拦截关闭按钮，避免初始化时序窗口；
/// - `close_to_tray=1` 时点击关闭：若托盘尚未就绪则先重试初始化；托盘仍不可用时最小化到任务栏，
///   绝不直接退出进程（修复此前托盘初始化异常时直接退出的问题）；
/// - Windows 右键托盘图标主动弹出菜单（此前误以为插件会自动弹出，导致 Windows 无法打开托盘菜单）；
/// - 仅当设置关闭或用户选择「退出软件」时才真正退出。
class DesktopShellService with TrayListener, WindowListener {
  DesktopShellService._();
  static final DesktopShellService instance = DesktopShellService._();

  /// 测试注入构造：不触碰真实窗口/托盘插件与数据库。
  @visibleForTesting
  factory DesktopShellService.forTest({
    TrayInitializer? trayInitializer,
    ShellAction? hideAction,
    ShellAction? showAction,
    ShellAction? minimizeAction,
    ShellAction? quitAction,
    SettingReader? settingReader,
    bool trayReady = false,
  }) {
    final s = DesktopShellService._();
    s._trayInitializerOverride = trayInitializer;
    s._hideOverride = hideAction;
    s._showOverride = showAction;
    s._minimizeOverride = minimizeAction;
    s._quitOverride = quitAction;
    s._settingReaderOverride = settingReader;
    s._trayReady = trayReady;
    return s;
  }

  bool _initialized = false;
  bool _quitting = false;
  bool _trayReady = false;
  bool _hidden = false;
  void Function(AppView view)? _onNavigate;
  bool startHiddenRequested = false;

  TrayInitializer? _trayInitializerOverride;
  ShellAction? _hideOverride;
  ShellAction? _showOverride;
  ShellAction? _minimizeOverride;
  ShellAction? _quitOverride;
  SettingReader? _settingReaderOverride;

  static const menuOpen = 'open_app';
  static const menuSettings = 'open_settings';
  static const menuSync = 'open_sync';
  static const menuQuit = 'quit_app';

  bool get isTrayReady => _trayReady;
  bool get isHidden => _hidden;
  bool get isQuitting => _quitting;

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

    await _ensureTray();

    if (startHidden ?? startHiddenRequested) {
      if (_trayReady) {
        await hideToTray();
      } else {
        // 托盘不可用时兜底显示窗口，避免应用启动后完全不可见
        await showWindow();
      }
    }
  }

  /// 初始化（或重试初始化）托盘图标与菜单，成功返回 true。
  Future<bool> _ensureTray() async {
    if (_trayReady) return true;
    final custom = _trayInitializerOverride;
    if (custom != null) {
      try {
        _trayReady = await custom();
      } catch (e) {
        debugPrint('Tray init failed (test): $e');
        _trayReady = false;
      }
      return _trayReady;
    }
    try {
      final iconPath = Platform.isWindows ? 'assets/tray_icon.ico' : 'assets/tray_icon.png';
      final resolved = p.join(
          p.dirname(Platform.resolvedExecutable), 'data', 'flutter_assets', iconPath);
      if (!Platform.isWindows || !await File(resolved).exists()) {
        // 仅记录日志，仍继续尝试：tray_manager 内部会按自身规则解析资源路径
        debugPrint('Tray icon path check: $resolved exists=${await File(resolved).exists()}');
      }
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
    return _trayReady;
  }

  Future<void> showWindow() async {
    final override = _showOverride;
    if (override != null) {
      await override();
      _hidden = false;
      return;
    }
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
    final override = _hideOverride;
    if (override != null) {
      await override();
      _hidden = true;
      return;
    }
    try {
      await windowManager.setSkipTaskbar(true);
      await windowManager.hide();
      _hidden = true;
    } catch (e) {
      debugPrint('Hide to tray failed: $e');
    }
  }

  /// 托盘不可用时的安全兜底：最小化到任务栏而不是退出进程。
  Future<void> minimizeToTaskbar() async {
    final override = _minimizeOverride;
    if (override != null) {
      await override();
      _hidden = false;
      return;
    }
    try {
      await windowManager.show();
      await windowManager.minimize();
      _hidden = false;
    } catch (e) {
      debugPrint('Minimize fallback failed: $e');
    }
  }

  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    final override = _quitOverride;
    if (override != null) {
      await override();
      return;
    }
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

  Future<String> _readSetting(String key, String fallback) async {
    final override = _settingReaderOverride;
    if (override != null) return override(key, fallback);
    return AppDatabase.instance.getSetting(key, fallback);
  }

  /// 处理窗口关闭请求：仅在关闭到托盘被禁用时才退出；否则隐藏到托盘（失败则最小化保活）。
  Future<void> handleCloseRequest() async {
    if (_quitting) return;
    var raw = '1';
    try {
      raw = await _readSetting('close_to_tray', '1');
    } catch (_) {}
    final closeToTray = raw != '0';
    if (!closeToTray) {
      await quit();
      return;
    }
    var ready = _trayReady;
    if (!ready) ready = await _ensureTray();
    if (ready) {
      await hideToTray();
    } else {
      // 托盘初始化失败也不能直接退出：最小化到任务栏，用户仍可从任务栏恢复
      await minimizeToTaskbar();
    }
  }

  // ---------- WindowListener ----------
  @override
  void onWindowClose() {
    if (_quitting) return;
    unawaited(handleCloseRequest());
  }

  // ---------- TrayListener ----------
  @override
  void onTrayIconMouseDown() {
    // 左键点击托盘图标：恢复窗口并保持关闭前页面
    unawaited(showWindow());
  }

  @override
  void onTrayIconRightMouseDown() {
    // Windows 与 macOS/Linux 均由应用主动弹出右键菜单（tray_manager 不会自动弹出）
    unawaited(popUpTrayMenu());
  }

  Future<void> popUpTrayMenu() async {
    try {
      await trayManager.popUpContextMenu();
    } catch (e) {
      debugPrint('Tray menu popup failed: $e');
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
        _onNavigate?.call(AppView.console);
      case menuQuit:
        unawaited(quit());
      default:
        break;
    }
  }
}

