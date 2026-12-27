import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/app_theme.dart';
import 'widgets/glass_bar.dart';

/// Model picker, permission mode selector, session actions (Fork/Compact/Rename),
/// and Usage / Turn Trajectory overview.
class ModelSheet extends StatefulWidget {
  const ModelSheet({super.key, required this.controller});

  final AppController controller;

  @override
  State<ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<ModelSheet> {
  final _searchCtrl = TextEditingController();
  final _customModelCtrl = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(() {
      final next = _searchCtrl.text.trim();
      if (next != _searchQuery) {
        setState(() => _searchQuery = next);
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _customModelCtrl.dispose();
    super.dispose();
  }

  List<ModelOption> _filterModels(List<ModelOption> all) {
    if (_searchQuery.isEmpty) return all;
    final q = _searchQuery.toLowerCase();
    return all
        .where((m) => m.name.toLowerCase().contains(q) || m.id.toLowerCase().contains(q))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final eng = ctrl.activeEngine;
        final sess = ctrl.activeSession;
        final usage = ctrl.sessionUsage;
        final toolCount = ctrl.messages.fold<int>(0, (sum, m) => sum + m.tools.length);
        final allModels = eng?.models ?? const <ModelOption>[];
        final filteredModels = _filterModels(allModels);
        final currentMode = sess?.mode ?? eng?.mode ?? 'auto';
        final currentModelId = sess?.model;

        return DraggableScrollableSheet(
          initialChildSize: 0.78,
          minChildSize: 0.48,
          maxChildSize: 0.94,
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
                        child: Icon(Icons.auto_awesome_rounded, size: 17, color: scheme.primary),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '${eng?.name ?? 'Agent'} 모델 · 세션 컨트롤',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: -0.2),
                        ),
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
                      // Usage & Trajectory summary
                      GlassSurface(
                        tier: GlassTier.card,
                        borderRadius: BorderRadius.circular(18),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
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
                        _sectionTitle('세션 작업', ext),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _actionPill(
                              context,
                              icon: Icons.call_split_rounded,
                              label: '분기 (Fork)',
                              onTap: () {
                                Navigator.pop(context);
                                ctrl.forkActiveSession();
                              },
                            ),
                            _actionPill(
                              context,
                              icon: Icons.compress_rounded,
                              label: '압축 (/compact)',
                              onTap: () {
                                Navigator.pop(context);
                                ctrl.compactActiveSession();
                              },
                            ),
                            _actionPill(
                              context,
                              icon: Icons.edit_outlined,
                              label: '이름 변경',
                              onTap: () => _renameSheet(context, sess.engine, sess.id, sess.title),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                      ],

                      // Permission / sandbox mode (Mist Glass stadium pills)
                      _sectionTitle('권한 / 실행 모드', ext),
                      const SizedBox(height: 8),
                      GlassSurface(
                        tier: GlassTier.card,
                        borderRadius: BorderRadius.circular(18),
                        padding: const EdgeInsets.all(6),
                        child: Row(
                          children: [
                            for (final (value, label) in const [
                              ('read-only', '읽기 전용'),
                              ('auto', '자동+승인'),
                              ('full-access', '전체 허용'),
                            ])
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 3),
                                  child: Material(
                                    color: currentMode == value
                                        ? scheme.primary.withValues(alpha: 0.16)
                                        : ext.quietChipFill,
                                    shape: const StadiumBorder(),
                                    clipBehavior: Clip.antiAlias,
                                    child: InkWell(
                                      customBorder: const StadiumBorder(),
                                      onTap: () {
                                        HapticFeedback.selectionClick();
                                        ctrl.setActiveMode(value);
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 9),
                                        child: Text(
                                          label,
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: currentMode == value ? FontWeight.w700 : FontWeight.w500,
                                            color: currentMode == value ? scheme.primary : ext.muted,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),

                      // Model selection header with count badge
                      Row(
                        children: [
                          _sectionTitle('모델 선택', ext),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: ShapeDecoration(
                              color: scheme.primary.withValues(alpha: 0.13),
                              shape: const StadiumBorder(),
                            ),
                            child: Text(
                              _searchQuery.isEmpty
                                  ? '${allModels.length}'
                                  : '${filteredModels.length} / ${allModels.length}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: scheme.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),

                      if (allModels.isNotEmpty) ...[
                        // Live model search field
                        TextField(
                          controller: _searchCtrl,
                          style: const TextStyle(fontSize: 13.5),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '모델 이름 또는 ID 검색...',
                            hintStyle: TextStyle(color: ext.faint, fontSize: 13.5),
                            prefixIcon: Icon(Icons.search_rounded, size: 18, color: ext.faint),
                            suffixIcon: _searchQuery.isNotEmpty
                                ? IconButton(
                                    icon: Icon(Icons.close_rounded, size: 16, color: ext.faint),
                                    onPressed: () => _searchCtrl.clear(),
                                  )
                                : null,
                            filled: true,
                            fillColor: ext.codeFill,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(color: ext.hairline, width: 0.8),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(color: scheme.primary, width: 1.2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        GlassSurface(
                          tier: GlassTier.card,
                          borderRadius: BorderRadius.circular(18),
                          child: filteredModels.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
                                  child: Text(
                                    '"$_searchQuery"와 일치하는 모델이 없습니다.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(fontSize: 13, color: ext.faint),
                                  ),
                                )
                              : ConstrainedBox(
                                  constraints: const BoxConstraints(maxHeight: 288),
                                  child: ListView.separated(
                                    shrinkWrap: true,
                                    padding: const EdgeInsets.symmetric(vertical: 4),
                                    itemCount: filteredModels.length,
                                    separatorBuilder: (_, _) => Divider(
                                      height: 1,
                                      indent: 14,
                                      endIndent: 14,
                                      color: ext.hairline.withValues(alpha: 0.65),
                                    ),
                                    itemBuilder: (context, idx) {
                                      final m = filteredModels[idx];
                                      final selected = currentModelId == m.id;
                                      return _modelRow(context, m, selected, ctrl, ext, scheme);
                                    },
                                  ),
                                ),
                        ),
                      ] else
                        GlassSurface(
                          tier: GlassTier.card,
                          borderRadius: BorderRadius.circular(16),
                          padding: const EdgeInsets.all(14),
                          child: Text(
                            '엔진이 시작되면 사용 가능한 모델 목록이 자동으로 표시됩니다.',
                            style: TextStyle(fontSize: 12.5, color: ext.faint, height: 1.4),
                          ),
                        ),
                      const SizedBox(height: 12),

                      // Direct custom model ID input
                      GlassSurface(
                        tier: GlassTier.card,
                        borderRadius: BorderRadius.circular(16),
                        padding: const EdgeInsets.all(10),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _customModelCtrl,
                                style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: '모델 ID 직접 입력 (예: gpt-5.3-codex)',
                                  hintStyle: TextStyle(color: ext.faint, fontSize: 12.5),
                                  filled: true,
                                  fillColor: ext.codeFill,
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: BorderSide(color: ext.hairline, width: 0.7),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: BorderSide(color: scheme.primary, width: 1.1),
                                  ),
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
                      ),

                      // Turn trajectory timeline
                      if (ctrl.messages.any((m) => m.tools.isNotEmpty)) ...[
                        const SizedBox(height: 18),
                        _sectionTitle('도구 실행 타임라인', ext),
                        const SizedBox(height: 8),
                        GlassSurface(
                          tier: GlassTier.card,
                          borderRadius: BorderRadius.circular(18),
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Column(
                            children: [
                              for (final m in ctrl.messages)
                                for (final t in m.tools)
                                  ListTile(
                                    dense: true,
                                    leading: Icon(
                                      t.status == 'error'
                                          ? Icons.error_outline_rounded
                                          : Icons.check_circle_outline_rounded,
                                      size: 17,
                                      color: t.status == 'error' ? ext.err : ext.ok,
                                    ),
                                    title: Text(
                                      t.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                                    ),
                                    subtitle: Text(
                                      '${t.name} · ${t.status}',
                                      style: TextStyle(fontSize: 11.5, color: ext.faint),
                                    ),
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

  Widget _modelRow(
    BuildContext context,
    ModelOption m,
    bool selected,
    AppController ctrl,
    MistThemeExt ext,
    ColorScheme scheme,
  ) {
    return Material(
      color: selected ? scheme.primary.withValues(alpha: 0.10) : Colors.transparent,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          ctrl.setActiveModel(m.id);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      m.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                        color: selected ? scheme.primary : scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      m.id,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        color: ext.faint,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: ShapeDecoration(
                    color: scheme.primary.withValues(alpha: 0.16),
                    shape: const StadiumBorder(),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.check_rounded, size: 13, color: scheme.primary),
                      const SizedBox(width: 3),
                      Text(
                        '선택됨',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: scheme.primary),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _actionPill(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final ext = MistThemeExt.of(context);
    return GlassSurface(
      tier: GlassTier.pill,
      stadium: true,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: ext.muted),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text, MistThemeExt ext) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        text,
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: ext.faint, letterSpacing: 0.2),
      ),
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

  Future<void> _renameSheet(BuildContext context, String engine, String sessionId, String current) async {
    final c = TextEditingController(text: current);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: MistSheetShell(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('세션 이름 변경', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              TextField(
                controller: c,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: '새 세션 이름',
                  filled: true,
                  fillColor: MistThemeExt.of(ctx).codeFill,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onSubmitted: (v) async {
                  if (v.trim().isNotEmpty) {
                    await widget.controller.renameSession(engine, sessionId, v.trim());
                  }
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
              const SizedBox(height: 14),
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
                        if (c.text.trim().isNotEmpty) {
                          await widget.controller.renameSession(engine, sessionId, c.text.trim());
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      child: const Text('저장'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    c.dispose();
  }
}
