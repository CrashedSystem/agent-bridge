import 'package:material_ui/material_ui.dart';

/// Hand-crafted Mist Glass palette modeled directly on dsh-Go's MIT-licensed
/// OKLCH-tuned theme system:
/// - Light: Morning Mist (#EBF1FE -> #F6F7FC) + dual ambient light orbs
/// - Dark: Deep Ocean Slate (#1D222C -> #1B1C23) + fog-white ink (#E6E9F0)
enum AccentPreset {
  mistBlue(
    label: '안개 블루',
    lightPrimary: Color(0xFF4B67B4),
    darkPrimary: Color(0xFF97B1F0),
    onDarkPrimary: Color(0xFF121C34),
    lightBubble: Color(0xFFD9E4FD),
    darkBubble: Color(0xFF293144),
    lightGlow: Color(0xFFABC3FC),
    darkGlow: Color(0xFF51679D),
    lightHaze: Color(0xFFD5CBEB),
    darkHaze: Color(0xFF514765),
  ),
  daiqing(
    label: '대청',
    lightPrimary: Color(0xFF236185),
    darkPrimary: Color(0xFF8CB9D7),
    onDarkPrimary: Color(0xFF0D1F2B),
    lightBubble: Color(0xFFD6E7F3),
    darkBubble: Color(0xFF25323D),
    lightGlow: Color(0xFFA2CAE5),
    darkGlow: Color(0xFF426A85),
    lightHaze: Color(0xFFC9D9F2),
    darkHaze: Color(0xFF3F4C69),
  ),
  violet(
    label: '황혼 바이올렛',
    lightPrimary: Color(0xFF6B578F),
    darkPrimary: Color(0xFFBEAEDE),
    onDarkPrimary: Color(0xFF231A34),
    lightBubble: Color(0xFFE7DFFA),
    darkBubble: Color(0xFF322C42),
    lightGlow: Color(0xFFCBBBF0),
    darkGlow: Color(0xFF5F4D82),
    lightHaze: Color(0xFFD3DCF7),
    darkHaze: Color(0xFF444D6B),
  ),
  amber(
    label: '호박 앰버',
    lightPrimary: Color(0xFF9A5C18),
    darkPrimary: Color(0xFFE3B16E),
    onDarkPrimary: Color(0xFF2B1A08),
    lightBubble: Color(0xFFF6E6D1),
    darkBubble: Color(0xFF3A3127),
    lightGlow: Color(0xFFF0CFA0),
    darkGlow: Color(0xFF7A562B),
    lightHaze: Color(0xFFE9D8EB),
    darkHaze: Color(0xFF524354),
  ),
  graphite(
    label: '그래파이트',
    lightPrimary: Color(0xFF3E4654),
    darkPrimary: Color(0xFFCBD2DE),
    onDarkPrimary: Color(0xFF161A22),
    lightBubble: Color(0xFFE1E5EE),
    darkBubble: Color(0xFF2D323D),
    lightGlow: Color(0xFFC5CDDC),
    darkGlow: Color(0xFF555E6F),
    lightHaze: Color(0xFFD7DCE8),
    darkHaze: Color(0xFF454B59),
  );

  const AccentPreset({
    required this.label,
    required this.lightPrimary,
    required this.darkPrimary,
    required this.onDarkPrimary,
    required this.lightBubble,
    required this.darkBubble,
    required this.lightGlow,
    required this.darkGlow,
    required this.lightHaze,
    required this.darkHaze,
  });

  final String label;
  final Color lightPrimary;
  final Color darkPrimary;
  final Color onDarkPrimary;
  final Color lightBubble;
  final Color darkBubble;
  final Color lightGlow;
  final Color darkGlow;
  final Color lightHaze;
  final Color darkHaze;
}

abstract final class MistPalette {
  // Light — Morning Mist
  static const lightTop = Color(0xFFEBF1FE);
  static const lightBottom = Color(0xFFF6F7FC);
  static const lightMid = Color(0xFFF0F4FD);
  static const lightSurface = Color(0xFFF6F9FE);
  static const lightLowest = Color(0xFFFBFCFF);
  static const lightContainer = Color(0xFFEEF1F9);
  static const lightInk = Color(0xFF1E232E);
  static const lightMuted = Color(0xFF4F5562);
  static const lightFaint = Color(0xFF646974);
  static const lightHairline = Color(0xFFDCE0E8);
  static const lightShadowInk = Color(0xFF0B152D);

  // Dark — Deep Ocean Slate (never harsh pure black)
  static const darkTop = Color(0xFF1D222C);
  static const darkBottom = Color(0xFF1B1C23);
  static const darkMid = Color(0xFF1C1F28);
  static const darkSurface = Color(0xFF232730);
  static const darkSmoke = Color(0xFF2C323E);
  static const darkSheet = Color(0xFF222731);
  static const darkContainer = Color(0xFF272C36);
  static const darkInk = Color(0xFFE6E9F0);
  static const darkMuted = Color(0xFFB6BBC5);
  static const darkFaint = Color(0xFF9A9EA9);
  static const darkHairline = Color(0xFF343841);

  // Semantic colors (calm, low-saturation dsh-Go tones)
  static const okLight = Color(0xFF1B7F62);
  static const okDark = Color(0xFF5DD3A8);
  static const warnLight = Color(0xFFA86416);
  static const warnDark = Color(0xFFE8B468);
  static const errLight = Color(0xFFA54743);
  static const errDark = Color(0xFFE69089);
  static const duskLight = Color(0xFF6B578F);
  static const duskDark = Color(0xFFBEAEDE);
  static const infoLight = Color(0xFF3B66B8);
  static const infoDark = Color(0xFF90AEF2);
}
