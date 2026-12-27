import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import 'mist_motion.dart';

class ThinkingCard extends StatefulWidget {
  const ThinkingCard({
    super.key,
    required this.text,
    required this.isStreaming,
  });

  final String text;
  final bool isStreaming;

  @override
  State<ThinkingCard> createState() => _ThinkingCardState();
}

class _ThinkingCardState extends State<ThinkingCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final primary = Theme.of(context).colorScheme.primary;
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
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                child: Row(
                  children: [
                    if (widget.isStreaming)
                      SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 1.8, color: primary),
                      )
                    else
                      Icon(Icons.auto_awesome_rounded, size: 15, color: ext.faint),
                    const SizedBox(width: 8),
                    Text(
                      widget.isStreaming ? 'Thinking...' : 'Reasoning',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: widget.isStreaming ? primary : ext.muted,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${widget.text.length} chars',
                      style: TextStyle(fontSize: 11, color: ext.faint),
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
                child: SelectableText(
                  widget.text,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.48,
                    color: ext.muted,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
