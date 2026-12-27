import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../theme/app_theme.dart';
import 'mist_motion.dart';

class PlanCard extends StatefulWidget {
  const PlanCard({super.key, required this.items});

  final List<PlanItem> items;

  @override
  State<PlanCard> createState() => _PlanCardState();
}

class _PlanCardState extends State<PlanCard> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final doneCount = widget.items.where((i) => i.status == 'completed').length;
    final cardShape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(18),
      side: BorderSide(color: ext.hairline, width: 0.65),
    );

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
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
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Icon(Icons.checklist_rounded, size: 16, color: scheme.primary),
                    const SizedBox(width: 8),
                    Text(
                      '실행 계획 ($doneCount/${widget.items.length})',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    const Spacer(),
                    MistChevron(expanded: _expanded, color: ext.faint),
                  ],
                ),
              ),
            ),
            MistCollapsible(
              expanded: _expanded,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final item in widget.items)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (item.status == 'completed')
                              Icon(Icons.check_circle_rounded, size: 15, color: ext.ok)
                            else if (item.status == 'in_progress')
                              SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 1.8, color: scheme.primary),
                              )
                            else
                              Icon(Icons.radio_button_unchecked_rounded, size: 15, color: ext.faint),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                item.content,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 1.35,
                                  color: item.status == 'completed' ? ext.faint : null,
                                  decoration: item.status == 'completed' ? TextDecoration.lineThrough : null,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
