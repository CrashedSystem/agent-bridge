import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';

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

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: ext.cardFill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ext.hairline, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() => _expanded = !_expanded),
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
                  Icon(
                    _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: 18,
                    color: ext.faint,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded)
            Container(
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
        ],
      ),
    );
  }
}
