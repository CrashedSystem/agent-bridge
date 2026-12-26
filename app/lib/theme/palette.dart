import 'package:material_ui/material_ui.dart';

/// Hand-crafted Mist Glass palette inspired by dsh-Go's MIT-licensed theme system:
/// - Light: Morning Mist vertical gradient (#EBF1FE -> #F6F7FC), ink #1E232E
/// - Dark: Deep Ocean Slate (#1D222C -> #1B1C23), fog-white #E6E9F0 (never harsh pure black)
enum AccentPreset {
  mistBlue('Mist Blue', Color(0xFF3B6EF5), Color(0xFF7FA6FF)),
  emerald('Emerald', Color(0xFF15805B), Color(0xFF52D1A0)),
  violet('Violet', Color(0xFF6D4CE6), Color(0xFFA78BFA)),
  amber('Amber', Color(0xFFB4690E), Color(0xFFF3B45C)),
  graphite('Graphite', Color(0xFF333B4A), Color(0xFFD2D8E4));

  const AccentPreset(this.label, this.lightPrimary, this.darkPrimary);
  final String label;
  final Color lightPrimary;
  final Color darkPrimary;
}

abstract final class MistPalette {
  // Light — Morning Mist
  static const lightTop = Color(0xFFEBF1FE);
  static const lightBottom = Color(0xFFF6F7FC);
  static const lightSurface = Color(0xFFF6F9FE);
  static const lightCard = Color(0xD9FFFFFF);
  static const lightCardSolid = Color(0xFFFBFCFF);
  static const lightContainer = Color(0xFFEEF1F9);
  static const lightInk = Color(0xFF1E232E);
  static const lightMuted = Color(0xFF525A6B);
  static const lightFaint = Color(0xFF707889);
  static const lightHairline = Color(0xFFD8DFEC);

  // Dark — Deep Ocean Slate
  static const darkTop = Color(0xFF1D222C);
  static const darkBottom = Color(0xFF171920);
  static const darkSurface = Color(0xFF1F242E);
  static const darkCard = Color(0xCC252B36);
  static const darkCardSolid = Color(0xFF252B36);
  static const darkContainer = Color(0xFF2A303D);
  static const darkInk = Color(0xFFE6E9F0);
  static const darkMuted = Color(0xFFB2B8C4);
  static const darkFaint = Color(0xFF838A98);
  static const darkHairline = Color(0xFF343B49);

  // Semantic colors
  static const okLight = Color(0xFF13865B);
  static const okDark = Color(0xFF4ADEA0);
  static const warnLight = Color(0xFFB4690E);
  static const warnDark = Color(0xFFF5B75B);
  static const errLight = Color(0xFFC93B4B);
  static const errDark = Color(0xFFFF7A88);
}
