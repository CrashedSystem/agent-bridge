import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/app_theme.dart';
import 'widgets/glass_bar.dart';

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

  Future<void> _addCustomAcpSheet() async {
    final keyCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final cmdCtrl = TextEditingController();
    final argsCtrl = TextEditingController();
    String? err;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final ext = MistThemeExt.of(ctx);
          final scheme = Theme.of(ctx).colorScheme;
          InputDecoration fieldDeco(String label) => InputDecoration(
                labelText: label,
                isDense: true,
                filled: true,
                fillColor: ext.codeFill,
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: ext.hairline, width: 0.8),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: scheme.primary, width: 1.2),
                ),
              );

          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
            child: MistSheetShell(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      '커스텀 ACP 에이전트 추가',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: -0.2),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final p in const [
                          ('claude', 'Claude Code', 'claude-agent-acp', ''),
                          ('agy', 'Antigravity', 'agy', 'acp'),
                          ('pi', 'Pi ACP', 'pi-acp', ''),
                        ])
                          MistPressable(
                            child: Material(
                              color: ext.quietChipFill,
                              shape: StadiumBorder(side: BorderSide(color: ext.hairline, width: 0.7)),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                customBorder: const StadiumBorder(),
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  keyCtrl.text = p.$1;
                                  nameCtrl.text = p.$2;
                                  cmdCtrl.text = p.$3;
                                  argsCtrl.text = p.$4;
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                                  child: Text(
                                    p.$2,
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: ext.muted),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    TextField(controller: keyCtrl, decoration: fieldDeco('ID (영문 소문자)')),
                    const SizedBox(height: 10),
                    TextField(controller: nameCtrl, decoration: fieldDeco('표시 이름')),
                    const SizedBox(height: 10),
                    TextField(
                      controller: cmdCtrl,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                      decoration: fieldDeco('실행 명령 (예: claude-agent-acp)'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: argsCtrl,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                      decoration: fieldDeco('인자 (공백 구분, 선택)'),
                    ),
                    if (err != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: ShapeDecoration(
                          color: ext.err.withValues(alpha: 0.12),
                          shape: RoundedSuperellipseBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: ext.err.withValues(alpha: 0.28), width: 0.7),
                          ),
                        ),
                        child: Text(err!, style: TextStyle(fontSize: 12, color: ext.err)),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('취소'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton(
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
                                setSheetState(() => err = '$e');
                              }
                            },
                            child: const Text('추가'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    keyCtrl.dispose();
    nameCtrl.dispose();
    cmdCtrl.dispose();
    argsCtrl.dispose();
  }

  Future<void> _showCodexModeSheet(BuildContext context, EngineInfo eng) async {
    final current = eng.mode ?? 'auto';
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) {
        final ext = MistThemeExt.of(ctx);
        final scheme = Theme.of(ctx).colorScheme;
        const modes = [
          ('read-only', '읽기 전용 (read-only)', '파일 읽기만 허용하고 수정/실행은 차단합니다.'),
          ('auto', '자동+승인 (auto)', '작업 폴더 쓰기 허용 · 민감한 명령은 승인을 요청합니다.'),
          ('full-access', '전체 허용 (full-access)', '승인 없이 명령과 파일 수정을 자동 실행합니다.'),
        ];

        return MistSheetShell(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Codex 권한 모드',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: -0.2),
              ),
              const SizedBox(height: 12),
              GlassSurface(
                tier: GlassTier.card,
                borderRadius: BorderRadius.circular(18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (int i = 0; i < modes.length; i++) ...[
                      if (i > 0) Divider(height: 1, indent: 14, endIndent: 14, color: ext.hairline),
                      _codexModeRow(ctx, modes[i], current == modes[i].$1, ext, scheme),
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

  Widget _codexModeRow(
    BuildContext ctx,
    (String, String, String) mode,
    bool selected,
    MistThemeExt ext,
    ColorScheme scheme,
  ) {
    return Material(
      color: selected ? scheme.primary.withValues(alpha: 0.10) : Colors.transparent,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          Navigator.pop(ctx);
          widget.controller.restartEngine('codex', mode: mode.$1);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      mode.$2,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                        color: selected ? scheme.primary : scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(mode.$3, style: TextStyle(fontSize: 12, color: ext.faint)),
                  ],
                ),
              ),
              if (selected)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: ShapeDecoration(
                    color: scheme.primary.withValues(alpha: 0.16),
                    shape: const StadiumBorder(),
                  ),
                  child: Icon(Icons.check_rounded, size: 14, color: scheme.primary),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final engines = widget.controller.engines;
        return DraggableScrollableSheet(
          initialChildSize: 0.78,
          minChildSize: 0.45,
          maxChildSize: 0.95,
          expand: false,
          builder: (context, scroll) => Padding(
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
                  padding: const EdgeInsets.fromLTRB(20, 14, 12, 10),
                  child: Row(
                    children: [
                      const Text(
                        'Termux 엔진 제어',
                        style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700, letterSpacing: -0.2),
                      ),
                      const Spacer(),
                      GlassSurface(
                        tier: GlassTier.pill,
                        stadium: true,
                        onTap: _addCustomAcpSheet,
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.add_rounded, size: 16, color: scheme.primary),
                            const SizedBox(width: 4),
                            Text(
                              '커스텀 ACP',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: scheme.primary),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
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
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                    children: [
                      GlassSurface(
                        tier: GlassTier.card,
                        borderRadius: BorderRadius.circular(18),
                        padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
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
                            FilledButton(
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                minimumSize: Size.zero,
                              ),
                              onPressed: () {
                                widget.controller.setDefaultCwd(_cwdCtrl.text);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('작업 폴더 저장됨')),
                                );
                              },
                              child: const Text('적용', style: TextStyle(fontSize: 12.5)),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      for (final eng in engines) _engineCard(context, eng, ext, scheme),
                      if (_logEngineId != null) ...[
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: ShapeDecoration(
                            color: ext.codeFill,
                            shape: RoundedSuperellipseBorder(
                              borderRadius: BorderRadius.circular(18),
                              side: BorderSide(color: ext.hairline, width: 0.7),
                            ),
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

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GlassSurface(
        tier: GlassTier.card,
        borderRadius: BorderRadius.circular(18),
        padding: const EdgeInsets.all(14),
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
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: ShapeDecoration(
                    color: color.withValues(alpha: 0.14),
                    shape: const StadiumBorder(),
                  ),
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
              crossAxisAlignment: WrapCrossAlignment.center,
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
                  MistPressable(
                    child: Material(
                      color: scheme.primary.withValues(alpha: 0.12),
                      shape: StadiumBorder(
                        side: BorderSide(color: scheme.primary.withValues(alpha: 0.35), width: 0.8),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        customBorder: const StadiumBorder(),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          _showCodexModeSheet(context, eng);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '모드: ${eng.mode ?? 'auto'}',
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: scheme.primary),
                              ),
                              const SizedBox(width: 2),
                              Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: scheme.primary),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
