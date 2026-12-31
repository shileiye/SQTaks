/// v0.4.0 单一种子色主题引擎的色彩数学基础：OKLab / OKLCH ↔ sRGB 与 WCAG 对比度。
///
/// 设计规范（v0.6 §2）：应用只保存一个种子色（HEX），全部语义 token
/// 由 OKLCH 空间推导，明暗两套共享同一算法；任意种子都做对比度兜底。
library;

import 'dart:math' as math;
import 'dart:ui';

/// OKLab → 线性 sRGB。
List<double> oklabToLinearSrgb(double L, double a, double b) {
  final l_ = L + 0.3963377774 * a + 0.2158037573 * b;
  final m_ = L - 0.1055613458 * a - 0.0638541728 * b;
  final s_ = L - 0.0894841775 * a - 1.2914855480 * b;
  final l = l_ * l_ * l_;
  final m = m_ * m_ * m_;
  final s = s_ * s_ * s_;
  return [
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
  ];
}

/// 线性 sRGB → OKLab。
List<double> linearSrgbToOklab(double r, double g, double b) {
  final l = math.pow(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b, 1 / 3).toDouble();
  final m = math.pow(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b, 1 / 3).toDouble();
  final s = math.pow(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b, 1 / 3).toDouble();
  return [
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
  ];
}

double _srgbToLinear(double c) =>
    c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

double _linearToSrgb(double c) => c <= 0.0031308
    ? c * 12.92
    : 1.055 * math.pow(c, 1 / 2.4).toDouble() - 0.055;

int _clamp8(double v) => (v * 255).round().clamp(0, 255);

/// OKLCH(L 0..1, C, H 度) → 不透明 Color。
Color oklchColor(double l, double c, double h) {
  final hr = h * math.pi / 180;
  final lab = oklabToLinearSrgb(l, c * math.cos(hr), c * math.sin(hr));
  return Color.fromARGB(255, _clamp8(_linearToSrgb(lab[0])),
      _clamp8(_linearToSrgb(lab[1])), _clamp8(_linearToSrgb(lab[2])));
}

/// HEX（#RRGGBB）→ OKLCH [L, C, H]。
List<double> hexToOklch(String hex) {
  final v = int.tryParse(hex.replaceFirst('#', ''), radix: 16) ?? 0x2E7D6B;
  final r = _srgbToLinear(((v >> 16) & 0xFF) / 255);
  final g = _srgbToLinear(((v >> 8) & 0xFF) / 255);
  final b = _srgbToLinear((v & 0xFF) / 255);
  final lab = linearSrgbToOklab(r, g, b);
  final c = math.sqrt(lab[1] * lab[1] + lab[2] * lab[2]);
  var h = math.atan2(lab[2], lab[1]) * 180 / math.pi;
  if (h < 0) h += 360;
  return [lab[0], c, h];
}

/// WCAG 相对亮度（输入为 sRGB 0..1）。
double relativeLuminance(double r, double g, double b) =>
    0.2126 * _srgbToLinear(r) + 0.7152 * _srgbToLinear(g) + 0.0722 * _srgbToLinear(b);

double colorLuminance(Color c) =>
    relativeLuminance(c.r, c.g, c.b);

/// WCAG 对比度（1..21）。
double contrastRatio(Color a, Color b) {
  final la = colorLuminance(a);
  final lb = colorLuminance(b);
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

/// 在同一色相 / 目标亮度下迭代提升 C，直到与 [against] 达到 [target] 对比度；
/// 达不到时压暗/提亮 L 兜底。返回 (L, C)。
List<double> ensureContrast(double l, double c, double h, Color against, double target,
    {bool lighten = false}) {
  var cl = l, cc = c;
  for (var i = 0; i < 24; i++) {
    final col = oklchColor(cl, cc, h);
    if (contrastRatio(col, against) >= target) return [cl, cc];
    // 先增饱和度（保色相），到极限后沿亮度推进
    if (cc < 0.16) {
      cc += 0.008;
    } else {
      cl += lighten ? 0.006 : -0.006;
    }
    cl = cl.clamp(0.06, 0.985);
  }
  return [cl, cc];
}

/// 与 [against] 保证对比度后返回文字用色（黑或白中对比更高者）。
Color readableOn(Color bg, Color fallback) =>
    contrastRatio(fallback, bg) >= 4.5 ? fallback : (colorLuminance(bg) > 0.35 ? const Color(0xFF10201C) : const Color(0xFFF6FBF8));
