import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/app_theme.dart';
import 'widgets/glass_bar.dart';

/// Lightweight in-app Termux shell runner so users can run git/auth/tests without leaving the app.
class TerminalSheet extends StatefulWidget {
  const TerminalSheet({super.key, required this.controller});

  final AppController controller;

  @override
  State<TerminalSheet> createState() => _TerminalSheetState();
}

class _TerminalSheetState extends State<TerminalSheet> {
  final _cmdCtrl = TextEditingController();
  final _history = <({String cmd, TerminalResult result})>[];
  bool _running = false;

  String get _cwd => widget.controller.activeSession?.cwd ?? widget.controller.defaultCwd;

  @override
  void dispose() {
    _cmdCtrl.dispose();
    super.dispose();
  }

  Future<void> _run([String? preset]) async {
    final cmd = (preset ?? _cmdCtrl.text).trim();
    final client = widget.controller.client;
    if (cmd.isEmpty || client == null || _running) return;
    if (preset == null) _cmdCtrl.clear();

    setState(() => _running = true);
    try {
      final res = await client.execTerminal(cmd, cwd: _cwd);
      if (!mounted) return;
      setState(() {
        _history.insert(0, (cmd: cmd, result: res));
        _running = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _history.insert(
          0,
          (
            cmd: cmd,
            result: TerminalResult(exitCode: -1, durationMs: 0, cwd: _cwd, stdout: '', stderr: '$e'),
          ),
        );
        _running = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return DraggableScrollableSheet(
      initialChildSize: 0.78,
      minChildSize: 0.45,
      maxChildSize: 0.95,
      expand: false,
      builder: (_, scroll) => Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: ext.faint.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: ShapeDecoration(
                      color: scheme.primary.withValues(alpha: 0.13),
                      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    child: Icon(Icons.terminal_rounded, size: 18, color: scheme.primary),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Termux 빠른 터미널',
                          style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700, letterSpacing: -0.2),
                        ),
                        Text(
                          _cwd,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, fontFamily: 'monospace', color: ext.faint),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            // Mist Glass quiet command pills
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: Row(
                children: [
                  for (final cmd in const [
                    'git status',
                    'git diff --stat',
                    'which opencode codex dsh grun',
                    'ls -la',
                  ]) ...[
                    MistPressable(
                      enabled: !_running,
                      child: Material(
                        color: ext.quietChipFill,
                        shape: StadiumBorder(side: BorderSide(color: ext.hairline, width: 0.7)),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          customBorder: const StadiumBorder(),
                          onTap: _running
                              ? null
                              : () {
                                  HapticFeedback.selectionClick();
                                  _run(cmd);
                                },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                            child: Text(
                              cmd,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                                color: _running ? ext.faint : ext.muted,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
              child: GlassSurface(
                tier: GlassTier.card,
                borderRadius: BorderRadius.circular(18),
                padding: const EdgeInsets.all(6),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _cmdCtrl,
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                        decoration: InputDecoration(
                          isDense: true,
                          prefixText: '\$ ',
                          prefixStyle: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: scheme.primary,
                          ),
                          hintText: 'Termux 명령 입력...',
                          hintStyle: TextStyle(color: ext.faint, fontSize: 13),
                          border: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                        onSubmitted: (_) => _run(),
                      ),
                    ),
                    const SizedBox(width: 6),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        minimumSize: Size.zero,
                      ),
                      onPressed: _running ? null : () => _run(),
                      child: _running
                          ? SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2, color: scheme.onPrimary),
                            )
                          : const Text('실행'),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(),
            Expanded(
              child: _history.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'Termux로 나가지 않고 여기서 바로 명령을 실행할 수 있습니다.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, color: ext.faint),
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: scroll,
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
                      itemCount: _history.length,
                      itemBuilder: (_, idx) {
                        final entry = _history[idx];
                        final ok = entry.result.exitCode == 0;
                        final out = [
                          if (entry.result.stdout.isNotEmpty) entry.result.stdout,
                          if (entry.result.stderr.isNotEmpty) entry.result.stderr,
                        ].join('\n');
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: GlassSurface(
                            tier: GlassTier.card,
                            borderRadius: BorderRadius.circular(18),
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '\$ ${entry.cmd}',
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: ShapeDecoration(
                                        color: (ok ? ext.ok : ext.err).withValues(alpha: 0.16),
                                        shape: const StadiumBorder(),
                                      ),
                                      child: Text(
                                        'exit ${entry.result.exitCode} · ${entry.result.durationMs}ms',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: ok ? ext.ok : ext.err,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      icon: Icon(Icons.copy_rounded, size: 15, color: ext.muted),
                                      onPressed: () {
                                        Clipboard.setData(ClipboardData(text: out));
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          const SnackBar(content: Text('출력 복사됨')),
                                        );
                                      },
                                    ),
                                  ],
                                ),
                                if (out.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(10),
                                    decoration: ShapeDecoration(
                                      color: ext.codeFill,
                                      shape: RoundedSuperellipseBorder(
                                        borderRadius: BorderRadius.circular(12),
                                        side: BorderSide(color: ext.hairline, width: 0.6),
                                      ),
                                    ),
                                    child: SelectableText(
                                      out,
                                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, height: 1.4),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
