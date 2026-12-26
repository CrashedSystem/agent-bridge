import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/app_controller.dart';
import '../core/broker_boot.dart';
import '../theme/app_theme.dart';
import 'widgets/glass_bar.dart';

class BootScreen extends StatelessWidget {
  const BootScreen({super.key, required this.controller});

  final AppController controller;

  static const _setupCmd =
      'curl -fsSL https://raw.githubusercontent.com/CrashedSystem/agent-bridge/main/termux/setup.sh | bash';

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final phase = controller.bootPhase;

    return Scaffold(
      body: MistBackdrop(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: GlassSurface(
                  borderRadius: BorderRadius.circular(24),
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: scheme.primary.withValues(alpha: 0.3)),
                            ),
                            child: Icon(Icons.bolt_rounded, color: scheme.primary, size: 24),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Agent Bridge',
                                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3),
                                ),
                                Text(
                                  'OpenCode · Codex · DSH on Termux',
                                  style: TextStyle(fontSize: 12.5, color: ext.muted),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 22),
                      if (phase == BootPhase.connecting) ...[
                        Row(
                          children: [
                            SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2.2, color: scheme.primary),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                controller.bootDetail,
                                style: TextStyle(fontSize: 14, color: ext.muted),
                              ),
                            ),
                          ],
                        ),
                      ] else ...[
                        _statusBadge(context, phase),
                        const SizedBox(height: 12),
                        Text(
                          controller.bootDetail,
                          style: TextStyle(fontSize: 14, height: 1.45, color: ext.muted),
                        ),
                        const SizedBox(height: 18),
                        if (phase == BootPhase.storageBlocked) ...[
                          FilledButton.icon(
                            icon: const Icon(Icons.folder_open_rounded, size: 18),
                            label: const Text('모든 파일 접근 권한 허용'),
                            onPressed: () async {
                              controller.noteLeftApp();
                              await controller.platform.openAllFilesSettings();
                            },
                          ),
                          const SizedBox(height: 10),
                        ],
                        if (phase == BootPhase.keeperMissing) ...[
                          if (controller.termuxInstalled)
                            FilledButton.icon(
                              icon: const Icon(Icons.terminal_rounded, size: 18),
                              label: const Text('Termux 깨우기 (자동 복구)'),
                              onPressed: () async {
                                controller.noteLeftApp();
                                await controller.platform.launchTermux();
                              },
                            ),
                          const SizedBox(height: 10),
                          _commandBox(context),
                          const SizedBox(height: 12),
                        ],
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.refresh_rounded, size: 18),
                                label: const Text('다시 연결'),
                                onPressed: controller.boot,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.key_rounded, size: 18),
                                label: const Text('토큰 입력'),
                                onPressed: () => _showManualDialog(context),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _statusBadge(BuildContext context, BootPhase phase) {
    final ext = MistThemeExt.of(context);
    final (label, color, icon) = switch (phase) {
      BootPhase.storageBlocked => ('권한 필요', ext.warn, Icons.lock_open_rounded),
      BootPhase.keeperMissing => ('Termux 대기 중', ext.warn, Icons.power_settings_new_rounded),
      BootPhase.daemonSlow => ('브로커 응답 지연', ext.err, Icons.hourglass_bottom_rounded),
      _ => ('연결 중', ext.ok, Icons.check_circle_outline_rounded),
    };
    return Row(
      children: [
        Icon(icon, size: 17, color: color),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: color)),
      ],
    );
  }

  Widget _commandBox(BuildContext context) {
    final ext = MistThemeExt.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: ext.codeFill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ext.hairline, width: 0.8),
      ),
      child: Row(
        children: [
          const Expanded(
            child: SelectableText(
              _setupCmd,
              style: TextStyle(fontFamily: 'monospace', fontSize: 12.5),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.copy_rounded, size: 16, color: ext.muted),
            tooltip: 'Copy setup command',
            onPressed: () {
              Clipboard.setData(const ClipboardData(text: _setupCmd));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Termux setup command copied'), behavior: SnackBarBehavior.floating),
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _showManualDialog(BuildContext context) async {
    final textCtrl = TextEditingController();
    String? err;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('수동 토큰 연결'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Termux에서 `node ~/agent-bridge/broker/server.mjs token` 출력을 붙여넣거나 `18791:<token>` 형식으로 입력하세요.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: textCtrl,
                maxLines: 3,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                decoration: InputDecoration(
                  hintText: '{"host":"127.0.0.1","port":18791,"token":"..."}',
                  errorText: err,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
            FilledButton(
              onPressed: () async {
                final res = await controller.connectManual(textCtrl.text);
                if (res == null) {
                  if (ctx.mounted) Navigator.pop(ctx);
                } else {
                  setState(() => err = res);
                }
              },
              child: const Text('연결'),
            ),
          ],
        ),
      ),
    );
    textCtrl.dispose();
  }
}
