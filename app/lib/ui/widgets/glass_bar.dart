import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import 'mist_motion.dart';

/// Full-screen Mist Glass backdrop: vertical mist gradient + two large subtle
/// radial ambient glow orbs (top-right accent glow, bottom-left dusk haze) so
/// frosted glass surfaces have gentle color to refract.
class MistBackdrop extends StatelessWidget {
  const MistBackdrop({super.key, required this.child, this.glow = true});

  final Widget child;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _MistBackdropPainter(
                  top: ext.bgTop,
                  bottom: ext.bgBottom,
                  glowPrimary: glow ? ext.glowPrimary : null,
                  glowSecondary: glow ? ext.glowSecondary : null,
                ),
              ),
            ),
          ),
        ),
        Material(type: MaterialType.transparency, child: child),
      ],
    );
  }
}

class _MistBackdropPainter extends CustomPainter {
  const _MistBackdropPainter({
    required this.top,
    required this.bottom,
    this.glowPrimary,
    this.glowSecondary,
  });

  final Color top;
  final Color bottom;
  final Color? glowPrimary;
  final Color? glowSecondary;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final base = Paint()
      ..shader = ui.Gradient.linear(
        Offset(0, rect.top),
        Offset(0, rect.bottom),
        [top, bottom],
      );
    canvas.drawRect(rect, base);

    final diag = math.max(size.width, size.height);
    if (glowPrimary != null) {
      final center = Offset(size.width * 0.88, size.height * 0.08);
      final radius = diag * 0.62;
      final p = Paint()
        ..shader = ui.Gradient.radial(
          center,
          radius,
          [glowPrimary!, glowPrimary!.withValues(alpha: 0)],
          const [0.0, 1.0],
        );
      canvas.drawRect(rect, p);
    }
    if (glowSecondary != null) {
      final center = Offset(size.width * 0.12, size.height * 0.88);
      final radius = diag * 0.58;
      final p = Paint()
        ..shader = ui.Gradient.radial(
          center,
          radius,
          [glowSecondary!, glowSecondary!.withValues(alpha: 0)],
          const [0.0, 1.0],
        );
      canvas.drawRect(rect, p);
    }
  }

  @override
  bool shouldRepaint(_MistBackdropPainter old) =>
      old.top != top ||
      old.bottom != bottom ||
      old.glowPrimary != glowPrimary ||
      old.glowSecondary != glowSecondary;
}

/// Spring-physics tactile press feedback for pills, cards, and floating glass keys.
///
/// Uses a tight press-in spring and a subtly elastic release spring while
/// preserving velocity on rapid or interrupted taps.
class MistPressable extends StatefulWidget {
  const MistPressable({
    super.key,
    required this.child,
    this.enabled = true,
    this.pressedScale = 0.965,
  });

  final Widget child;
  final bool enabled;
  final double pressedScale;

  @override
  State<MistPressable> createState() => _MistPressableState();
}

class _MistPressableState extends State<MistPressable>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  void _animateTo(double target, SpringDescription spring) {
    final simulation = SpringSimulation(
      spring,
      _controller.value,
      target,
      _controller.velocity,
      tolerance: MistMotion.springTolerance,
    );
    _controller.animateWith(simulation);
  }

  void _onDown() {
    if (!widget.enabled || _pressed) return;
    _pressed = true;
    _animateTo(widget.pressedScale, MistMotion.pressInSpring);
  }

  void _onUp() {
    if (!_pressed) return;
    _pressed = false;
    _animateTo(1.0, MistMotion.pressOutSpring);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: widget.enabled ? (_) => _onDown() : null,
      onPointerUp: (_) => _onUp(),
      onPointerCancel: (_) => _onUp(),
      child: AnimatedBuilder(
        animation: _controller,
        child: widget.child,
        builder: (context, child) => Transform.scale(
          scale: _controller.value,
          alignment: Alignment.center,
          child: child,
        ),
      ),
    );
  }
}

/// dsh-Go style 4-tier Mist Glass surface:
/// - True BackdropFilter blur for `chrome` / `sheet` tiers (supports BackdropGroup)
/// - Crisp hairline stroke + top specular rim gradient (`_GlassEdgePainter`)
/// - Even-odd external-only drop shadow (`_GlassShadowPainter`) so shadows never muddy the glass
/// - Native iOS-grade continuous squircle corners (`RoundedSuperellipseBorder`)
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.tier = GlassTier.chrome,
    this.borderRadius,
    this.circle = false,
    this.stadium = false,
    this.padding,
    this.grouped = false,
    this.onTap,
    this.onLongPress,
  }) : assert(!(circle && stadium));

  final Widget child;
  final GlassTier tier;
  final BorderRadius? borderRadius;
  final bool circle;
  final bool stadium;
  final EdgeInsetsGeometry? padding;
  final bool grouped;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  BorderRadius get _effectiveRadius =>
      borderRadius ??
      switch (tier) {
        GlassTier.chrome || GlassTier.sheet => BorderRadius.circular(28),
        GlassTier.card => BorderRadius.circular(18),
        GlassTier.pill => BorderRadius.circular(999),
      };

  ShapeBorder get _shape {
    if (circle) return const CircleBorder();
    if (stadium || tier == GlassTier.pill && borderRadius == null) return const StadiumBorder();
    return RoundedSuperellipseBorder(borderRadius: _effectiveRadius);
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final spec = ext.specFor(tier);
    final useBlur = ext.glassBlur && spec.blurs;
    final fill = useBlur ? spec.fill : spec.fallbackFill;
    final shape = _shape;
    final tappable = onTap != null || onLongPress != null;

    Widget content = child;
    if (padding != null) content = Padding(padding: padding!, child: content);

    if (tappable) {
      content = Material(
        type: MaterialType.transparency,
        child: InkWell(
          customBorder: shape,
          onTap: onTap == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onTap!();
                },
          onLongPress: onLongPress == null
              ? null
              : () {
                  HapticFeedback.mediumImpact();
                  onLongPress!();
                },
          child: content,
        ),
      );
    }

    content = CustomPaint(
      foregroundPainter: _GlassEdgePainter(
        shape: shape,
        hairline: spec.hairline,
        hairlineWidth: spec.hairlineWidth,
        rim: spec.rim,
      ),
      child: DecoratedBox(
        decoration: ShapeDecoration(shape: shape, color: fill),
        child: content,
      ),
    );

    if (useBlur) {
      final filter = ui.ImageFilter.blur(
        sigmaX: spec.blurSigma,
        sigmaY: spec.blurSigma,
        tileMode: ui.TileMode.clamp,
      );
      content = grouped
          ? BackdropFilter.grouped(filter: filter, child: content)
          : BackdropFilter(filter: filter, child: content);
      content = _clip(content, shape);
    }

    if (spec.shadows.isNotEmpty) {
      content = CustomPaint(
        painter: _GlassShadowPainter(shape: shape, shadows: spec.shadows),
        child: content,
      );
    }

    if (tappable) {
      content = MistPressable(child: content);
    }
    return content;
  }

  Widget _clip(Widget child, ShapeBorder shape) {
    if (circle) return ClipOval(child: child);
    if (stadium || (tier == GlassTier.pill && borderRadius == null)) {
      return ClipRRect(borderRadius: BorderRadius.circular(999), child: child);
    }
    if (shape is RoundedSuperellipseBorder) {
      return ClipRSuperellipse(borderRadius: _effectiveRadius, child: child);
    }
    return ClipPath(clipper: ShapeBorderClipper(shape: shape), child: child);
  }
}

class _GlassEdgePainter extends CustomPainter {
  const _GlassEdgePainter({
    required this.shape,
    required this.hairline,
    required this.hairlineWidth,
    required this.rim,
  });

  final ShapeBorder shape;
  final Color hairline;
  final double hairlineWidth;
  final Color rim;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final w = math.max(hairlineWidth, 0.5);
    final path = shape.getOuterPath(rect.deflate(w / 2));

    if (hairline.a > 0) {
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..color = hairline,
      );
    }
    if (rim.a > 0) {
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(w, 0.85)
          ..shader = ui.Gradient.linear(
            Offset(0, rect.top),
            Offset(0, rect.top + rect.height * 0.45),
            [rim, rim.withValues(alpha: 0)],
          ),
      );
    }
  }

  @override
  bool shouldRepaint(_GlassEdgePainter old) =>
      old.shape != shape ||
      old.hairline != hairline ||
      old.hairlineWidth != hairlineWidth ||
      old.rim != rim;
}

class _GlassShadowPainter extends CustomPainter {
  const _GlassShadowPainter({required this.shape, required this.shadows});

  final ShapeBorder shape;
  final List<BoxShadow> shadows;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    var extent = 0.0;
    for (final s in shadows) {
      extent = math.max(extent, s.blurRadius * 2 + s.spreadRadius.abs() + s.offset.distance);
    }
    final shapePath = shape.getOuterPath(rect);
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(rect.inflate(extent + 4))
      ..addPath(shapePath, Offset.zero);

    canvas.save();
    canvas.clipPath(outside);
    for (final s in shadows) {
      final p = Paint()
        ..color = s.color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, s.blurSigma);
      canvas.save();
      canvas.translate(s.offset.dx, s.offset.dy);
      canvas.drawPath(shapePath, p);
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlassShadowPainter old) => old.shape != shape || old.shadows != shadows;
}

/// Soft vertical fade veil behind floating chrome so scrolling content melts
/// cleanly beneath the top header or bottom composer.
class MistEdgeVeil extends StatelessWidget {
  const MistEdgeVeil({super.key, required this.top, required this.height});

  final bool top;
  final double height;

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final base = top ? ext.bgTop : ext.bgBottom;
    return IgnorePointer(
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: top ? Alignment.topCenter : Alignment.bottomCenter,
              end: top ? Alignment.bottomCenter : Alignment.topCenter,
              colors: [
                base.withValues(alpha: 0.94),
                base.withValues(alpha: 0.68),
                base.withValues(alpha: 0.0),
              ],
              stops: const [0.0, 0.55, 1.0],
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared Mist Glass bottom-sheet shell with handle pill and smooth corners.
class MistSheetShell extends StatelessWidget {
  const MistSheetShell({super.key, required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: padding ?? const EdgeInsets.fromLTRB(20, 10, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: ext.faint.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            Flexible(child: child),
          ],
        ),
      ),
    );
  }
}
