import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core/app_controller.dart';
import 'core/broker_boot.dart';
import 'theme/app_theme.dart';
import 'theme/palette.dart';
import 'ui/boot_screen.dart';
import 'ui/chat_screen.dart';
import 'ui/widgets/mist_motion.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const AgentBridgeApp());
}

class AgentBridgeApp extends StatefulWidget {
  const AgentBridgeApp({super.key, this.controller});

  final AppController? controller;

  @override
  State<AgentBridgeApp> createState() => _AgentBridgeAppState();
}

class _AgentBridgeAppState extends State<AgentBridgeApp> with WidgetsBindingObserver {
  late final AppController _ctrl;
  late final bool _ownsController;

  late ThemeMode _themeMode;
  late AccentPreset _accent;
  late bool _glassBlur;
  late bool _bootReady;
  late ThemeData _lightTheme;
  late ThemeData _darkTheme;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsController = widget.controller == null;
    _ctrl = widget.controller ?? AppController();
    _themeMode = _ctrl.themeMode;
    _accent = _ctrl.accent;
    _glassBlur = _ctrl.glassBlur;
    _bootReady = _ctrl.bootPhase == BootPhase.ready;
    _rebuildThemes();
    _ctrl.addListener(_onControllerChanged);
    if (_ownsController) {
      _ctrl.init();
    }
  }

  void _rebuildThemes() {
    _lightTheme = buildMistTheme(
      brightness: Brightness.light,
      accent: _accent,
      glassBlur: _glassBlur,
    );
    _darkTheme = buildMistTheme(
      brightness: Brightness.dark,
      accent: _accent,
      glassBlur: _glassBlur,
    );
  }

  void _onControllerChanged() {
    final nextMode = _ctrl.themeMode;
    final nextAccent = _ctrl.accent;
    final nextBlur = _ctrl.glassBlur;
    final nextReady = _ctrl.bootPhase == BootPhase.ready;

    final themeChanged = nextAccent != _accent || nextBlur != _glassBlur;
    if (!themeChanged && nextMode == _themeMode && nextReady == _bootReady) {
      return;
    }

    setState(() {
      _themeMode = nextMode;
      _accent = nextAccent;
      _glassBlur = nextBlur;
      _bootReady = nextReady;
      if (themeChanged) {
        _rebuildThemes();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _ctrl.onAppLifecycleChanged(state);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onControllerChanged);
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsController) _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Agent Bridge',
      debugShowCheckedModeBanner: false,
      theme: _lightTheme,
      darkTheme: _darkTheme,
      themeMode: _themeMode,
      builder: (context, child) {
        final brightness = Theme.of(context).brightness;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: mistSystemOverlay(brightness),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: AnimatedSwitcher(
        duration: const Duration(milliseconds: 320),
        switchInCurve: MistMotion.smoothOut,
        switchOutCurve: MistMotion.quickIn,
        transitionBuilder: (child, animation) {
          final scale = Tween<double>(begin: 0.985, end: 1.0).animate(animation);
          return FadeTransition(
            opacity: animation,
            child: ScaleTransition(scale: scale, child: child),
          );
        },
        child: _bootReady
            ? ChatScreen(key: const ValueKey('chat'), controller: _ctrl)
            : BootScreen(key: const ValueKey('boot'), controller: _ctrl),
      ),
    );
  }
}
