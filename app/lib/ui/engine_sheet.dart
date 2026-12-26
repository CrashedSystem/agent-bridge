import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/app_theme.dart';

class EngineSheet extends StatefulWidget {
  const EngineSheet({super.key, required this.controller});

  final AppController controller;

  @override
  State<EngineSheet> createState() => _EngineSheetState();
}

class _EngineSheetState extends State<EngineSheet> {
  String? _logEngineId;
  List<String> _logs = const [];
  bool _loadingLogs = false;
  late final TextEditingController _cwdCtrl;

  @override
  void initState() {
    super.initState();
    _cwdCtrl = TextEditingController(text: widget.controller.defaultCwd);
  }

  @override
  void dispose() {
    _cwdCtrl.dispose();
    super.dispose();
  }

  Future<void> _openLogs(String engineId) async {
    setState(() {
      _logEngineId = engineId;
      _loadingLogs = true;
    });
    final lines = await widget.controller.fetchEngineLogs(engineId);
    if (!mounted) return;
    setState(() {
      _logs = lines;
      _loadingLogs = false;
    });
  }

  Future<void> _addCustomAcpDialog() async {
    final keyCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final cmdCtrl = TextEditingController();
    final argsCtrl = TextEditingController();
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('커스텀 ACP 에이전트 추가'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in const [
                      ('claude', 'Claude Code', 'claude-agent-acp', ''),
                      ('agy', 'Antigravity', 'agy', 'acp'),
                      ('pi', 'Pi ACP', 'pi-acp', ''),
                    ])
                      ActionChip(
                        label: Text(p.$2, style: const TextStyle(fontSize: 11.5)),
                        onPressed: () {
                          keyCtrl.text = p.$1;
                          nameCtrl.text = p.$2;
                          cmdCtrl.text = p.$3;
                          argsCtrl.text = p.$4;
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: keyCtrl,
                  decoration: const InputDecoration(labelText: 'ID (영문 소문자)', isDense: true),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '표시 이름', isDense: true),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: cmdCtrl,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                  decoration: const InputDecoration(labelText: '실행 명령 (예: claude-agent-acp)', isDense: true),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: argsCtrl,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                  decoration: const InputDecoration(labelText: '인자 (공백 구분, 선택)', isDense: true),
                ),
                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(err!, style: TextStyle(fontSize: 12, color: MistThemeExt.of(ctx).err)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
            FilledButton(
              onPressed: () async {
                try {
                  await widget.controller.addCustomAcp(
                    key: keyCtrl.text,
                    name: nameCtrl.text.isEmpty ? keyCtrl.text : nameCtrl.text,
                    command: cmdCtrl.text,
                    args: argsCtrl.text.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList(),
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                } catch (e) {
                  setDlgState(() => err = '$e');
                }
              },
              child: const Text('추가'),
            ),
          ],
        ),
      ),
    );
    keyCtrl.dispose();
    nameCtrl.dispose();
    cmdCtrl.dispose();
    argsCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final engines = widget.controller.engines;
        return DraggableScrollableSheet(
          initialChildSize: 0.78,
          minChildSize: 0.45,
          maxChildSize: 0.95,
          expand: false,
          builder: (context, scroll) => Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(color: ext.hairline, borderRadius: BorderRadius.circular(999)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 12, 10),
                child: Row(
                  children: [
                    const Text('Termux 엔진 제어', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    TextButton.icon(
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('커스텀 ACP'),
                      onPressed: _addCustomAcpDialog,
                    ),
                    IconButton(
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                      tooltip: 'Refresh engines',
                      onPressed: widget.controller.refreshAll,
                    ),
                  ],
                ),
              ),
              const Divider(),
              Expanded(
                child: ListView(
                  controller: scroll,
                  padding: const EdgeInsets.all(16),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: ext.cardFill,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: ext.hairline, width: 0.8),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.folder_outlined, size: 18, color: ext.muted),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: _cwdCtrl,
                              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                              decoration: const InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                hintText: '/sdcard/projects',
                                labelText: '기본 작업 폴더 (cwd)',
                              ),
                              onSubmitted: widget.controller.setDefaultCwd,
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              widget.controller.setDefaultCwd(_cwdCtrl.text);
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('작업 폴더 저장됨'), behavior: SnackBarBehavior.floating),
                              );
                            },
                            child: const Text('적용'),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    for (final eng in engines) _engineCard(context, eng, ext, scheme),
                    if (_logEngineId != null) ...[
                      const SizedBox(height: 12),
                      Container(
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
                                Text(
                                  'LOGS · $_logEngineId',
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: ext.faint),
                                ),
                                const Spacer(),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.refresh_rounded, size: 16),
                                  onPressed: () => _openLogs(_logEngineId!),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.close_rounded, size: 16),
                                  onPressed: () => setState(() => _logEngineId = null),
                                ),
                              ],
                            ),
                            if (_loadingLogs)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                              )
                            else
                              SelectableText(
                                _logs.isEmpty ? '(no logs yet)' : _logs.join('\n'),
                                style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, height: 1.4),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _engineCard(BuildContext context, EngineInfo eng, MistThemeExt ext, ColorScheme scheme) {
    final color = eng.isRunning
        ? ext.ok
        : eng.isStarting
            ? ext.warn
            : eng.status == 'error'
                ? ext.err
                : ext.faint;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ext.cardFill,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ext.hairline, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(width: 9, height: 9, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Text(eng.name, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(999)),
                child: Text(
                  eng.custom ? 'ACP · ${eng.status}' : 'P${eng.priority} · ${eng.status}',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
                ),
              ),
              const Spacer(),
              if (eng.pid != null)
                Text('PID ${eng.pid}', style: TextStyle(fontSize: 11, fontFamily: 'monospace', color: ext.faint)),
              if (eng.custom)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.delete_outline_rounded, size: 18, color: ext.err),
                  onPressed: () => widget.controller.removeCustomAcp(eng.id),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            eng.installed
                ? '${eng.protocol} · ${eng.binaryPath ?? 'ready'}'
                : '${eng.protocol} · Termux에 아직 설치되지 않음',
            style: TextStyle(fontSize: 12, color: ext.muted),
          ),
          if (eng.error != null && eng.error!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(eng.error!, style: TextStyle(fontSize: 12, color: ext.err)),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!eng.isRunning)
                FilledButton.icon(
                  icon: const Icon(Icons.play_arrow_rounded, size: 17),
                  label: const Text('시작'),
                  onPressed: widget.controller.engineActionBusy ? null : () => widget.controller.startEngine(eng.id),
                )
              else ...[
                OutlinedButton.icon(
                  icon: const Icon(Icons.stop_rounded, size: 17),
                  label: const Text('중지'),
                  onPressed: widget.controller.engineActionBusy ? null : () => widget.controller.stopEngine(eng.id),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.restart_alt_rounded, size: 17),
                  label: const Text('재시작'),
                  onPressed: widget.controller.engineActionBusy ? null : () => widget.controller.restartEngine(eng.id),
                ),
              ],
              OutlinedButton.icon(
                icon: const Icon(Icons.article_outlined, size: 16),
                label: const Text('로그'),
                onPressed: () => _openLogs(eng.id),
              ),
              if (eng.id == 'codex')
                PopupMenuButton<String>(
                  tooltip: 'Codex 권한 모드',
                  onSelected: (mode) => widget.controller.restartEngine('codex', mode: mode),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'read-only', child: Text('read-only (읽기 전용)')),
                    PopupMenuItem(value: 'auto', child: Text('auto (작업폴더 쓰기 + 승인)')),
                    PopupMenuItem(value: 'full-access', child: Text('full-access (자동 실행)')),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: scheme.primary.withValues(alpha: 0.45)),
                    ),
                    child: Text(
                      '모드: ${eng.mode ?? 'auto'}',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: scheme.primary),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
