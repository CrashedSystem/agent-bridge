import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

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
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Glowing app emblem
                    Container(
                      width: 64,
                      height: 64,
                      decoration: ShapeDecoration(
                        color: scheme.primary.withValues(alpha: 0.14),
                        shape: RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.circular(22),
                          side: BorderSide(color: scheme.primary.withValues(alpha: 0.28), width: 0.8),
                        ),
                      ),
                      child: Icon(Icons.auto_awesome_rounded, color: scheme.primary, size: 32),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      'Agent Bridge',
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.6,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'OpenCode · Codex · DSH on Termux',
                      style: TextStyle(fontSize: 13.5, color: ext.faint),
                    ),
                    const SizedBox(height: 28),

                    GlassSurface(
                      tier: GlassTier.card,
                      borderRadius: BorderRadius.circular(24),
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (phase == BootPhase.connecting) ...[
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2.2, color: scheme.primary),
                                ),
                                const SizedBox(width: 12),
                                Flexible(
                                  child: Text(
                                    controller.bootDetail,
                                    style: TextStyle(fontSize: 14, color: ext.muted),
                                  ),
                                ),
                              ],
                            ),
                          ] else ...[
                            _statusPill(context, phase),
                            const SizedBox(height: 12),
                            Text(
                              controller.bootDetail,
                              style: TextStyle(fontSize: 14, height: 1.5, color: ext.muted),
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
                              if (controller.termuxInstalled) ...[
                                FilledButton.icon(
                                  icon: const Icon(Icons.terminal_rounded, size: 18),
                                  label: const Text('Termux 열기 (자동 연결)'),
                                  onPressed: () async {
                                    controller.noteLeftApp();
                                    await controller.platform.launchTermux();
                                  },
                                ),
                                const SizedBox(height: 12),
                              ],
                              _commandBox(context),
                              const SizedBox(height: 14),
                            ],
                            Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton.icon(
                                    icon: const Icon(Icons.refresh_rounded, size: 17),
                                    label: const Text('다시 연결'),
                                    onPressed: controller.boot,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: OutlinedButton.icon(
                                    icon: const Icon(Icons.key_rounded, size: 17),
                                    label: const Text('토큰 입력'),
                                    onPressed: () => _showManualSheet(context),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _statusPill(BuildContext context, BootPhase phase) {
    final ext = MistThemeExt.of(context);
    final (label, color, icon) = switch (phase) {
      BootPhase.storageBlocked => ('권한 필요', ext.warn, Icons.lock_open_rounded),
      BootPhase.keeperMissing => ('Termux 대기 중', ext.warn, Icons.power_settings_new_rounded),
      BootPhase.daemonSlow => ('브로커 응답 지연', ext.err, Icons.hourglass_bottom_rounded),
      _ => ('연결 중', ext.ok, Icons.check_circle_outline_rounded),
    };
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: ShapeDecoration(
          color: color.withValues(alpha: 0.14),
          shape: const StadiumBorder(),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 6),
            Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: color)),
          ],
        ),
      ),
    );
  }

  Widget _commandBox(BuildContext context) {
    final ext = MistThemeExt.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      decoration: ShapeDecoration(
        color: ext.codeFill,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: ext.hairline, width: 0.6),
        ),
      ),
      child: Row(
        children: [
          const Expanded(
            child: SelectableText(
              _setupCmd,
              style: TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.4),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.copy_rounded, size: 16, color: ext.muted),
            tooltip: '명령어 복사',
            onPressed: () {
              Clipboard.setData(const ClipboardData(text: _setupCmd));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Termux 설치 명령이 복사되었습니다')),
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _showManualSheet(BuildContext context) async {
    final textCtrl = TextEditingController();
    String? err;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: StatefulBuilder(
          builder: (ctx, setState) => MistSheetShell(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('수동 토큰 연결', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Text(
                  'Termux에서 `node ~/agent-bridge/broker/server.mjs token` 결과를 붙여넣거나 `18791:<token>` 형식으로 입력하세요.',
                  style: TextStyle(fontSize: 13, color: MistThemeExt.of(ctx).muted, height: 1.45),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: textCtrl,
                  maxLines: 3,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                  decoration: InputDecoration(
                    hintText: '{"host":"127.0.0.1","port":18791,"token":"..."}',
                    errorText: err,
                    filled: true,
                    fillColor: MistThemeExt.of(ctx).codeFill,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide(color: MistThemeExt.of(ctx).hairline),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('취소'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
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
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    textCtrl.dispose();
  }
}
