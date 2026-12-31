import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import 'app_shell.dart';

/// v0.4.0 新 UI 通用组件（设计稿 shared.js 对应物）：卡片、页头、分区标题、
/// 胶囊、徽标、空态与基础按钮，供一级页与二级页复用。

/// 统一圆角。
const kRadiusCard = 18.0;
const kRadiusInner = 12.0;

/// 页面容器：宽屏带最大宽度的留白布局，窄屏通栏。
class SqPageBody extends StatelessWidget {
  const SqPageBody({super.key, required this.child, this.scroll = true, this.maxWidth = 1180});
  final Widget child;
  final bool scroll;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= AppShell.wideBreakpoint;
    final body = Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: wide ? maxWidth : double.infinity),
        child: child,
      ),
    );
    if (!scroll) return body;
    return LayoutBuilder(builder: (context, box) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(wide ? 28 : 16, wide ? 24 : 14, wide ? 28 : 16, 40),
        child: body,
      );
    });
  }
}

/// 页头：标题 + 副题 + 右侧动作区。
class SqPageHeader extends StatelessWidget {
  const SqPageHeader({super.key, required this.title, this.subtitle, this.actions, this.leading});
  final String title;
  final String? subtitle;
  final List<Widget>? actions;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        if (leading != null) ...[leading!, const SizedBox(width: 10)],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700,
                color: c.text, letterSpacing: 0.5)),
            if (subtitle != null && subtitle!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(subtitle!, style: TextStyle(fontSize: 12.5, color: c.textFaint)),
            ],
          ]),
        ),
        if (actions != null) ...actions!,
      ]),
    );
  }
}

/// 基础卡片：surface 底、细线描边、18px 圆角。
class SqCard extends StatelessWidget {
  const SqCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.color, this.onTap, this.margin});
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final card = Container(
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? c.surface,
        borderRadius: BorderRadius.circular(kRadiusCard),
        border: Border.all(color: c.divider.withValues(alpha: 0.8)),
      ),
      // ListTile / InkWell 需要最近的 Material 承载背景与水波纹
      child: Material(
        type: MaterialType.transparency,
        child: child,
      ),
    );
    if (onTap == null) return card;
    return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(kRadiusCard), child: card);
  }
}

/// 分区标题（卡片内 / 卡片间共用）。
class SqSectionTitle extends StatelessWidget {
  const SqSectionTitle(this.text, {super.key, this.trailing, this.icon});
  final String text;
  final Widget? trailing;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 4, 2, 10),
      child: Row(children: [
        if (icon != null) ...[
          Icon(icon, size: 16, color: c.primary),
          const SizedBox(width: 6),
        ],
        Text(text, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: c.text, letterSpacing: 0.5)),
        const Spacer(),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

/// 小标签胶囊（分类色 / 状态）。
class SqTag extends StatelessWidget {
  const SqTag(this.text, {super.key, this.color, this.outline = false, this.icon});
  final String text;
  final Color? color;
  final bool outline;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final col = color ?? c.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: outline ? Colors.transparent : col.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(99),
        border: outline ? Border.all(color: col.withValues(alpha: 0.5)) : null,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[
          Icon(icon, size: 11, color: col),
          const SizedBox(width: 4),
        ],
        Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: col)),
      ]),
    );
  }
}

/// 数字徽标。
class SqBadge extends StatelessWidget {
  const SqBadge(this.count, {super.key, this.color});
  final int count;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final col = color ?? c.gold;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(99)),
      constraints: const BoxConstraints(minWidth: 18),
      child: Text(count > 99 ? '99+' : '$count', textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Colors.white)),
    );
  }
}

/// 软按钮（tint 底 + 主色文字）。
class SqSoftButton extends StatelessWidget {
  const SqSoftButton({super.key, required this.label, this.onPressed, this.icon, this.danger = false, this.expanded = false});
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool danger;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final col = danger ? c.danger : c.primary;
    final btn = FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(icon ?? Icons.add_rounded, size: 16),
      label: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
      style: FilledButton.styleFrom(
        backgroundColor: col.withValues(alpha: 0.12),
        foregroundColor: col,
        elevation: 0,
        minimumSize: Size(expanded ? double.infinity : 0, 38),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
    return expanded ? SizedBox(width: double.infinity, child: btn) : btn;
  }
}

/// 圆形图标按钮。
class SqIconButton extends StatelessWidget {
  const SqIconButton({super.key, required this.icon, this.onTap, this.tooltip, this.color, this.size = 34});
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final btn = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(99),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: c.divider),
        ),
        child: Icon(icon, size: size * 0.5, color: color ?? c.textSub),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}

/// 圆角搜索框。
class SqSearchField extends StatelessWidget {
  const SqSearchField({super.key, this.controller, this.hint, this.onChanged, this.suffix});
  final TextEditingController? controller;
  final String? hint;
  final ValueChanged<String>? onChanged;
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return TextField(
      controller: controller,
      onChanged: onChanged,
      style: TextStyle(fontSize: 13.5, color: c.text),
      decoration: InputDecoration(
        hintText: hint ?? '搜索…',
        prefixIcon: Icon(Icons.search_rounded, size: 18, color: c.textFaint),
        prefixIconConstraints: const BoxConstraints(minWidth: 36),
        isDense: true,
        suffixIcon: suffix,
        filled: true,
        fillColor: c.surface,
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: c.divider)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      ),
    );
  }
}

/// 空态。
class SqEmpty extends StatelessWidget {
  const SqEmpty(this.title, {super.key, this.subtitle, this.icon, this.actionLabel, this.onAction});
  final String title;
  final String? subtitle;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 36),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(color: c.surfaceAlt, shape: BoxShape.circle),
            child: Icon(icon ?? Icons.self_improvement_rounded, size: 30, color: c.textFaint),
          ),
          const SizedBox(height: 14),
          Text(title, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: c.text)),
          if (subtitle != null) ...[
            const SizedBox(height: 5),
            Text(subtitle!, style: TextStyle(fontSize: 12, color: c.textFaint), textAlign: TextAlign.center),
          ],
          if (onAction != null && actionLabel != null) ...[
            const SizedBox(height: 16),
            SqSoftButton(label: actionLabel!, onPressed: onAction, icon: Icons.add_rounded),
          ],
        ]),
      ),
    );
  }
}

/// 分段控件（日程视图切换 / 任务页签通用）。
class SqSegmented extends StatelessWidget {
  const SqSegmented({super.key, required this.items, required this.value, required this.onChanged, this.expanded = true});
  final List<(String, String)> items; // (id, label)
  final String value;
  final ValueChanged<String> onChanged;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(12)),
      child: Row(mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min, children: [
        for (final (id, label) in items)
          expanded
              ? Expanded(
                  child: _seg(context, c, id, label),
                )
              : _seg(context, c, id, label),
      ]),
    );
  }

  Widget _seg(BuildContext context, ScheduleColors c, String id, String label) {
    return InkWell(
      onTap: () => onChanged(id),
      borderRadius: BorderRadius.circular(9),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: value == id ? c.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          boxShadow: value == id
              ? [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 6, offset: const Offset(0, 2))]
              : null,
        ),
        child: Text(label, textAlign: TextAlign.center, style: TextStyle(
            fontSize: 12.5, fontWeight: value == id ? FontWeight.w700 : FontWeight.w500,
            color: value == id ? c.primary : c.textSub)),
      ),
    );
  }
}

/// 列表行容器（详情字段行等共用）。
class SqListTileRow extends StatelessWidget {
  const SqListTileRow({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.selected = false,
    this.trailing,
    this.color,
  });
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected;
  final Widget? trailing;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? c.tint : (color ?? c.surface),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? c.primary.withValues(alpha: 0.4) : c.divider.withValues(alpha: 0.6)),
        ),
        child: Row(children: [Expanded(child: child), if (trailing != null) trailing!]),
      ),
    );
  }
}

/// 二次确认对话框。
Future<bool> showSqConfirm(BuildContext context, {
  required String title,
  String? message,
  String confirmLabel = '确认删除',
  bool danger = true,
  String cancelLabel = '取消',
}) async {
  final c = colorsOf(context);
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text)),
      content: message == null
          ? null
          : Text(message, style: TextStyle(fontSize: 13, color: c.textSub, height: 1.6)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(cancelLabel, style: TextStyle(color: c.textSub))),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: FilledButton.styleFrom(backgroundColor: danger ? c.danger : c.primary),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return r == true;
}
