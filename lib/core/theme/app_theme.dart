import 'package:material_ui/material_ui.dart';

import 'oklch.dart';

/// v0.4.0 青绿山居设计 Token：与设计稿变量一一对应。
/// 全部颜色由单一种子色（HEX）经 OKLCH 派生，明暗两套共享同一算法。
@immutable
class ScheduleColors extends ThemeExtension<ScheduleColors> {
  final Color bg;
  final Color surface;
  final Color surfaceAlt;
  final Color sidebar;
  final Color primary;
  final Color onPrimary;
  final Color text;
  final Color textSub;
  final Color divider;
  final Color success;
  final Color warning;
  final Color danger;
  final List<Color> calendarColors;
  /// v0.4.0 补充 token
  final Color line;
  final Color tint;
  final Color primarySoft;
  final Color primaryInk;
  final Color gold;
  final Color surfaceDeep;
  final Color textFaint;

  const ScheduleColors({
    required this.bg,
    required this.surface,
    required this.surfaceAlt,
    required this.sidebar,
    required this.primary,
    required this.onPrimary,
    required this.text,
    required this.textSub,
    required this.divider,
    required this.success,
    required this.warning,
    required this.danger,
    required this.calendarColors,
    required this.line,
    required this.tint,
    required this.primarySoft,
    required this.primaryInk,
    required this.gold,
    required this.surfaceDeep,
    required this.textFaint,
  });

  /// 由种子色派生整套 token（设计规范 §2 算法的 Dart 实现）。
  factory ScheduleColors.fromSeed(String seedHex, {required bool dark}) {
    final seed = hexToOklch(seedHex);
    final h = seed[1] < 0.015 ? 168.0 : seed[2]; // 无彩色种子回落到默认青绿
    final c = seed[1].clamp(0.02, 0.145).toDouble();
    double mixC(double base) => (c * base).clamp(0.002, 0.05);

    Color surfaceTone(double l, double ch) => oklchColor(l, mixC(ch), h);

    if (!dark) {
      final bg = surfaceTone(0.963, 0.55);
      final surface = surfaceTone(0.995, 0.30);
      final surfaceAlt = surfaceTone(0.940, 0.60);
      final sidebar = surfaceTone(0.955, 0.50);
      final surfaceDeep = surfaceTone(0.905, 0.70);
      final line = surfaceTone(0.888, 0.75);
      final divider = surfaceTone(0.912, 0.60);
      final ink = oklchColor(0.225, 0.020, h);
      final ink2 = oklchColor(0.430, 0.020, h);
      final ink3 = oklchColor(0.585, 0.018, h);
      // 主色：贴种子亮度区间，并保证在 surface 上 ≥3.2:1
      final pc = ensureContrast(seed[0].clamp(0.42, 0.56).toDouble(), c, h, surface, 3.2);
      final primary = oklchColor(pc[0], pc[1], h);
      final onPrimary = readableOn(primary, const Color(0xFFFFFFFF));
      final soft = oklchColor(0.905, (c * 0.52).clamp(0.008, 0.045), h);
      final softInk = ensureContrast(0.34, c, h, soft, 4.5);
      final primaryInk = oklchColor(softInk[0], softInk[1], h);
      final calL = [0.52, 0.50, 0.55, 0.50, 0.53];
      final calC = [c, c * 0.9, c * 0.85, c * 0.95, c * 0.9];
      final calHues = [h, h + 128, h + 64, h + 300, h + 200];
      Color cal(int i) {
        final hh = ((calHues[i] % 360) + 360) % 360;
        final r = ensureContrast(calL[i], calC[i].clamp(0.02, 0.13).toDouble(), hh, surface, 2.2);
        return oklchColor(r[0], r[1], hh);
      }

      final cals = [cal(0), cal(1), cal(2), cal(3), cal(4)];
      Color semantic(double l, double ch, double hh, double target) {
        final r = ensureContrast(l, ch, hh, surface, target);
        return oklchColor(r[0], r[1], hh);
      }

      return ScheduleColors(
        bg: bg,
        surface: surface,
        surfaceAlt: surfaceAlt,
        sidebar: sidebar,
        primary: primary,
        onPrimary: onPrimary,
        text: ink,
        textSub: ink2,
        textFaint: ink3,
        divider: divider,
        success: semantic(0.50, 0.10, 160, 2.6),
        warning: semantic(0.55, 0.10, 78, 2.6),
        danger: semantic(0.52, 0.13, 28, 2.6),
        gold: semantic(0.55, 0.10, 96, 2.4),
        calendarColors: cals,
        line: line,
        tint: primary.withValues(alpha: 0.10),
        primarySoft: soft,
        primaryInk: primaryInk,
        surfaceDeep: surfaceDeep,
      );
    }

    // 暗色
    final bg = surfaceTone(0.185, 0.60);
    final surface = surfaceTone(0.225, 0.55);
    final surfaceAlt = surfaceTone(0.268, 0.55);
    final sidebar = surfaceTone(0.205, 0.55);
    final surfaceDeep = surfaceTone(0.305, 0.50);
    final line = surfaceTone(0.315, 0.55);
    final divider = surfaceTone(0.298, 0.50);
    final ink = oklchColor(0.925, 0.012, h);
    final ink2 = oklchColor(0.720, 0.012, h);
    final ink3 = oklchColor(0.590, 0.010, h);
    final pc = ensureContrast(0.70, (c * 0.85).clamp(0.03, 0.12).toDouble(), h, surface, 3.0,
        lighten: true);
    final primary = oklchColor(pc[0], pc[1], h);
    final onPrimary = readableOn(primary, const Color(0xFF10201C));
    final soft = oklchColor(0.305, (c * 0.5).clamp(0.01, 0.05), h);
    final calHues = [h, h + 128, h + 64, h + 300, h + 200];
    Color cal(int i) {
      final hh = ((calHues[i] % 360) + 360) % 360;
      final r = ensureContrast(0.74, 0.09, hh, surface, 2.2, lighten: true);
      return oklchColor(r[0], r[1], hh);
    }

    Color semantic(double l, double ch, double hh) {
      final r = ensureContrast(l, ch, hh, surface, 2.6, lighten: true);
      return oklchColor(r[0], r[1], hh);
    }

    return ScheduleColors(
      bg: bg,
      surface: surface,
      surfaceAlt: surfaceAlt,
      sidebar: sidebar,
      primary: primary,
      onPrimary: onPrimary,
      text: ink,
      textSub: ink2,
      textFaint: ink3,
      divider: divider,
      success: semantic(0.74, 0.09, 160),
      warning: semantic(0.78, 0.09, 82),
      danger: semantic(0.72, 0.11, 26),
      gold: semantic(0.78, 0.09, 96),
      calendarColors: [cal(0), cal(1), cal(2), cal(3), cal(4)],
      line: line,
      tint: primary.withValues(alpha: 0.16),
      primarySoft: soft,
      primaryInk: oklchColor(0.88, 0.02, h),
      surfaceDeep: surfaceDeep,
    );
  }

  Color calendarColor(String? hex, int index) {
    if (hex != null && hex.isNotEmpty) {
      final v = int.tryParse(hex.replaceFirst('#', ''), radix: 16);
      if (v != null) return Color(v | 0xFF000000);
    }
    return calendarColors[index % calendarColors.length];
  }

  static ScheduleColors ofSeed(String seed, bool dark) =>
      ScheduleColors.fromSeed(seed, dark: dark);

  /// 旧主题 ID（v0.3.x theme_id）→ 种子色迁移映射。
  static String legacySeed(String themeId) => switch (themeId) {
        'warm_paper' => '#B5432F',
        'nebula' => '#3D5A80',
        _ => '#2E7D6B',
      };

  @override
  ScheduleColors copyWith({
    Color? bg, Color? surface, Color? surfaceAlt, Color? sidebar, Color? primary,
    Color? onPrimary, Color? text, Color? textSub, Color? divider, Color? success,
    Color? warning, Color? danger, List<Color>? calendarColors, Color? line,
    Color? tint, Color? primarySoft, Color? primaryInk, Color? gold,
    Color? surfaceDeep, Color? textFaint,
  }) => ScheduleColors(
        bg: bg ?? this.bg, surface: surface ?? this.surface,
        surfaceAlt: surfaceAlt ?? this.surfaceAlt, sidebar: sidebar ?? this.sidebar,
        primary: primary ?? this.primary, onPrimary: onPrimary ?? this.onPrimary,
        text: text ?? this.text, textSub: textSub ?? this.textSub,
        textFaint: textFaint ?? this.textFaint,
        divider: divider ?? this.divider, success: success ?? this.success,
        warning: warning ?? this.warning, danger: danger ?? this.danger,
        calendarColors: calendarColors ?? this.calendarColors,
        line: line ?? this.line, tint: tint ?? this.tint,
        primarySoft: primarySoft ?? this.primarySoft,
        primaryInk: primaryInk ?? this.primaryInk, gold: gold ?? this.gold,
        surfaceDeep: surfaceDeep ?? this.surfaceDeep,
      );

  @override
  ScheduleColors lerp(ScheduleColors? other, double t) {
    if (other == null) return this;
    Color f(Color a, Color b) => Color.lerp(a, b, t)!;
    return ScheduleColors(
      bg: f(bg, other.bg), surface: f(surface, other.surface),
      surfaceAlt: f(surfaceAlt, other.surfaceAlt), sidebar: f(sidebar, other.sidebar),
      primary: f(primary, other.primary), onPrimary: f(onPrimary, other.onPrimary),
      text: f(text, other.text), textSub: f(textSub, other.textSub),
      textFaint: f(textFaint, other.textFaint),
      divider: f(divider, other.divider), success: f(success, other.success),
      warning: f(warning, other.warning), danger: f(danger, other.danger),
      calendarColors: List.generate(calendarColors.length,
          (i) => f(calendarColors[i], other.calendarColors[i])),
      line: f(line, other.line), tint: f(tint, other.tint),
      primarySoft: f(primarySoft, other.primarySoft),
      primaryInk: f(primaryInk, other.primaryInk), gold: f(gold, other.gold),
      surfaceDeep: f(surfaceDeep, other.surfaceDeep),
    );
  }
}

/// 中式美学预设种子色（设置 › 外观与主题）。
const kThemePresets = <(String, String, String)>[
  ('shilv', '石绿 · 青绿山居', '#2E7D6B'),
  ('tianqing', '天青 · 疏影', '#4F8F8C'),
  ('zhusha', '朱砂 · 笺谱', '#B5432F'),
  ('dailan', '黛蓝 · 远山', '#3D5A80'),
  ('zhejin', '赭金 · 秋实', '#B8862D'),
  ('zitang', '紫棠 · 暮霭', '#6E4E96'),
];

class AppTheme {
  /// 兼容旧调用：传入 `#RRGGBB` 视为种子色，否则按旧 theme_id 迁移。
  static ThemeData build(String themeIdOrSeed, ThemeMode mode, {bool darkOverride = false}) {
    final dark = darkOverride || mode == ThemeMode.dark;
    final seed = themeIdOrSeed.startsWith('#')
        ? themeIdOrSeed
        : ScheduleColors.legacySeed(themeIdOrSeed);
    return buildSeed(seed, dark);
  }

  static ThemeData buildSeed(String seed, bool dark) {
    final c = ScheduleColors.fromSeed(seed, dark: dark);
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme(
        brightness: dark ? Brightness.dark : Brightness.light,
        primary: c.primary,
        onPrimary: c.onPrimary,
        secondary: c.primarySoft,
        onSecondary: c.primaryInk,
        surface: c.surface,
        onSurface: c.text,
        error: c.danger,
        onError: c.onPrimary,
        surfaceContainerHighest: c.surfaceAlt,
        outline: c.line,
      ),
      scaffoldBackgroundColor: c.bg,
      dividerTheme: DividerThemeData(color: c.divider, space: 1, thickness: 1),
      cardTheme: CardThemeData(
        color: c.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: c.divider.withValues(alpha: 0.7), width: 1)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: c.primary,
          foregroundColor: c.onPrimary,
          minimumSize: const Size(88, 40),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: c.text,
          side: BorderSide(color: c.line),
          minimumSize: const Size(88, 40),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: c.primary),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surfaceAlt,
        hintStyle: TextStyle(color: c.textFaint, fontSize: 13),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: c.primary, width: 1.5)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? c.onPrimary : c.surface),
        trackColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? c.primary : c.surfaceDeep),
        trackOutlineColor: WidgetStatePropertyAll(c.divider),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? c.primary : Colors.transparent),
        side: BorderSide(color: c.line, width: 1.6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? c.primary : c.textFaint),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: dark ? c.surfaceAlt : c.text,
        contentTextStyle: TextStyle(
            color: dark ? c.text : c.bg, fontSize: 13, fontWeight: FontWeight.w500),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      splashFactory: InkSparkle.splashFactory,
      visualDensity: VisualDensity.compact,
      fontFamilyFallback: const ['Noto Sans SC', 'Microsoft YaHei UI', 'PingFang SC'],
    );
    return base.copyWith(
      extensions: [c],
      textTheme: base.textTheme.copyWith(
        headlineSmall: TextStyle(
            fontSize: 24, fontWeight: FontWeight.w700, color: c.text, letterSpacing: 0.2),
        titleLarge: TextStyle(
            fontSize: 17, fontWeight: FontWeight.w700, color: c.text, letterSpacing: 0.2),
        titleMedium: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: c.text),
        bodyMedium: TextStyle(fontSize: 14, color: c.text),
        bodySmall: TextStyle(fontSize: 12, color: c.textSub),
      ),
    );
  }
}

ScheduleColors colorsOf(BuildContext context) =>
    Theme.of(context).extension<ScheduleColors>() ?? ScheduleColors.fromSeed('#2E7D6B', dark: false);

/// 山形 Logo（设计稿 brandMark）：三重山脊 + 圆点日。
class MountainMark extends StatelessWidget {
  final double size;
  final Color? color;
  const MountainMark({super.key, this.size = 34, this.color});

  @override
  Widget build(BuildContext context) {
    final c = color ?? colorsOf(context).primary;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _MountainPainter(c)),
    );
  }
}

class _MountainPainter extends CustomPainter {
  final Color c;
  _MountainPainter(this.c);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.075
      ..strokeCap = StrokeCap.round
      ..color = c;
    Path pathOf(List<double> pts) {
      final p = Path()..moveTo(pts[0] * s, pts[1] * s);
      for (var i = 2; i < pts.length; i += 2) {
        p.lineTo(pts[i] * s, pts[i + 1] * s);
      }
      return p;
    }

    canvas.drawPath(pathOf([0.06, 0.80, 0.34, 0.36, 0.55, 0.66, 0.68, 0.48, 0.94, 0.80]), stroke);
    canvas.drawCircle(Offset(0.70 * s, 0.20 * s), s * 0.075, Paint()..color = c);
  }

  @override
  bool shouldRepaint(covariant _MountainPainter old) => old.c != c;
}
