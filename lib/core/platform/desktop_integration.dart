import 'dart:io';

import 'package:flutter/foundation.dart';

typedef ProcessRunner = Future<ProcessResult> Function(String executable, List<String> args);

class DesktopOpResult {
  final bool ok;
  final String? message;
  const DesktopOpResult(this.ok, [this.message]);
  @override
  String toString() => ok ? 'ok' : (message ?? '操作失败');
}

/// 桌面系统集成：开机启动（Windows 注册表 / macOS LaunchAgent / Linux autostart）与
/// Windows 后台同步服务（任务计划程序，登录后以 --autostart 隐藏启动并持续同步）。
class DesktopIntegration {
  DesktopIntegration({
    ProcessRunner? runner,
    String? executablePath,
    this.taskName = defaultTaskName,
    this.regValueName = 'SQTaks',
    this.platformOverride,
  })  : _runner = runner ?? _defaultRunner,
        _exePath = executablePath;

  static const defaultTaskName = 'SQTaksBackgroundSync';

  final ProcessRunner _runner;
  final String? _exePath;
  final String taskName;
  final String regValueName;

  /// 测试注入：'windows' | 'macos' | 'linux'，为空时使用当前运行平台。
  final String? platformOverride;

  static final DesktopIntegration instance = DesktopIntegration();

  static bool get isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  static bool get isWindows => !kIsWeb && Platform.isWindows;

  bool get _isDesktop => platformOverride != null || isDesktop;
  bool get _isWindows => platformOverride != null
      ? platformOverride == 'windows'
      : isWindows;
  bool get _isMacOS => platformOverride == 'macos' || (platformOverride == null && Platform.isMacOS);
  bool get _isLinux => platformOverride == 'linux' || (platformOverride == null && Platform.isLinux);

  static Future<ProcessResult> _defaultRunner(String exe, List<String> args) =>
      Process.run(exe, args, runInShell: false);

  String get _exe {
    final custom = _exePath;
    if (custom != null && custom.isNotEmpty) return custom;
    return Platform.resolvedExecutable;
  }

  // ---------- 开机启动 ----------
  List<String> buildAutoStartAddArgs(String exe) => [
        'add',
        r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run',
        '/v',
        regValueName,
        '/t',
        'REG_SZ',
        '/d',
        '"$exe" --autostart',
        '/f',
      ];

  List<String> buildAutoStartDeleteArgs() => [
        'delete',
        r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run',
        '/v',
        regValueName,
        '/f',
      ];

  Future<DesktopOpResult> setAutoStart(bool enabled) async {
    if (!_isDesktop) return const DesktopOpResult(false, '仅桌面端支持开机启动');
    try {
      if (_isWindows) {
        final res = await _runner(
          'reg',
          enabled ? buildAutoStartAddArgs(_exe) : buildAutoStartDeleteArgs(),
        );
        if (res.exitCode == 0) return const DesktopOpResult(true);
        return DesktopOpResult(false, _output(res).trim());
      }
      if (_isMacOS) {
        final file = File('${Platform.environment['HOME']}/Library/LaunchAgents/com.magicschedule.sqtaks.plist');
        if (enabled) {
          await file.parent.create(recursive: true);
          await file.writeAsString('''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.magicschedule.sqtaks</string>
<key>ProgramArguments</key><array><string>${_xml(_exe)}</string><string>--autostart</string></array>
<key>RunAtLoad</key><true/>
</dict></plist>
''');
          return const DesktopOpResult(true);
        }
        if (await file.exists()) await file.delete();
        return const DesktopOpResult(true);
      }
      if (_isLinux) {
        final home = Platform.environment['HOME'] ?? '';
        final file = File('$home/.config/autostart/sqtaks.desktop');
        if (enabled) {
          await file.parent.create(recursive: true);
          await file.writeAsString('[Desktop Entry]\n'
              'Type=Application\n'
              'Name=神奇日程管理\n'
              'Exec="$_exe" --autostart\n'
              'X-GNOME-Autostart-enabled=true\n');
          return const DesktopOpResult(true);
        }
        if (await file.exists()) await file.delete();
        return const DesktopOpResult(true);
      }
      return const DesktopOpResult(false, '当前平台不支持开机启动');
    } catch (e) {
      return DesktopOpResult(false, '$e');
    }
  }

  // ---------- 后台同步服务（Windows 任务计划程序） ----------
  /// v0.2.0：Windows 定时后台同步任务——每 15 分钟以无界面模式运行一次三方同步，
  /// 无需打开应用即可拉取远端变动并写回系统日历 / 任务 / 联系人。
  List<String> buildTaskCreateArgs(String exe, {int minutes = 15}) => [
        '/Create',
        '/TN',
        taskName,
        '/TR',
        '"$exe" --background-sync',
        '/SC',
        'MINUTE',
        '/MO',
        '$minutes',
        '/RL',
        'LIMITED',
        '/F',
      ];

  List<String> buildTaskDeleteArgs() => ['/Delete', '/TN', taskName, '/F'];

  List<String> buildTaskQueryArgs() => ['/Query', '/TN', taskName];

  Future<DesktopOpResult> setBackgroundService(bool enabled) async {
    if (!_isWindows) {
      return const DesktopOpResult(false, '后台同步服务当前仅支持 Windows（移动端由系统后台任务同步）');
    }
    try {
      final args = enabled ? buildTaskCreateArgs(_exe) : buildTaskDeleteArgs();
      final res = await _runner('schtasks', args);
      if (res.exitCode == 0) return const DesktopOpResult(true);
      final out = _output(res).trim();
      // 删除不存在任务时视为已关闭
      if (!enabled && (out.contains('找不到') || out.toLowerCase().contains('cannot find'))) {
        return const DesktopOpResult(true);
      }
      return DesktopOpResult(false, out);
    } catch (e) {
      return DesktopOpResult(false, '$e');
    }
  }

  String _output(ProcessResult r) {
    final out = '${r.stdout ?? ''}';
    final err = '${r.stderr ?? ''}';
    return err.trim().isNotEmpty ? err : out;
  }

  String _xml(String s) =>
      s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
}
