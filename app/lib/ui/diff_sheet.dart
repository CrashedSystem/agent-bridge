import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// Syntax-colored Unified Diff Viewer sheet (red/green +/- hunk highlights).
class DiffSheet extends StatelessWidget {
  const DiffSheet({super.key, required this.diff, this.title = '변경된 Diff'});

  final String diff;
  final String title;

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final lines = diff.split('\n');

    return DraggableScrollableSheet(
      initialChildSize: 0.82,
      minChildSize: 0.45,
      maxChildSize: 0.96,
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
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 10),
            child: Row(
              children: [
                Icon(Icons.difference_outlined, size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(title, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
                ),
                IconButton(
                  icon: const Icon(Icons.copy_rounded, size: 19),
                  tooltip: 'Diff 복사',
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: diff));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Diff 복사됨'), behavior: SnackBarBehavior.floating),
                    );
                  },
                ),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            child: ListView.builder(
              controller: scroll,
              padding: const EdgeInsets.all(12),
              itemCount: lines.length,
              itemBuilder: (_, idx) {
                final line = lines[idx];
                Color? bg;
                Color fg = scheme.onSurface;
                FontWeight weight = FontWeight.w400;

                if (line.startsWith('+++') || line.startsWith('---') || line.startsWith('diff --git')) {
                  bg = ext.codeFill;
                  fg = scheme.primary;
                  weight = FontWeight.w700;
                } else if (line.startsWith('@@')) {
                  bg = scheme.primary.withValues(alpha: 0.12);
                  fg = scheme.primary;
                  weight = FontWeight.w600;
                } else if (line.startsWith('+')) {
                  bg = ext.ok.withValues(alpha: 0.14);
                  fg = ext.ok;
                } else if (line.startsWith('-')) {
                  bg = ext.err.withValues(alpha: 0.14);
                  fg = ext.err;
                }

                return Container(
                  width: double.infinity,
                  color: bg,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
                  child: SelectableText(
                    line.isEmpty ? ' ' : line,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      height: 1.4,
                      color: fg,
                      fontWeight: weight,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
