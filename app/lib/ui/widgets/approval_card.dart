import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../theme/app_theme.dart';
import 'mist_motion.dart';

class ApprovalCard extends StatelessWidget {
  const ApprovalCard({
    super.key,
    required this.request,
    required this.onDecision,
  });

  final ApprovalRequest request;
  final void Function(String decision) onDecision;

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;

    return MistEnter(
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(14),
        decoration: ShapeDecoration(
          color: ext.cardFill,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: ext.warn.withValues(alpha: 0.48), width: 0.9),
          ),
        ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: ShapeDecoration(
                  color: ext.warn.withValues(alpha: 0.14),
                  shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(9)),
                ),
                child: Icon(Icons.shield_outlined, size: 16, color: ext.warn),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  request.title,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: ShapeDecoration(
                  color: ext.warn.withValues(alpha: 0.15),
                  shape: const StadiumBorder(),
                ),
                child: Text(
                  request.toolName,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: ext.warn),
                ),
              ),
            ],
          ),
          if (request.command.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 150),
              padding: const EdgeInsets.all(10),
              decoration: ShapeDecoration(
                color: ext.codeFill,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: ext.hairline, width: 0.65),
                ),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  request.command,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.4),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final opt in request.options)
                if (opt.id == 'deny' || opt.id == 'reject')
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: ext.err,
                      side: BorderSide(color: ext.err.withValues(alpha: 0.45)),
                    ),
                    onPressed: () => onDecision(opt.id),
                    child: Text(opt.label),
                  )
                else if (opt.id == 'allow_once' || opt.id == 'allow')
                  FilledButton(
                    onPressed: () => onDecision(opt.id),
                    child: Text(opt.label),
                  )
                else
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: scheme.primary,
                      side: BorderSide(color: scheme.primary.withValues(alpha: 0.4)),
                    ),
                    onPressed: () => onDecision(opt.id),
                    child: Text(opt.label),
                  ),
            ],
          ),
        ],
      ),
      ),
    );
  }
}
