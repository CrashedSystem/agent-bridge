import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/app_theme.dart';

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

    return DraggableScrollableSheet(
      initialChildSize: 0.78,
      minChildSize: 0.45,
      maxChildSize: 0.95,
      expand: false,
      builder: (_, scroll) => Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(color: ext.hairline, borderRadius: BorderRadius.circular(999)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 16, 8),
            child: Row(
              children: [
                Icon(Icons.terminal_rounded, size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Termux 빠른 터미널', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      Text(_cwd, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, fontFamily: 'monospace', color: ext.faint)),
                    ],
                  ),
                ),
              ],
            ),
          ),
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
                  ActionChip(
                    label: Text(cmd, style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5)),
                    onPressed: _running ? null : () => _run(cmd),
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _cmdCtrl,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixText: '\$ ',
                      hintText: 'Termux 명령 입력...',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onSubmitted: (_) => _run(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _running ? null : () => _run(),
                  child: _running
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('실행'),
                ),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            child: _history.isEmpty
                ? Center(child: Text('Termux로 나가지 않고 여기서 바로 명령을 실행할 수 있습니다.', style: TextStyle(fontSize: 13, color: ext.faint)))
                : ListView.builder(
                    controller: scroll,
                    padding: const EdgeInsets.all(14),
                    itemCount: _history.length,
                    itemBuilder: (_, idx) {
                      final entry = _history[idx];
                      final ok = entry.result.exitCode == 0;
                      final out = [
                        if (entry.result.stdout.isNotEmpty) entry.result.stdout,
                        if (entry.result.stderr.isNotEmpty) entry.result.stderr,
                      ].join('\n');
                      return Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: ext.codeFill,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: ext.hairline, width: 0.8),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '\$ ${entry.cmd}',
                                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, fontWeight: FontWeight.w700),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: (ok ? ext.ok : ext.err).withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    'exit ${entry.result.exitCode} · ${entry.result.durationMs}ms',
                                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: ok ? ext.ok : ext.err),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(Icons.copy_rounded, size: 15, color: ext.muted),
                                  onPressed: () => Clipboard.setData(ClipboardData(text: out)),
                                ),
                              ],
                            ),
                            if (out.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              SelectableText(
                                out,
                                style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, height: 1.4),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
