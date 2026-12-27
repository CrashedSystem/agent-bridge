import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';

/// Fast zero-dependency markdown renderer for streaming agent messages.
/// Supports fenced code blocks (with copy), tables, blockquotes, headings,
/// ordered/unordered lists, horizontal rules, inline code, bold, and italic.
class FastMarkdownView extends StatelessWidget {
  const FastMarkdownView({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final blocks = _parseBlocks(text);
    if (blocks.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (int i = 0; i < blocks.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _buildBlock(context, blocks[i]),
        ],
      ],
    );
  }

  Widget _buildBlock(BuildContext context, _MdBlock block) {
    final theme = Theme.of(context);
    final ext = MistThemeExt.of(context);

    if (block.kind == _BlockKind.code) {
      final codeShape = RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: ext.hairline, width: 0.65),
      );
      return Container(
        width: double.infinity,
        decoration: ShapeDecoration(color: ext.codeFill, shape: codeShape),
        child: ClipRSuperellipse(
          borderRadius: BorderRadius.circular(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: ext.hairline, width: 0.6)),
                ),
                child: Row(
                  children: [
                    Text(
                      block.lang.isEmpty ? 'code' : block.lang,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: ext.faint,
                        fontFamily: 'monospace',
                      ),
                    ),
                    const Spacer(),
                    InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: block.content));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('코드 복사됨'),
                            duration: Duration(milliseconds: 1100),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.copy_rounded, size: 13, color: ext.muted),
                            const SizedBox(width: 4),
                            Text('복사', style: TextStyle(fontSize: 11, color: ext.muted)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.all(12),
                child: SelectableText(
                  block.content,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12.5,
                    height: 1.45,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (block.kind == _BlockKind.table && block.tableRows != null && block.tableRows!.isNotEmpty) {
      final rows = block.tableRows!;
      final colCount = rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);
      final tableShape = RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: ext.hairline, width: 0.65),
      );
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Container(
          decoration: ShapeDecoration(color: ext.cardFill, shape: tableShape),
          child: ClipRSuperellipse(
            borderRadius: BorderRadius.circular(16),
            child: Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              border: TableBorder.symmetric(inside: BorderSide(color: ext.hairline, width: 0.6)),
              children: [
                for (int r = 0; r < rows.length; r++)
                  TableRow(
                    decoration: r == 0 ? BoxDecoration(color: ext.codeFill) : null,
                    children: [
                      for (int c = 0; c < colCount; c++)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                          child: Text(
                            c < rows[r].length ? rows[r][c] : '',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: r == 0 ? FontWeight.w700 : FontWeight.w400,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      );
    }

    final lines = block.content.split('\n');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (int i = 0; i < lines.length; i++) ...[
          if (i > 0) const SizedBox(height: 4),
          _buildTextLine(context, lines[i]),
        ],
      ],
    );
  }

  Widget _buildTextLine(BuildContext context, String line) {
    final theme = Theme.of(context);
    final ext = MistThemeExt.of(context);
    final baseStyle = TextStyle(fontSize: 15, height: 1.52, color: theme.colorScheme.onSurface);

    if (RegExp(r'^[-*_]{3,}\s*$').hasMatch(line.trim())) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Divider(color: ext.hairline),
      );
    }
    if (line.startsWith('> ')) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 2),
        padding: const EdgeInsets.fromLTRB(12, 7, 10, 7),
        decoration: ShapeDecoration(
          color: ext.codeFill.withValues(alpha: 0.55),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: ext.hairline, width: 0.6),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 3,
              height: 18,
              margin: const EdgeInsets.only(top: 2, right: 9),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Expanded(
              child: SelectableText.rich(_inlineSpans(line.substring(2), baseStyle.copyWith(color: ext.muted), ext)),
            ),
          ],
        ),
      );
    }
    if (line.startsWith('### ')) {
      return SelectableText.rich(
        _inlineSpans(line.substring(4), baseStyle.copyWith(fontSize: 16, fontWeight: FontWeight.w700), ext),
      );
    }
    if (line.startsWith('## ')) {
      return SelectableText.rich(
        _inlineSpans(line.substring(3), baseStyle.copyWith(fontSize: 17.5, fontWeight: FontWeight.w700), ext),
      );
    }
    if (line.startsWith('# ')) {
      return SelectableText.rich(
        _inlineSpans(line.substring(2), baseStyle.copyWith(fontSize: 19, fontWeight: FontWeight.w700), ext),
      );
    }

    final bullet = RegExp(r'^(\s*[-*•]\s+)(.*)$').firstMatch(line);
    if (bullet != null) {
      return Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('•  ', style: baseStyle.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.w700)),
            Expanded(child: SelectableText.rich(_inlineSpans(bullet.group(2)!, baseStyle, ext))),
          ],
        ),
      );
    }

    final ordered = RegExp(r'^(\s*\d+\.\s+)(.*)$').firstMatch(line);
    if (ordered != null) {
      return Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(ordered.group(1)!.trimLeft(), style: baseStyle.copyWith(color: ext.muted, fontWeight: FontWeight.w600)),
            Expanded(child: SelectableText.rich(_inlineSpans(ordered.group(2)!, baseStyle, ext))),
          ],
        ),
      );
    }

    return SelectableText.rich(_inlineSpans(line, baseStyle, ext));
  }

  TextSpan _inlineSpans(String input, TextStyle base, MistThemeExt ext) {
    final spans = <InlineSpan>[];
    final tokenRe = RegExp(r'(`[^`]+`|\*\*[^*]+\*\*|\*[^*\s][^*]*\*)');
    int pos = 0;

    for (final m in tokenRe.allMatches(input)) {
      if (m.start > pos) {
        spans.add(TextSpan(text: input.substring(pos, m.start), style: base));
      }
      final tok = m.group(0)!;
      if (tok.startsWith('`') && tok.endsWith('`') && tok.length >= 2) {
        spans.add(
          TextSpan(
            text: ' ${tok.substring(1, tok.length - 1)} ',
            style: base.copyWith(
              fontFamily: 'monospace',
              fontSize: (base.fontSize ?? 15) - 1.5,
              backgroundColor: ext.codeFill,
            ),
          ),
        );
      } else if (tok.startsWith('**') && tok.endsWith('**') && tok.length >= 4) {
        spans.add(TextSpan(text: tok.substring(2, tok.length - 2), style: base.copyWith(fontWeight: FontWeight.w700)));
      } else if (tok.startsWith('*') && tok.endsWith('*') && tok.length >= 3) {
        spans.add(TextSpan(text: tok.substring(1, tok.length - 1), style: base.copyWith(fontStyle: FontStyle.italic)));
      }
      pos = m.end;
    }
    if (pos < input.length) {
      spans.add(TextSpan(text: input.substring(pos), style: base));
    }
    return TextSpan(children: spans, style: base);
  }

  List<_MdBlock> _parseBlocks(String raw) {
    final out = <_MdBlock>[];
    final lines = raw.split('\n');
    final textBuf = <String>[];
    bool inCode = false;
    String codeLang = '';
    final codeBuf = <String>[];

    void flushText() {
      if (textBuf.isEmpty) return;
      // Extract markdown tables if present
      final nonTable = <String>[];
      int i = 0;
      while (i < textBuf.length) {
        if (i + 1 < textBuf.length &&
            textBuf[i].contains('|') &&
            RegExp(r'^\s*\|?[\s:-]+\|[\s|:-]*$').hasMatch(textBuf[i + 1])) {
          final joined = nonTable.join('\n').trim();
          if (joined.isNotEmpty) out.add(_MdBlock.text(joined));
          nonTable.clear();

          final rows = <List<String>>[];
          List<String> splitRow(String l) {
            var t = l.trim();
            if (t.startsWith('|')) t = t.substring(1);
            if (t.endsWith('|')) t = t.substring(0, t.length - 1);
            return t.split('|').map((c) => c.trim()).toList();
          }

          rows.add(splitRow(textBuf[i]));
          i += 2; // skip separator
          while (i < textBuf.length && textBuf[i].contains('|')) {
            rows.add(splitRow(textBuf[i]));
            i++;
          }
          out.add(_MdBlock.table(rows));
        } else {
          nonTable.add(textBuf[i]);
          i++;
        }
      }
      final rem = nonTable.join('\n').trim();
      if (rem.isNotEmpty) out.add(_MdBlock.text(rem));
      textBuf.clear();
    }

    for (final line in lines) {
      if (line.trimLeft().startsWith('```')) {
        if (!inCode) {
          flushText();
          inCode = true;
          codeLang = line.trimLeft().substring(3).trim();
          codeBuf.clear();
        } else {
          out.add(_MdBlock.code(codeLang, codeBuf.join('\n')));
          inCode = false;
          codeLang = '';
          codeBuf.clear();
        }
      } else if (inCode) {
        codeBuf.add(line);
      } else {
        textBuf.add(line);
      }
    }
    if (inCode) {
      out.add(_MdBlock.code(codeLang, codeBuf.join('\n')));
    } else {
      flushText();
    }
    return out;
  }
}

enum _BlockKind { text, code, table }

class _MdBlock {
  const _MdBlock._(this.kind, this.lang, this.content, this.tableRows);
  factory _MdBlock.text(String c) => _MdBlock._(_BlockKind.text, '', c, null);
  factory _MdBlock.code(String lang, String c) => _MdBlock._(_BlockKind.code, lang, c, null);
  factory _MdBlock.table(List<List<String>> rows) => _MdBlock._(_BlockKind.table, '', '', rows);

  final _BlockKind kind;
  final String lang;
  final String content;
  final List<List<String>>? tableRows;
}
