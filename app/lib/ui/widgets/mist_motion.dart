import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

/// Shared Mist Glass motion tokens and physics-driven primitives.
///
/// Keeps every touch, collapsible card, and floating overlay on one cohesive
/// spring / expo-out motion language instead of mixing hard cuts with
/// Material's default curves.
abstract final class MistMotion {
  /// Smooth expo-out curve inspired by iOS/Apple HIG transitions.
  static const Curve smoothOut = Cubic(0.22, 1.0, 0.36, 1.0);

  /// Crisp ease-in for dismissals so exits feel nimble rather than sluggish.
  static const Curve quickIn = Cubic(0.4, 0.0, 1.0, 1.0);

  /// Tight, responsive press-in spring (zero overshoot).
  static const SpringDescription pressInSpring = SpringDescription(
    mass: 1.0,
    stiffness: 560.0,
    damping: 34.0,
  );

  /// Lively release spring with a subtle, organic tactile rebound.
  static const SpringDescription pressOutSpring = SpringDescription(
    mass: 1.0,
    stiffness: 380.0,
    damping: 22.0,
  );

  /// Standard tolerance so spring simulations settle cleanly and quickly.
  static const Tolerance springTolerance = Tolerance(
    distance: 0.001,
    velocity: 0.005,
  );

  static const Duration expandDuration = Duration(milliseconds: 260);
  static const Duration collapseDuration = Duration(milliseconds: 190);
  static const Duration revealDuration = Duration(milliseconds: 240);
  static const Duration dismissDuration = Duration(milliseconds: 170);
  static const Duration chevronDuration = Duration(milliseconds: 240);

  /// Shared modal sheet transition style for `showModalBottomSheet`.
  static final AnimationStyle sheetAnimationStyle = AnimationStyle(
    duration: const Duration(milliseconds: 340),
    reverseDuration: const Duration(milliseconds: 230),
    curve: smoothOut,
    reverseCurve: quickIn,
  );
}

/// Smoothly rotates a single chevron icon when expanding/collapsing a card.
class MistChevron extends StatelessWidget {
  const MistChevron({
    super.key,
    required this.expanded,
    required this.color,
    this.size = 18,
  });

  final bool expanded;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return AnimatedRotation(
      turns: expanded ? 0.5 : 0.0,
      duration: MistMotion.chevronDuration,
      curve: MistMotion.smoothOut,
      child: Icon(Icons.expand_more_rounded, size: size, color: color),
    );
  }
}

/// Smooth collapsible body for ThinkingCard, ToolCard, and PlanCard.
///
/// Unmounts [child] once fully collapsed so closed cards stay lightweight
/// and offscreen semantics stay clean.
class MistCollapsible extends StatefulWidget {
  const MistCollapsible({
    super.key,
    required this.expanded,
    required this.child,
  });

  final bool expanded;
  final Widget child;

  @override
  State<MistCollapsible> createState() => _MistCollapsibleState();
}

class _MistCollapsibleState extends State<MistCollapsible>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _sizeAnim;
  late final Animation<double> _fadeAnim;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: MistMotion.expandDuration,
      reverseDuration: MistMotion.collapseDuration,
      value: widget.expanded ? 1.0 : 0.0,
    );
    _sizeAnim = CurvedAnimation(
      parent: _controller,
      curve: MistMotion.smoothOut,
      reverseCurve: MistMotion.quickIn,
    );
    _fadeAnim = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.12, 1.0, curve: Curves.easeOut),
      reverseCurve: const Interval(0.0, 0.7, curve: Curves.easeIn),
    );
    _controller.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant MistCollapsible oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded != oldWidget.expanded) {
      if (widget.expanded) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.expanded && _controller.isDismissed) {
      return const SizedBox.shrink();
    }
    return ClipRect(
      child: SizeTransition(
        sizeFactor: _sizeAnim,
        axisAlignment: -1.0,
        child: FadeTransition(
          opacity: _fadeAnim,
          child: widget.child,
        ),
      ),
    );
  }
}

/// Spring-like reveal/dismiss wrapper for popups, floating pills, trays,
/// and jump-to-bottom buttons.
///
/// When [animateSize] is true (default), surrounding Column items glide
/// smoothly as the widget enters or exits instead of jumping.
class MistReveal extends StatefulWidget {
  const MistReveal({
    super.key,
    required this.visible,
    required this.child,
    this.animateSize = true,
    this.slideOffset = const Offset(0, 0.08),
    this.beginScale = 0.95,
    this.alignment = Alignment.bottomCenter,
  });

  final bool visible;
  final Widget child;
  final bool animateSize;
  final Offset slideOffset;
  final double beginScale;
  final Alignment alignment;

  @override
  State<MistReveal> createState() => _MistRevealState();
}

class _MistRevealState extends State<MistReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _curve;
  late final Animation<double> _scale;
  late final Animation<Offset> _slide;
  Widget? _lastChild;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: MistMotion.revealDuration,
      reverseDuration: MistMotion.dismissDuration,
      value: widget.visible ? 1.0 : 0.0,
    );
    _curve = CurvedAnimation(
      parent: _controller,
      curve: MistMotion.smoothOut,
      reverseCurve: MistMotion.quickIn,
    );
    _scale = Tween<double>(begin: widget.beginScale, end: 1.0).animate(_curve);
    _slide = Tween<Offset>(begin: widget.slideOffset, end: Offset.zero).animate(_curve);
    if (widget.visible) {
      _lastChild = widget.child;
    }
    _controller.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() => _lastChild = null);
    }
  }

  @override
  void didUpdateWidget(covariant MistReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible) {
      _lastChild = widget.child;
      if (!oldWidget.visible) {
        _controller.forward();
      }
    } else if (oldWidget.visible) {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible && _controller.isDismissed) {
      return const SizedBox.shrink();
    }
    final activeChild = widget.visible ? widget.child : (_lastChild ?? widget.child);
    Widget result = FadeTransition(
      opacity: _curve,
      child: SlideTransition(
        position: _slide,
        child: ScaleTransition(
          scale: _scale,
          alignment: widget.alignment,
          child: activeChild,
        ),
      ),
    );
    if (widget.animateSize) {
      result = ClipRect(
        clipBehavior: Clip.none,
        child: SizeTransition(
          sizeFactor: _curve,
          axisAlignment: widget.alignment.y,
          child: result,
        ),
      );
    }
    return IgnorePointer(
      ignoring: !widget.visible,
      child: result,
    );
  }
}

/// One-shot subtle entrance animation for dynamically inserted cards
/// (such as ApprovalCard) so they glide in instead of popping onto screen.
class MistEnter extends StatefulWidget {
  const MistEnter({
    super.key,
    required this.child,
    this.slideOffset = const Offset(0, 0.06),
    this.beginScale = 0.97,
  });

  final Widget child;
  final Offset slideOffset;
  final double beginScale;

  @override
  State<MistEnter> createState() => _MistEnterState();
}

class _MistEnterState extends State<MistEnter>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _curve;
  late final Animation<double> _scale;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: MistMotion.revealDuration,
    );
    _curve = CurvedAnimation(
      parent: _controller,
      curve: MistMotion.smoothOut,
    );
    _scale = Tween<double>(begin: widget.beginScale, end: 1.0).animate(_curve);
    _slide = Tween<Offset>(begin: widget.slideOffset, end: Offset.zero).animate(_curve);
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _curve,
      child: SlideTransition(
        position: _slide,
        child: ScaleTransition(
          scale: _scale,
          child: widget.child,
        ),
      ),
    );
  }
}
