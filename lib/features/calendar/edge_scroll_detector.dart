import 'dart:async';

import 'package:flutter/gestures.dart' show PointerScrollEvent, PointerSignalEvent;
import 'package:material_ui/material_ui.dart';

/// 纵向滚动到边界后继续拖动/滚轮越界时触发切换（上一周期 / 下一周期）。
///
/// - 方向约定：`+1` 表示继续向下（`onShift(1)`，切换下一周期）；`-1` 表示向上（上一周期）。
/// - 触摸/鼠标拖动通过 [OverscrollNotification] 累积越界距离，超过 [threshold] 触发一次；
/// - 鼠标滚轮在已到顶/底时继续滚动同样累积触发（解决内容不足一屏或边界无法拖出 overscroll 的场景）；
/// - 触发后进入短暂冷却，等待调用方跳转到对侧边界。
class EdgeScrollDetector extends StatefulWidget {
  final Widget child;
  final ScrollController controller;
  final ValueChanged<int> onShift;
  final double threshold;
  final Duration cooldown;

  const EdgeScrollDetector({
    super.key,
    required this.child,
    required this.controller,
    required this.onShift,
    this.threshold = 48,
    this.cooldown = const Duration(milliseconds: 420),
  });

  @override
  State<EdgeScrollDetector> createState() => _EdgeScrollDetectorState();
}

class _EdgeScrollDetectorState extends State<EdgeScrollDetector> {
  double _accum = 0;
  bool _locked = false;
  Timer? _unlockTimer;
  Timer? _resetTimer;

  @override
  void dispose() {
    _unlockTimer?.cancel();
    _resetTimer?.cancel();
    super.dispose();
  }

  void _scheduleReset() {
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _accum = 0;
    });
  }

  void _add(double delta) {
    if (_locked || delta == 0) return;
    if (_accum != 0 && _accum.sign != delta.sign) _accum = 0;
    _accum += delta;
    _scheduleReset();
    if (_accum.abs() >= widget.threshold) {
      final dir = _accum > 0 ? 1 : -1;
      _accum = 0;
      _locked = true;
      widget.onShift(dir);
      _unlockTimer?.cancel();
      _unlockTimer = Timer(widget.cooldown, () {
        if (mounted) _locked = false;
      });
    }
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (_locked) return false;
    if (n is OverscrollNotification) {
      // clamping physics：正值表示越过底部（继续上滑→下一周期），负值表示越过顶部（下拉→上一周期）
      _add(n.overscroll);
    } else if (n is ScrollUpdateNotification) {
      // 兜底：bouncing physics 下越界像素
      final m = n.metrics;
      if (m.pixels > m.maxScrollExtent) {
        _add(m.pixels - m.maxScrollExtent);
      } else if (m.pixels < m.minScrollExtent) {
        _add(m.pixels - m.minScrollExtent);
      }
    } else if (n is ScrollEndNotification && !_locked) {
      _accum = 0;
    }
    return false;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (!widget.controller.hasClients) return;
    final pos = widget.controller.position;
    if (!pos.hasContentDimensions) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    if (_locked) {
      // 连续滚轮爆发期间延长冷却，避免一次长滚动跨过多个周期
      _unlockTimer?.cancel();
      _unlockTimer = Timer(widget.cooldown, () {
        if (mounted) _locked = false;
      });
      return;
    }
    if (dy > 0 && pos.pixels >= pos.maxScrollExtent - 0.5) {
      _add(dy);
    } else if (dy < 0 && pos.pixels <= pos.minScrollExtent + 0.5) {
      _add(dy);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerSignal: _onPointerSignal,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: widget.child,
      ),
    );
  }
}


/// 滚动边缘提示胶囊：仅当滚动到对应边缘（顶部/底部）时显示。
class EdgeHint extends StatelessWidget {
  final ScrollController controller;
  final bool atTop;
  final String text;
  final Color color;
  final Color background;
  final Color border;

  const EdgeHint({
    super.key,
    required this.controller,
    required this.atTop,
    required this.text,
    required this.color,
    required this.background,
    required this.border,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        var visible = false;
        if (controller.hasClients) {
          final p = controller.position;
          if (!p.hasContentDimensions) {
            visible = atTop;
          } else if (atTop) {
            visible = p.pixels <= p.minScrollExtent + 1;
          } else {
            visible = p.pixels >= p.maxScrollExtent - 1;
          }
        }
        return AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: const Duration(milliseconds: 160),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: background.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(100),
                border: Border.all(color: border.withValues(alpha: 0.7)),
              ),
              child: Text(
                text,
                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: color),
              ),
            ),
          ),
        );
      },
    );
  }
}
