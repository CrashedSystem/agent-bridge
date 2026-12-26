import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../theme/app_theme.dart';

/// Model picker, permission mode selector, session actions (Fork/Compact/Rename),
/// and Usage / Turn Trajectory overview.
class ModelSheet extends StatefulWidget {
  const ModelSheet({super.key, required this.controller});

  final AppController controller;

  @override
  State<ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<ModelSheet> {
  final _customModelCtrl = TextEditingController();

  @override
  void dispose() {
    _customModelCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final eng = ctrl.activeEngine;
        final sess = ctrl.activeSession;
        final usage = ctrl.sessionUsage;
        final toolCount = ctrl.messages.fold<int>(0, (sum, m) => sum + m.tools.length);

        return DraggableScrollableSheet(
          initialChildSize: 0.72,
          minChildSize: 0.45,
          maxChildSize: 0.92,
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
                padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
                child: Row(
                  children: [
                    Icon(Icons.auto_awesome_rounded, size: 19, color: scheme.primary),
                    const SizedBox(width: 8),
                    Text(
                      '${eng?.name ?? 'Agent'} 모델 · 세션 컨트롤',
                      style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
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
                    // Usage & Trajectory summary
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: ext.cardFill,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: ext.hairline, width: 0.8),
                      ),
                      child: Row(
                        children: [
                          _metric('메시지', '${ctrl.messages.length}', ext),
                          _metric('도구 호출', '$toolCount', ext),
                          _metric(
                            '토큰',
                            usage?.used != null
                                ? '${usage!.used}'
                                : usage?.inputTokens != null
                                    ? '${(usage!.inputTokens ?? 0) + (usage.outputTokens ?? 0)}'
                                    : '-',
                            ext,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Session actions (Fork / Compact / Rename)
                    if (sess != null) ...[
                      Text('세션 작업', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: ext.muted)),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            icon: const Icon(Icons.call_split_rounded, size: 16),
                            label: const Text('분기 (Fork)'),
                            onPressed: () {
                              Navigator.pop(context);
                              ctrl.forkActiveSession();
                            },
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.compress_rounded, size: 16),
                            label: const Text('압축 (/compact)'),
                            onPressed: () {
                              Navigator.pop(context);
                              ctrl.compactActiveSession();
                            },
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.edit_outlined, size: 16),
                            label: const Text('이름 변경'),
                            onPressed: () => _renameDialog(context, sess.engine, sess.id, sess.title),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                    ],

                    // Permission / sandbox mode
                    Text('권한 / 실행 모드', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: ext.muted)),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'read-only', label: Text('읽기 전용')),
                        ButtonSegment(value: 'auto', label: Text('자동+승인')),
                        ButtonSegment(value: 'full-access', label: Text('전체 허용')),
                      ],
                      selected: {sess?.mode ?? eng?.mode ?? 'auto'},
                      onSelectionChanged: (s) => ctrl.setActiveMode(s.first),
                    ),
                    const SizedBox(height: 18),

                    // Model selection
                    Text('모델 선택', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: ext.muted)),
                    const SizedBox(height: 8),
                    if (eng != null && eng.models.isNotEmpty)
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final m in eng.models)
                            ChoiceChip(
                              label: Text(m.name),
                              selected: sess?.model == m.id,
                              onSelected: (_) => ctrl.setActiveModel(m.id),
                            ),
                        ],
                      )
                    else
                      Text(
                        '엔진이 시작되면 사용 가능한 모델 목록이 자동으로 표시됩니다.',
                        style: TextStyle(fontSize: 12.5, color: ext.faint),
                      ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _customModelCtrl,
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: '모델 ID 직접 입력 (예: gpt-5.3-codex)',
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            onSubmitted: (v) {
                              if (v.trim().isNotEmpty) {
                                ctrl.setActiveModel(v.trim());
                                _customModelCtrl.clear();
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: () {
                            if (_customModelCtrl.text.trim().isNotEmpty) {
                              ctrl.setActiveModel(_customModelCtrl.text.trim());
                              _customModelCtrl.clear();
                            }
                          },
                          child: const Text('적용'),
                        ),
                      ],
                    ),

                    // Turn trajectory timeline
                    if (ctrl.messages.any((m) => m.tools.isNotEmpty)) ...[
                      const SizedBox(height: 20),
                      Text('도구 실행 타임라인', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: ext.muted)),
                      const SizedBox(height: 8),
                      for (final m in ctrl.messages)
                        for (final t in m.tools)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              t.status == 'error' ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
                              size: 17,
                              color: t.status == 'error' ? ext.err : ext.ok,
                            ),
                            title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                            subtitle: Text('${t.name} · ${t.status}', style: TextStyle(fontSize: 11.5, color: ext.faint)),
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

  Widget _metric(String label, String value, MistThemeExt ext) {
    return Expanded(
      child: Column(
        children: [
          Text(value, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(fontSize: 11.5, color: ext.faint)),
        ],
      ),
    );
  }

  Future<void> _renameDialog(BuildContext context, String engine, String sessionId, String current) async {
    final c = TextEditingController(text: current);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('세션 이름 변경'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: InputDecoration(border: OutlineInputBorder(borderRadius: BorderRadius.circular(12))),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
          FilledButton(
            onPressed: () {
              widget.controller.renameSession(engine, sessionId, c.text);
              Navigator.pop(ctx);
            },
            child: const Text('저장'),
          ),
        ],
      ),
    );
    c.dispose();
  }
}
