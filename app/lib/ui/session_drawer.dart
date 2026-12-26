import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../theme/app_theme.dart';

class SessionDrawer extends StatefulWidget {
  const SessionDrawer({super.key, required this.controller});

  final AppController controller;

  @override
  State<SessionDrawer> createState() => _SessionDrawerState();
}

class _SessionDrawerState extends State<SessionDrawer> {
  String _filter = 'all';
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Drawer(
      backgroundColor: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        child: AnimatedBuilder(
          animation: widget.controller,
          builder: (context, _) {
            final q = _search.trim().toLowerCase();
            final filtered = widget.controller.sessions.where((s) {
              if (_filter != 'all' && s.engine != _filter) return false;
              if (q.isNotEmpty && !s.title.toLowerCase().contains(q) && !s.cwd.toLowerCase().contains(q)) {
                return false;
              }
              return true;
            }).toList();

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
                  child: Row(
                    children: [
                      const Text('세션', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                      const Spacer(),
                      FilledButton.icon(
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('새 대화'),
                        onPressed: () {
                          Navigator.pop(context);
                          widget.controller.createNewSession();
                        },
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                  child: TextField(
                    onChanged: (v) => setState(() => _search = v),
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      hintText: '세션 검색...',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  child: Row(
                    children: [
                      ChoiceChip(
                        label: const Text('전체'),
                        selected: _filter == 'all',
                        onSelected: (_) => setState(() => _filter = 'all'),
                      ),
                      const SizedBox(width: 6),
                      for (final eng in widget.controller.engines) ...[
                        ChoiceChip(
                          label: Text(eng.name),
                          selected: _filter == eng.id,
                          onSelected: (_) => setState(() => _filter = eng.id),
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
                const Divider(height: 12),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(child: Text('일치하는 대화가 없습니다', style: TextStyle(color: ext.faint, fontSize: 13.5)))
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          itemCount: filtered.length,
                          itemBuilder: (context, idx) {
                            final s = filtered[idx];
                            final selected =
                                s.engine == widget.controller.activeEngineId && s.id == widget.controller.activeSessionId;
                            return Container(
                              margin: const EdgeInsets.only(bottom: 4),
                              decoration: BoxDecoration(
                                color: selected ? scheme.primary.withValues(alpha: 0.12) : Colors.transparent,
                                borderRadius: BorderRadius.circular(12),
                                border: selected
                                    ? Border.all(color: scheme.primary.withValues(alpha: 0.35), width: 0.8)
                                    : null,
                              ),
                              child: ListTile(
                                dense: true,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                title: Text(
                                  s.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontWeight: selected ? FontWeight.w700 : FontWeight.w500, fontSize: 13.5),
                                ),
                                subtitle: Text(
                                  '${s.engine} · ${s.cwd}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11.5, color: ext.faint),
                                ),
                                trailing: s.busy
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(strokeWidth: 1.8, color: scheme.primary),
                                      )
                                    : PopupMenuButton<String>(
                                        iconSize: 18,
                                        onSelected: (act) {
                                          if (act == 'rename') {
                                            _rename(context, s.engine, s.id, s.title);
                                          } else if (act == 'delete') {
                                            widget.controller.deleteSession(s.engine, s.id);
                                          }
                                        },
                                        itemBuilder: (_) => const [
                                          PopupMenuItem(value: 'rename', child: Text('이름 변경')),
                                          PopupMenuItem(value: 'delete', child: Text('삭제')),
                                        ],
                                      ),
                                onTap: () {
                                  Navigator.pop(context);
                                  widget.controller.openSession(s.engine, s.id);
                                },
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _rename(BuildContext context, String engine, String id, String current) async {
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
              widget.controller.renameSession(engine, id, c.text);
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
