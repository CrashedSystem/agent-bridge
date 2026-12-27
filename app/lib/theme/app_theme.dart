import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'palette.dart';

enum GlassTier { chrome, sheet, card, pill }

@immutable
class GlassSpec {
  const GlassSpec({
    required this.fill,
    required this.fallbackFill,
    required this.hairline,
    required this.rim,
    this.blurSigma = 0,
    this.hairlineWidth = 0.6,
    this.shadows = const [],
  });

  final Color fill;
  final Color fallbackFill;
  final Color hairline;
  final Color rim;
  final double blurSigma;
  final double hairlineWidth;
  final List<BoxShadow> shadows;

  bool get blurs => blurSigma > 0;

  static GlassSpec lerp(GlassSpec a, GlassSpec b, double t) => GlassSpec(
        fill: Color.lerp(a.fill, b.fill, t)!,
        fallbackFill: Color.lerp(a.fallbackFill, b.fallbackFill, t)!,
        hairline: Color.lerp(a.hairline, b.hairline, t)!,
        rim: Color.lerp(a.rim, b.rim, t)!,
        blurSigma: lerpDouble(a.blurSigma, b.blurSigma, t)!,
        hairlineWidth: lerpDouble(a.hairlineWidth, b.hairlineWidth, t)!,
        shadows: BoxShadow.lerpList(a.shadows, b.shadows, t) ?? const [],
      );
}

class MistThemeExt extends ThemeExtension<MistThemeExt> {
  const MistThemeExt({
    required this.bgTop,
    required this.bgBottom,
    required this.glowPrimary,
    required this.glowSecondary,
    required this.userBubble,
    required this.onUserBubble,
    required this.glassFill,
    required this.cardFill,
    required this.codeFill,
    required this.quietChipFill,
    required this.hairline,
    required this.muted,
    required this.faint,
    required this.ok,
    required this.warn,
    required this.err,
    required this.dusk,
    required this.info,
    required this.chrome,
    required this.sheet,
    required this.card,
    required this.pill,
    required this.glassBlur,
  });

  final Color bgTop;
  final Color bgBottom;
  final Color glowPrimary;
  final Color glowSecondary;
  final Color userBubble;
  final Color onUserBubble;
  final Color glassFill;
  final Color cardFill;
  final Color codeFill;
  final Color quietChipFill;
  final Color hairline;
  final Color muted;
  final Color faint;
  final Color ok;
  final Color warn;
  final Color err;
  final Color dusk;
  final Color info;
  final GlassSpec chrome;
  final GlassSpec sheet;
  final GlassSpec card;
  final GlassSpec pill;
  final bool glassBlur;

  GlassSpec specFor(GlassTier tier) => switch (tier) {
        GlassTier.chrome => chrome,
        GlassTier.sheet => sheet,
        GlassTier.card => card,
        GlassTier.pill => pill,
      };

  static MistThemeExt of(BuildContext context) =>
      Theme.of(context).extension<MistThemeExt>()!;

  @override
  MistThemeExt copyWith({bool? glassBlur}) => MistThemeExt(
        bgTop: bgTop,
        bgBottom: bgBottom,
        glowPrimary: glowPrimary,
        glowSecondary: glowSecondary,
        userBubble: userBubble,
        onUserBubble: onUserBubble,
        glassFill: glassFill,
        cardFill: cardFill,
        codeFill: codeFill,
        quietChipFill: quietChipFill,
        hairline: hairline,
        muted: muted,
        faint: faint,
        ok: ok,
        warn: warn,
        err: err,
        dusk: dusk,
        info: info,
        chrome: chrome,
        sheet: sheet,
        card: card,
        pill: pill,
        glassBlur: glassBlur ?? this.glassBlur,
      );

  @override
  MistThemeExt lerp(MistThemeExt? other, double t) {
    if (other == null) return this;
    return MistThemeExt(
      bgTop: Color.lerp(bgTop, other.bgTop, t)!,
      bgBottom: Color.lerp(bgBottom, other.bgBottom, t)!,
      glowPrimary: Color.lerp(glowPrimary, other.glowPrimary, t)!,
      glowSecondary: Color.lerp(glowSecondary, other.glowSecondary, t)!,
      userBubble: Color.lerp(userBubble, other.userBubble, t)!,
      onUserBubble: Color.lerp(onUserBubble, other.onUserBubble, t)!,
      glassFill: Color.lerp(glassFill, other.glassFill, t)!,
      cardFill: Color.lerp(cardFill, other.cardFill, t)!,
      codeFill: Color.lerp(codeFill, other.codeFill, t)!,
      quietChipFill: Color.lerp(quietChipFill, other.quietChipFill, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      faint: Color.lerp(faint, other.faint, t)!,
      ok: Color.lerp(ok, other.ok, t)!,
      warn: Color.lerp(warn, other.warn, t)!,
      err: Color.lerp(err, other.err, t)!,
      dusk: Color.lerp(dusk, other.dusk, t)!,
      info: Color.lerp(info, other.info, t)!,
      chrome: GlassSpec.lerp(chrome, other.chrome, t),
      sheet: GlassSpec.lerp(sheet, other.sheet, t),
      card: GlassSpec.lerp(card, other.card, t),
      pill: GlassSpec.lerp(pill, other.pill, t),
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
  final onPrimary = dark ? accent.onDarkPrimary : Colors.white;
  final hairline = dark ? MistPalette.darkHairline : MistPalette.lightHairline;
  final surface = dark ? MistPalette.darkMid : MistPalette.lightMid;
  final onSurface = dark ? MistPalette.darkInk : MistPalette.lightInk;
  final onSurfaceVariant = dark ? MistPalette.darkMuted : MistPalette.lightMuted;
  const white = Colors.white;
  const black = Colors.black;

  final chromeSpec = dark
      ? GlassSpec(
          fill: MistPalette.darkSmoke.withValues(alpha: 0.74),
          fallbackFill: MistPalette.darkSmoke.withValues(alpha: 0.96),
          hairline: white.withValues(alpha: 0.09),
          rim: white.withValues(alpha: 0.14),
          blurSigma: 18,
          shadows: [
            BoxShadow(color: black.withValues(alpha: 0.36), blurRadius: 24, offset: const Offset(0, 8)),
            BoxShadow(color: black.withValues(alpha: 0.24), blurRadius: 3, offset: const Offset(0, 1)),
          ],
        )
      : GlassSpec(
          fill: white.withValues(alpha: 0.74),
          fallbackFill: MistPalette.lightLowest.withValues(alpha: 0.96),
          hairline: MistPalette.lightShadowInk.withValues(alpha: 0.08),
          rim: white.withValues(alpha: 0.90),
          blurSigma: 18,
          shadows: [
            BoxShadow(color: MistPalette.lightShadowInk.withValues(alpha: 0.08), blurRadius: 24, offset: const Offset(0, 8)),
            BoxShadow(color: MistPalette.lightShadowInk.withValues(alpha: 0.05), blurRadius: 3, offset: const Offset(0, 1)),
          ],
        );

  final sheetSpec = dark
      ? GlassSpec(
          fill: MistPalette.darkSheet.withValues(alpha: 0.90),
          fallbackFill: MistPalette.darkSheet,
          hairline: white.withValues(alpha: 0.08),
          rim: white.withValues(alpha: 0.11),
          blurSigma: 24,
          shadows: [
            BoxShadow(color: black.withValues(alpha: 0.42), blurRadius: 32, offset: const Offset(0, 8)),
          ],
        )
      : GlassSpec(
          fill: MistPalette.lightSurface.withValues(alpha: 0.88),
          fallbackFill: MistPalette.lightSurface,
          hairline: MistPalette.lightShadowInk.withValues(alpha: 0.07),
          rim: white.withValues(alpha: 0.92),
          blurSigma: 24,
          shadows: [
            BoxShadow(color: MistPalette.lightShadowInk.withValues(alpha: 0.10), blurRadius: 32, offset: const Offset(0, 8)),
          ],
        );

  final cardSpec = dark
      ? GlassSpec(
          fill: white.withValues(alpha: 0.055),
          fallbackFill: white.withValues(alpha: 0.065),
          hairline: white.withValues(alpha: 0.075),
          rim: white.withValues(alpha: 0.07),
        )
      : GlassSpec(
          fill: white.withValues(alpha: 0.64),
          fallbackFill: white.withValues(alpha: 0.76),
          hairline: MistPalette.lightShadowInk.withValues(alpha: 0.065),
          rim: white.withValues(alpha: 0.75),
        );

  final pillSpec = dark
      ? GlassSpec(
          fill: white.withValues(alpha: 0.065),
          fallbackFill: white.withValues(alpha: 0.08),
          hairline: white.withValues(alpha: 0.08),
          rim: white.withValues(alpha: 0.09),
        )
      : GlassSpec(
          fill: white.withValues(alpha: 0.58),
          fallbackFill: white.withValues(alpha: 0.70),
          hairline: MistPalette.lightShadowInk.withValues(alpha: 0.07),
          rim: white.withValues(alpha: 0.80),
        );

  final scheme = ColorScheme(
    brightness: brightness,
    primary: primary,
    onPrimary: onPrimary,
    secondary: dark ? const Color(0xFFB3BED2) : const Color(0xFF545E6F),
    onSecondary: onPrimary,
    tertiary: dark ? MistPalette.duskDark : MistPalette.duskLight,
    onTertiary: onPrimary,
    error: dark ? MistPalette.errDark : MistPalette.errLight,
    onError: Colors.white,
    surface: surface,
    onSurface: onSurface,
    onSurfaceVariant: onSurfaceVariant,
    surfaceContainerLow: dark ? MistPalette.darkSurface : MistPalette.lightSurface,
    surfaceContainer: dark ? MistPalette.darkContainer : MistPalette.lightContainer,
    surfaceContainerHighest: dark ? MistPalette.darkSmoke : MistPalette.lightContainer,
    outline: hairline,
    outlineVariant: hairline,
    surfaceTint: Colors.transparent,
  );

  final ext = MistThemeExt(
    bgTop: dark ? MistPalette.darkTop : MistPalette.lightTop,
    bgBottom: dark ? MistPalette.darkBottom : MistPalette.lightBottom,
    glowPrimary: (dark ? accent.darkGlow : accent.lightGlow).withValues(alpha: dark ? 0.28 : 0.44),
    glowSecondary: (dark ? accent.darkHaze : accent.lightHaze).withValues(alpha: dark ? 0.24 : 0.40),
    userBubble: dark ? accent.darkBubble : accent.lightBubble,
    onUserBubble: onSurface,
    glassFill: glassBlur ? chromeSpec.fill : chromeSpec.fallbackFill,
    cardFill: glassBlur ? cardSpec.fill : cardSpec.fallbackFill,
    codeFill: dark ? const Color(0xFF141821) : const Color(0xFFF0F4FC),
    quietChipFill: dark ? white.withValues(alpha: 0.07) : onSurface.withValues(alpha: 0.05),
    hairline: dark ? white.withValues(alpha: 0.085) : MistPalette.lightShadowInk.withValues(alpha: 0.08),
    muted: onSurfaceVariant,
    faint: dark ? MistPalette.darkFaint : MistPalette.lightFaint,
    ok: dark ? MistPalette.okDark : MistPalette.okLight,
    warn: dark ? MistPalette.warnDark : MistPalette.warnLight,
    err: dark ? MistPalette.errDark : MistPalette.errLight,
    dusk: dark ? MistPalette.duskDark : MistPalette.duskLight,
    info: dark ? MistPalette.infoDark : MistPalette.infoLight,
    chrome: chromeSpec,
    sheet: sheetSpec,
    card: cardSpec,
    pill: pillSpec,
    glassBlur: glassBlur,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: ext.bgBottom,
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    highlightColor: dark ? white.withValues(alpha: 0.06) : MistPalette.lightShadowInk.withValues(alpha: 0.045),
    extensions: [ext],
    dividerTheme: DividerThemeData(color: ext.hairline, thickness: 0.6, space: 1),
    cardTheme: CardThemeData(
      elevation: 0,
      color: ext.cardFill,
      surfaceTintColor: Colors.transparent,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: ext.hairline, width: 0.6),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      elevation: 0,
      backgroundColor: dark ? MistPalette.darkSheet : MistPalette.lightSurface,
      surfaceTintColor: Colors.transparent,
      modalBarrierColor: Colors.black.withValues(alpha: dark ? 0.52 : 0.26),
      shape: RoundedSuperellipseBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        side: BorderSide(color: ext.hairline, width: 0.6),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        side: BorderSide(color: ext.hairline, width: 0.9),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      backgroundColor: dark ? MistPalette.darkSmoke : MistPalette.lightInk,
      contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13.5),
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(16)),
    ),
  );
}
