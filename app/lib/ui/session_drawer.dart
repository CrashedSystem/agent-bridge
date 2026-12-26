import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/app_theme.dart';
import 'widgets/glass_bar.dart';

class SessionDrawer extends StatefulWidget {
  const SessionDrawer({
    super.key,
    required this.controller,
    this.onOpenEngines,
    this.onOpenTerminal,
    this.onOpenSettings,
  });

  final AppController controller;
  final VoidCallback? onOpenEngines;
  final VoidCallback? onOpenTerminal;
  final VoidCallback? onOpenSettings;

  @override
  State<SessionDrawer> createState() => _SessionDrawerState();
}

class _SessionDrawerState extends State<SessionDrawer> {
  String? _engineFilter; // null = all
  bool _refreshing = false;

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    await widget.controller.refreshSessions();
    if (mounted) setState(() => _refreshing = false);
  }

  String _relativeTime(int ms) {
    final diff = DateTime.now().millisecondsSinceEpoch - ms;
    if (diff < 60 * 1000) return '방금';
    if (diff < 3600 * 1000) return '${diff ~/ 60000}분 전';
    if (diff < 86400 * 1000) return '${diff ~/ 3600000}시간 전';
    return '${diff ~/ 86400000}일 전';
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final ctrl = widget.controller;

    final filtered = _engineFilter == null
        ? ctrl.sessions
        : ctrl.sessions.where((s) => s.engine == _engineFilter).toList();

    return Drawer(
      backgroundColor: Colors.transparent,
      elevation: 0,
      width: 312,
      child: Padding(
        padding: const EdgeInsets.only(right: 6),
        child: GlassSurface(
          tier: GlassTier.sheet,
          borderRadius: const BorderRadius.horizontal(right: Radius.circular(28)),
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 12, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('대화 목록', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3)),
                            Text(
                              '${ctrl.sessions.length}개 세션',
                              style: TextStyle(fontSize: 12, color: ext.faint),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '세션 새로고침',
                        icon: _refreshing
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary),
                              )
                            : Icon(Icons.refresh_rounded, size: 20, color: ext.muted),
                        onPressed: _refreshing ? null : _refresh,
                      ),
                      FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          shape: const StadiumBorder(),
                        ),
                        icon: const Icon(Icons.add_rounded, size: 17),
                        label: const Text('새 대화', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                        onPressed: () async {
                          Navigator.pop(context);
                          await ctrl.createNewSession(engineId: _engineFilter ?? ctrl.activeEngineId);
                        },
                      ),
                    ],
                  ),
                ),

                // Engine filter pills
                SizedBox(
                  height: 34,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    children: [
                      _filterPill(context, label: '전체', selected: _engineFilter == null, onTap: () => setState(() => _engineFilter = null)),
                      for (final eng in ctrl.engines)
                        Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: _filterPill(
                            context,
                            label: eng.name,
                            dotColor: eng.isRunning ? ext.ok : ext.faint.withValues(alpha: 0.5),
                            selected: _engineFilter == eng.id,
                            onTap: () => setState(() => _engineFilter = eng.id),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                const Divider(height: 1),

                // Sessions list
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.forum_outlined, size: 34, color: ext.faint.withValues(alpha: 0.6)),
                                const SizedBox(height: 10),
                                Text(
                                  '표시할 세션이 없습니다',
                                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: ext.muted),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '엔진을 시작하거나 새로고침해 기존 대화를 불러올 수 있어요.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 12.5, color: ext.faint, height: 1.4),
                                ),
                                const SizedBox(height: 12),
                                OutlinedButton.icon(
                                  icon: const Icon(Icons.refresh_rounded, size: 16),
                                  label: const Text('기존 세션 다시 불러오기'),
                                  onPressed: _refresh,
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
                          itemCount: filtered.length,
                          itemBuilder: (_, idx) {
                            final s = filtered[idx];
                            final selected = s.engine == ctrl.activeEngineId && s.id == ctrl.activeSessionId;
                            return _sessionRow(context, s, selected);
                          },
                        ),
                ),

                // Bottom quick dock
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: _dockButton(
                          context,
                          icon: Icons.dns_outlined,
                          label: '엔진',
                          onTap: () {
                            Navigator.pop(context);
                            widget.onOpenEngines?.call();
                          },
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _dockButton(
                          context,
                          icon: Icons.terminal_rounded,
                          label: '터미널',
                          onTap: () {
                            Navigator.pop(context);
                            widget.onOpenTerminal?.call();
                          },
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _dockButton(
                          context,
                          icon: Icons.tune_rounded,
                          label: '설정',
                          onTap: () {
                            Navigator.pop(context);
                            widget.onOpenSettings?.call();
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterPill(
    BuildContext context, {
    required String label,
    Color? dotColor,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected ? scheme.primary.withValues(alpha: 0.16) : ext.quietChipFill,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dotColor != null) ...[
                Container(width: 6, height: 6, decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle)),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? scheme.primary : ext.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sessionRow(BuildContext context, SessionSummary s, bool selected) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final engLabel = widget.controller.engines.where((e) => e.id == s.engine).firstOrNull?.name ?? s.engine;

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? scheme.primary.withValues(alpha: 0.13) : Colors.transparent,
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            Navigator.pop(context);
            widget.controller.openSession(s.engine, s.id);
          },
          onLongPress: () => _showSessionMenu(context, s),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected ? scheme.primary : scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Text(engLabel, style: TextStyle(fontSize: 11.5, color: ext.faint, fontWeight: FontWeight.w600)),
                          Text(' · ${_relativeTime(s.updatedAt)}', style: TextStyle(fontSize: 11.5, color: ext.faint)),
                          if (s.busy) ...[
                            const SizedBox(width: 6),
                            Container(width: 6, height: 6, decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle)),
                          ],
                          if (s.pendingApprovalCount > 0) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                              decoration: ShapeDecoration(color: ext.warn.withValues(alpha: 0.18), shape: const StadiumBorder()),
                              child: Text('승인 ${s.pendingApprovalCount}', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: ext.warn)),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.more_horiz_rounded, size: 18, color: ext.faint),
                  onPressed: () => _showSessionMenu(context, s),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _dockButton(BuildContext context, {required IconData icon, required String label, required VoidCallback onTap}) {
    final ext = MistThemeExt.of(context);
    return Material(
      color: ext.quietChipFill,
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(14)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: ext.muted),
              const SizedBox(height: 3),
              Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: ext.muted)),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showSessionMenu(BuildContext context, SessionSummary s) async {
    final ext = MistThemeExt.of(context);
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => MistSheetShell(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            ListTile(
              leading: const Icon(Icons.edit_outlined, size: 20),
              title: const Text('제목 변경'),
              onTap: () {
                Navigator.pop(ctx);
                _showRenameSheet(context, s);
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, size: 20, color: ext.err),
              title: Text('세션 삭제 / 보관', style: TextStyle(color: ext.err)),
              onTap: () async {
                Navigator.pop(ctx);
                await widget.controller.deleteSession(s.engine, s.id);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showRenameSheet(BuildContext context, SessionSummary s) async {
    final tc = TextEditingController(text: s.title);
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
              const Text('세션 제목 변경', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              TextField(
                controller: tc,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: '새 제목',
                  filled: true,
                  fillColor: MistThemeExt.of(ctx).codeFill,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                ),
              ),
              const SizedBox(height: 14),
              FilledButton(
                onPressed: () async {
                  final next = tc.text.trim();
                  if (next.isNotEmpty) {
                    await widget.controller.renameSession(s.engine, s.id, next);
                  }
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                child: const Text('저장'),
              ),
            ],
          ),
        ),
      ),
    );
    tc.dispose();
  }
}
