import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';

/// Page background with Mist Glass vertical gradient (morning mist / deep slate).
class MistBackdrop extends StatelessWidget {
  const MistBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [ext.bgTop, ext.bgBottom],
        ),
      ),
      child: child,
    );
  }
}

/// Frosted glass container with hairline border (falls back to solid surface if blur is disabled).
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
    this.padding,
    this.sigma = 14,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final double sigma;

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final box = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: ext.glassFill,
        borderRadius: borderRadius,
        border: Border.all(color: ext.hairline, width: 0.8),
      ),
      child: child,
    );

    if (!ext.glassBlur) return box;
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: box,
      ),
    );
  }
}
