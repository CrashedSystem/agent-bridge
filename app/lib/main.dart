import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core/app_controller.dart';
import 'core/broker_boot.dart';
import 'theme/app_theme.dart';
import 'ui/boot_screen.dart';
import 'ui/chat_screen.dart';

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsController = widget.controller == null;
    _ctrl = widget.controller ?? AppController();
    if (_ownsController) {
      _ctrl.init();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _ctrl.onAppResumed();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsController) _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final light = buildMistTheme(
          brightness: Brightness.light,
          accent: _ctrl.accent,
          glassBlur: _ctrl.glassBlur,
        );
        final dark = buildMistTheme(
          brightness: Brightness.dark,
          accent: _ctrl.accent,
          glassBlur: _ctrl.glassBlur,
        );
        return MaterialApp(
          title: 'Agent Bridge',
          debugShowCheckedModeBanner: false,
          theme: light,
          darkTheme: dark,
          themeMode: _ctrl.themeMode,
          builder: (context, child) {
            final brightness = Theme.of(context).brightness;
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: mistSystemOverlay(brightness),
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            child: _ctrl.bootPhase == BootPhase.ready
                ? ChatScreen(key: const ValueKey('chat'), controller: _ctrl)
                : BootScreen(key: const ValueKey('boot'), controller: _ctrl),
          ),
        );
      },
    );
  }
}
