import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'palette.dart';

class MistThemeExt extends ThemeExtension<MistThemeExt> {
  const MistThemeExt({
    required this.bgTop,
    required this.bgBottom,
    required this.glassFill,
    required this.cardFill,
    required this.codeFill,
    required this.hairline,
    required this.muted,
    required this.faint,
    required this.ok,
    required this.warn,
    required this.err,
    required this.glassBlur,
  });

  final Color bgTop;
  final Color bgBottom;
  final Color glassFill;
  final Color cardFill;
  final Color codeFill;
  final Color hairline;
  final Color muted;
  final Color faint;
  final Color ok;
  final Color warn;
  final Color err;
  final bool glassBlur;

  static MistThemeExt of(BuildContext context) =>
      Theme.of(context).extension<MistThemeExt>()!;

  @override
  MistThemeExt copyWith({bool? glassBlur}) => MistThemeExt(
        bgTop: bgTop,
        bgBottom: bgBottom,
        glassFill: glassFill,
        cardFill: cardFill,
        codeFill: codeFill,
        hairline: hairline,
        muted: muted,
        faint: faint,
        ok: ok,
        warn: warn,
        err: err,
        glassBlur: glassBlur ?? this.glassBlur,
      );

  @override
  MistThemeExt lerp(MistThemeExt? other, double t) {
    if (other == null) return this;
    return MistThemeExt(
      bgTop: Color.lerp(bgTop, other.bgTop, t)!,
      bgBottom: Color.lerp(bgBottom, other.bgBottom, t)!,
      glassFill: Color.lerp(glassFill, other.glassFill, t)!,
      cardFill: Color.lerp(cardFill, other.cardFill, t)!,
      codeFill: Color.lerp(codeFill, other.codeFill, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      faint: Color.lerp(faint, other.faint, t)!,
      ok: Color.lerp(ok, other.ok, t)!,
      warn: Color.lerp(warn, other.warn, t)!,
      err: Color.lerp(err, other.err, t)!,
      glassBlur: t < 0.5 ? glassBlur : other.glassBlur,
    );
  }
}

SystemUiOverlayStyle mistSystemOverlay(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    statusBarBrightness: dark ? Brightness.dark : Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    systemNavigationBarContrastEnforced: false,
    systemStatusBarContrastEnforced: false,
  );
}

ThemeData buildMistTheme({
  required Brightness brightness,
  required AccentPreset accent,
  required bool glassBlur,
}) {
  final dark = brightness == Brightness.dark;
  final primary = dark ? accent.darkPrimary : accent.lightPrimary;
  final onPrimary = dark && accent == AccentPreset.graphite
      ? MistPalette.darkTop
      : dark
          ? const Color(0xFF0E1420)
          : Colors.white;

  final hairline = dark ? MistPalette.darkHairline : MistPalette.lightHairline;
  final surface = dark ? MistPalette.darkSurface : MistPalette.lightSurface;
  final onSurface = dark ? MistPalette.darkInk : MistPalette.lightInk;

  final scheme = ColorScheme(
    brightness: brightness,
    primary: primary,
    onPrimary: onPrimary,
    secondary: primary.withValues(alpha: 0.85),
    onSecondary: onPrimary,
    error: dark ? MistPalette.errDark : MistPalette.errLight,
    onError: Colors.white,
    surface: surface,
    onSurface: onSurface,
    surfaceContainerHighest: dark ? MistPalette.darkContainer : MistPalette.lightContainer,
    outline: hairline,
    outlineVariant: hairline,
  );

  final ext = MistThemeExt(
    bgTop: dark ? MistPalette.darkTop : MistPalette.lightTop,
    bgBottom: dark ? MistPalette.darkBottom : MistPalette.lightBottom,
    glassFill: glassBlur
        ? (dark ? const Color(0xB8212631) : const Color(0xCCFFFFFF))
        : (dark ? MistPalette.darkCardSolid : MistPalette.lightCardSolid),
    cardFill: glassBlur
        ? (dark ? MistPalette.darkCard : MistPalette.lightCard)
        : (dark ? MistPalette.darkCardSolid : MistPalette.lightCardSolid),
    codeFill: dark ? const Color(0xFF141821) : const Color(0xFFF0F4FC),
    hairline: hairline,
    muted: dark ? MistPalette.darkMuted : MistPalette.lightMuted,
    faint: dark ? MistPalette.darkFaint : MistPalette.lightFaint,
    ok: dark ? MistPalette.okDark : MistPalette.okLight,
    warn: dark ? MistPalette.warnDark : MistPalette.warnLight,
    err: dark ? MistPalette.errDark : MistPalette.errLight,
    glassBlur: glassBlur,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: ext.bgBottom,
    extensions: [ext],
    dividerTheme: DividerThemeData(color: hairline, thickness: 0.8, space: 1),
    cardTheme: CardThemeData(
      elevation: 0,
      color: ext.cardFill,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: hairline, width: 0.8),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      elevation: 0,
      backgroundColor: dark ? MistPalette.darkSurface : MistPalette.lightCardSolid,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        side: BorderSide(color: hairline, width: 0.8),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        side: BorderSide(color: hairline, width: 0.9),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
  );
}
