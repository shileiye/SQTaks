import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:qr/qr.dart';
import 'package:zxing2/qrcode.dart';

/// 生成二维码模块矩阵（true=黑模块），用于界面绘制。
List<List<bool>> buildQrModules(String data, {int errorCorrectLevel = QrErrorCorrectLevel.M}) {
  final code = QrCode.fromData(data: data, errorCorrectLevel: errorCorrectLevel);
  final image = QrImage(code);
  final n = image.moduleCount;
  return [
    for (var r = 0; r < n; r++) [for (var c = 0; c < n; c++) image.isDark(r, c)],
  ];
}

/// 生成带白边与黑色模块的二维码 PNG 字节（可直接保存或用于解码校验）。
Uint8List renderQrPng(String data, {int moduleSize = 8, int quietModules = 4}) {
  final modules = buildQrModules(data);
  final n = modules.length;
  final side = (n + quietModules * 2) * moduleSize;
  final out = img.Image(width: side, height: side);
  img.fill(out, color: img.ColorRgb8(255, 255, 255));
  final black = img.ColorRgb8(0, 0, 0);
  for (var r = 0; r < n; r++) {
    for (var c = 0; c < n; c++) {
      if (!modules[r][c]) continue;
      final x = (c + quietModules) * moduleSize;
      final y = (r + quietModules) * moduleSize;
      img.fillRect(out,
          x1: x, y1: y, x2: x + moduleSize - 1, y2: y + moduleSize - 1, color: black);
    }
  }
  return img.encodePng(out);
}

/// 从图片字节（PNG/JPG/WEBP 等）识别二维码内容；失败抛出 [FormatException]。
String decodeQrImageBytes(Uint8List bytes) {
  img.Image? image;
  try {
    image = img.decodeImage(bytes);
  } catch (_) {
    image = null;
  }
  if (image == null) throw const FormatException('无法解析图片文件');
  final w = image.width;
  final h = image.height;
  if (w <= 0 || h <= 0) throw const FormatException('图片尺寸无效');
  final pixels = Int32List(w * h);
  var i = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final p = image.getPixel(x, y);
      final r = p.r.toInt().clamp(0, 255);
      final g = p.g.toInt().clamp(0, 255);
      final b = p.b.toInt().clamp(0, 255);
      pixels[i++] = (r << 16) | (g << 8) | b;
    }
  }
  final reader = QRCodeReader();
  for (var pass = 0; pass < 4; pass++) {
    final source = RGBLuminanceSource(w, h, pixels);
    final luminance = pass.isOdd ? InvertedLuminanceSource(source) : source;
    final BinaryBitmap bitmap = pass < 2
        ? BinaryBitmap(HybridBinarizer(luminance))
        : BinaryBitmap(GlobalHistogramBinarizer(luminance));
    try {
      final result = reader.decode(bitmap);
      if (result.text.isNotEmpty) return result.text;
    } catch (_) {
      // 尝试下一种二值化/反色方案
    }
  }
  throw const FormatException('未在图片中识别到二维码');
}
