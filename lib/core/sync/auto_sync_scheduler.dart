import 'dart:async';

import 'package:flutter/foundation.dart';

/// 定时自动同步调度器：与页面生命周期解耦，应用隐藏到托盘/后台时仍按配置间隔
/// 自动拉取远端同步源变更并推送到本地（双向同步），不再依赖手动点击「立即同步」。
///
/// 配置项：
/// - `auto_sync_enabled`：'1' 开启（默认）/ '0' 关闭；
/// - `sync_interval_minutes`：同步间隔（1–1440 分钟，默认 15）。
class AutoSyncScheduler {
  AutoSyncScheduler({
    required this.loadSettings,
    required this.sync,
    this.startupDelay = const Duration(seconds: 3),
  });

  final Future<Map<String, String>> Function() loadSettings;
  final Future<void> Function() sync;
  final Duration startupDelay;

  Timer? _timer;
  Timer? _startupTimer;
  bool _busy = false;
  bool _started = false;
  String? _signature;
  int? _intervalMinutes;
  bool _enabled = true;

  bool get isEnabled => _enabled;
  int? get intervalMinutes => _intervalMinutes;
  bool get hasActiveTimer => _timer?.isActive ?? false;

  /// 启动调度：读取配置、按间隔注册周期任务，并在启动后延迟执行一次自动同步，
  /// 确保远端在其它设备上的修改无需手动操作即可同步到本地。
  Future<void> start() async {
    if (_started) return;
    _started = true;
    await refresh();
    _startupTimer?.cancel();
    _startupTimer = Timer(startupDelay, () => unawaited(_tick()));
  }

  /// 重新读取配置并应用（设置页修改同步开关/间隔后无需重启应用）。
  Future<void> refresh() async {
    try {
      applySettings(await loadSettings());
    } catch (_) {
      // 读取配置失败时保持既有配置
    }
  }

  void applySettings(Map<String, String> settings) {
    final enabled = (settings['auto_sync_enabled'] ?? '1') != '0';
    final minutes =
        (int.tryParse(settings['sync_interval_minutes'] ?? '15') ?? 15).clamp(1, 1440);
    final signature = '$enabled|$minutes';
    _enabled = enabled;
    _intervalMinutes = minutes;
    if (signature == _signature) return;
    _signature = signature;
    _timer?.cancel();
    _timer = null;
    if (!enabled) return;
    _timer = Timer.periodic(Duration(minutes: minutes), (_) => unawaited(_tick()));
  }

  Future<void> _tick() async {
    if (!_enabled || _busy) return;
    _busy = true;
    try {
      await sync();
    } catch (e) {
      debugPrint('Auto sync tick failed: $e');
    } finally {
      _busy = false;
    }
  }

  /// 立即触发一次自动同步（测试与手动唤醒使用）。
  @visibleForTesting
  Future<void> triggerNow() => _tick();

  void dispose() {
    _timer?.cancel();
    _startupTimer?.cancel();
    _timer = null;
    _startupTimer = null;
    _started = false;
    _signature = null;
  }
}
