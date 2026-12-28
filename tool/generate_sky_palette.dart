import 'dart:io';
import 'dart:math' as math;

/// 在项目根目录执行 dart tool/generate_sky_palette.dart。
/// 只在调整配色时换算，应用和测试直接使用生成的 const Color。
const outputPath = 'lib/ui/core/theme/sky_scale.g.dart';

// A4 晴空蓝。两端收淡，中间保留色度，蓝灰只降低色度。
const _hue = 253.7 * math.pi / 180;
const _muted = 0.48;

void main() => File(outputPath).writeAsStringSync(generateSkyScale());

String generateSkyScale() {
  final source = StringBuffer()
    ..writeln('// 由 tool/generate_sky_palette.dart 生成，请修改生成规则后重新生成。')
    ..writeln("part of 'gt_tokens.dart';")
    ..writeln()
    ..writeln('/// 名称中的数字为 OKLCH 明度百分比。')
    ..writeln('abstract final class _Sky {');
  for (var level = 26; level <= 96; level += 5) {
    // 明度 56% 时达到峰值，上下对称。
    final chroma =
        0.10 * math.pow(math.sin(math.pi * (100 - level) / 88), 1.15);
    void writeColor(String name, double scale) {
      final rgb = _toSrgb(level / 100, chroma * scale);
      source.writeln('  static const $name$level = Color(0xff$rgb);');
    }

    writeColor('blue', 1);
    // 蓝灰与主色使用相同的明度序列，只输出界面实际使用的档位。
    if (const {26, 36, 46, 51, 71, 76, 81, 86}.contains(level)) {
      writeColor('muted', _muted);
    }
  }
  return (source..writeln('}')).toString();
}

// OKLCH → OKLab → 线性 sRGB → 8 位 sRGB，矩阵见 CSS Color 4 附录。
// 所选范围全部落在 sRGB 内。改曲线时若越界，直接指出问题，避免裁剪后相邻色阶失真。
String _toSrgb(double lightness, double chroma) {
  final a = chroma * math.cos(_hue);
  final b = chroma * math.sin(_hue);
  double cube(double x) => x * x * x;
  final l = cube(lightness + 0.3963377774 * a + 0.2158037573 * b);
  final m = cube(lightness - 0.1055613458 * a - 0.0638541728 * b);
  final s = cube(lightness - 0.0894841775 * a - 1.2914855480 * b);

  String channel(double linear) {
    if (linear < 0 || linear > 1) {
      throw StateError('明度 $lightness、色度 $chroma 超出 sRGB 范围');
    }
    final srgb = linear <= 0.0031308
        ? 12.92 * linear
        : 1.055 * math.pow(linear, 1 / 2.4) - 0.055;
    return (srgb * 255).round().toRadixString(16).padLeft(2, '0');
  }

  return channel(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s) +
      channel(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s) +
      channel(-0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s);
}
