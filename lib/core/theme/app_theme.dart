import 'package:material_ui/material_ui.dart';

/// 与 Ardot 设计稿变量集一一对应的语义色板。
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
  });

  static const clearSkyLight = ScheduleColors(
    bg: Color(0xFFF4F7FB), surface: Color(0xFFFFFFFF), surfaceAlt: Color(0xFFEAF0F8),
    sidebar: Color(0xFFEEF3FA), primary: Color(0xFF2563EB), onPrimary: Color(0xFFFFFFFF),
    text: Color(0xFF17202E), textSub: Color(0xFF64748B), divider: Color(0xFFDCE4EF),
    success: Color(0xFF16806A), warning: Color(0xFFC2790A), danger: Color(0xFFC84343),
    calendarColors: [Color(0xFF2563EB), Color(0xFF16806A), Color(0xFFC2790A), Color(0xFFB45373), Color(0xFF0E7490)],
  );
  static const clearSkyDark = ScheduleColors(
    bg: Color(0xFF111824), surface: Color(0xFF192231), surfaceAlt: Color(0xFF222E40),
    sidebar: Color(0xFF151E2C), primary: Color(0xFF60A5FA), onPrimary: Color(0xFF0E1726),
    text: Color(0xFFE8EEF7), textSub: Color(0xFF94A3B8), divider: Color(0xFF2C3A4E),
    success: Color(0xFF34D399), warning: Color(0xFFFBBF24), danger: Color(0xFFF87171),
    calendarColors: [Color(0xFF60A5FA), Color(0xFF34D399), Color(0xFFFBBF24), Color(0xFFF472B6), Color(0xFF22D3EE)],
  );
  static const warmPaperLight = ScheduleColors(
    bg: Color(0xFFF6F2EA), surface: Color(0xFFFFFDF8), surfaceAlt: Color(0xFFEFE8DC),
    sidebar: Color(0xFFF2ECE1), primary: Color(0xFFB45309), onPrimary: Color(0xFFFFFDF8),
    text: Color(0xFF29241E), textSub: Color(0xFF7A6F60), divider: Color(0xFFE3DACB),
    success: Color(0xFF3F7D58), warning: Color(0xFFC2790A), danger: Color(0xFFB4493A),
    calendarColors: [Color(0xFFB45309), Color(0xFF3F7D58), Color(0xFF9A5B32), Color(0xFF4B6580), Color(0xFF8A4F6B)],
  );
  static const warmPaperDark = ScheduleColors(
    bg: Color(0xFF1E1B17), surface: Color(0xFF28241F), surfaceAlt: Color(0xFF332E27),
    sidebar: Color(0xFF23201B), primary: Color(0xFFF59E0B), onPrimary: Color(0xFF241C0E),
    text: Color(0xFFF3ECE0), textSub: Color(0xFFB6A999), divider: Color(0xFF413A31),
    success: Color(0xFF6DBE8D), warning: Color(0xFFFBBF24), danger: Color(0xFFE07A68),
    calendarColors: [Color(0xFFF59E0B), Color(0xFF6DBE8D), Color(0xFFD9A06B), Color(0xFF7FA6CC), Color(0xFFC98DA6)],
  );
  static const nebulaLight = ScheduleColors(
    bg: Color(0xFFF4F1FA), surface: Color(0xFFFFFFFF), surfaceAlt: Color(0xFFECE6F7),
    sidebar: Color(0xFFF0EBF9), primary: Color(0xFF6D4AC4), onPrimary: Color(0xFFFFFFFF),
    text: Color(0xFF221B34), textSub: Color(0xFF71678A), divider: Color(0xFFDED5EE),
    success: Color(0xFF2E8069), warning: Color(0xFFB97812), danger: Color(0xFFC04E64),
    calendarColors: [Color(0xFF6D4AC4), Color(0xFF2E8069), Color(0xFFB97812), Color(0xFF3B729F), Color(0xFFB8557A)],
  );
  static const nebulaDark = ScheduleColors(
    bg: Color(0xFF171424), surface: Color(0xFF221D33), surfaceAlt: Color(0xFF2C2542),
    sidebar: Color(0xFF1D192C), primary: Color(0xFFA78BFA), onPrimary: Color(0xFF1B1430),
    text: Color(0xFFEFEAFA), textSub: Color(0xFFA69BBC), divider: Color(0xFF3A3253),
    success: Color(0xFF5CC9A7), warning: Color(0xFFF3BA57), danger: Color(0xFFF07A93),
    calendarColors: [Color(0xFFA78BFA), Color(0xFF5CC9A7), Color(0xFFF3BA57), Color(0xFF6EB2E0), Color(0xFFE68EB0)],
  );

  static ScheduleColors forTheme(String id, bool dark) => switch (id) {
        'warm_paper' => dark ? warmPaperDark : warmPaperLight,
        'nebula' => dark ? nebulaDark : nebulaLight,
        _ => dark ? clearSkyDark : clearSkyLight,
      };

  Color calendarColor(String? hex, int index) {
    if (hex != null) {
      final v = int.tryParse(hex.replaceFirst('#', ''), radix: 16);
      if (v != null) return Color(v | 0xFF000000);
    }
    return calendarColors[index % calendarColors.length];
  }

  @override
  ScheduleColors copyWith({
    Color? bg, Color? surface, Color? surfaceAlt, Color? sidebar, Color? primary,
    Color? onPrimary, Color? text, Color? textSub, Color? divider, Color? success,
    Color? warning, Color? danger, List<Color>? calendarColors,
  }) => ScheduleColors(
        bg: bg ?? this.bg, surface: surface ?? this.surface,
        surfaceAlt: surfaceAlt ?? this.surfaceAlt, sidebar: sidebar ?? this.sidebar,
        primary: primary ?? this.primary, onPrimary: onPrimary ?? this.onPrimary,
        text: text ?? this.text, textSub: textSub ?? this.textSub,
        divider: divider ?? this.divider, success: success ?? this.success,
        warning: warning ?? this.warning, danger: danger ?? this.danger,
        calendarColors: calendarColors ?? this.calendarColors,
      );

  @override
  ScheduleColors lerp(ScheduleColors? other, double t) {
    if (other == null) return this;
    return ScheduleColors(
      bg: Color.lerp(bg, other.bg, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceAlt: Color.lerp(surfaceAlt, other.surfaceAlt, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      primary: Color.lerp(primary, other.primary, t)!,
      onPrimary: Color.lerp(onPrimary, other.onPrimary, t)!,
      text: Color.lerp(text, other.text, t)!,
      textSub: Color.lerp(textSub, other.textSub, t)!,
      divider: Color.lerp(divider, other.divider, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      calendarColors: List.generate(calendarColors.length,
          (i) => Color.lerp(calendarColors[i], other.calendarColors[i], t)!),
    );
  }
}

class AppTheme {
  static const themes = [
    ('clear_sky', '澄空', '清爽现代'),
    ('warm_paper', '暖纸', '沉静纸感'),
    ('nebula', '星屿', '柔和灵动'),
  ];

  static ThemeData build(String themeId, ThemeMode mode, {bool darkOverride = false}) {
    final dark = darkOverride || mode == ThemeMode.dark;
    final c = ScheduleColors.forTheme(themeId, dark);
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme(
        brightness: dark ? Brightness.dark : Brightness.light,
        primary: c.primary,
        onPrimary: c.onPrimary,
        secondary: c.surfaceAlt,
        onSecondary: c.text,
        surface: c.surface,
        onSurface: c.text,
        error: c.danger,
        onError: c.onPrimary,
      ),
      scaffoldBackgroundColor: c.bg,
      dividerTheme: DividerThemeData(color: c.divider, space: 1, thickness: 1),
      cardTheme: CardThemeData(
        color: c.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: c.divider, width: 1)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: c.primary, foregroundColor: c.onPrimary,
          minimumSize: const Size(88, 40), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surfaceAlt,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: c.primary, width: 1.5)),
      ),
      visualDensity: VisualDensity.compact,
    );
    return base.copyWith(extensions: [c]);
  }
}

ScheduleColors colorsOf(BuildContext context) =>
    Theme.of(context).extension<ScheduleColors>() ?? ScheduleColors.clearSkyLight;
