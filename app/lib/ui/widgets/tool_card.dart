import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../theme/app_theme.dart';
import '../diff_sheet.dart';
import 'mist_motion.dart';

class ToolCard extends StatefulWidget {
  const ToolCard({super.key, required this.tool});

  final ToolCallItem tool;

  @override
  State<ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends State<ToolCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final t = widget.tool;
    final running = t.status == 'running' || t.status == 'in_progress';
    final failed = t.status == 'error' || t.status == 'failed';
    final statusColor = running
        ? Theme.of(context).colorScheme.primary
        : failed
            ? ext.err
            : ext.ok;
    final cardShape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: ext.hairline, width: 0.65),
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: ShapeDecoration(color: ext.cardFill, shape: cardShape),
      child: Material(
        type: MaterialType.transparency,
        shape: cardShape,
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() => _expanded = !_expanded);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  children: [
                    if (running)
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 1.8, color: statusColor),
                      )
                    else
                      Icon(
                        failed ? Icons.error_outline_rounded : Icons.terminal_rounded,
                        size: 16,
                        color: statusColor,
                      ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        t.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: ShapeDecoration(
                        color: statusColor.withValues(alpha: 0.14),
                        shape: const StadiumBorder(),
                      ),
                      child: Text(
                        t.status,
                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: statusColor),
                      ),
                    ),
                    const SizedBox(width: 4),
                    MistChevron(expanded: _expanded, color: ext.faint),
                  ],
                ),
              ),
            ),
            MistCollapsible(
              expanded: _expanded,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (t.input.isNotEmpty) ...[
                      Text('INPUT', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: ext.faint)),
                      const SizedBox(height: 4),
                      _monoBox(ext, t.input),
                    ],
                    if (t.output.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text('OUTPUT', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: ext.faint)),
                      const SizedBox(height: 4),
                      _monoBox(ext, t.output),
                    ],
                    if (t.diff != null && t.diff!.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.difference_outlined, size: 16),
                          label: const Text('컬러 Diff 전체 보기'),
                          onPressed: () {
                            showModalBottomSheet<void>(
                              context: context,
                              isScrollControlled: true,
                              sheetAnimationStyle: MistMotion.sheetAnimationStyle,
                              builder: (_) => DiffSheet(diff: t.diff!, title: t.title),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _monoBox(MistThemeExt ext, String text) {
    return Container(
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
        text.length > 4000 ? '${text.substring(0, 4000)}\n…(truncated)' : text,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, height: 1.4),
      ),
    );
  }
}
