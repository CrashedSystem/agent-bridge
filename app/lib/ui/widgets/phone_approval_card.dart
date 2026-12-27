import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/platform_bridge.dart';
import '../../theme/app_theme.dart';
import 'glass_bar.dart';
import 'mist_motion.dart';

/// Native SafetyGate confirmation card for Shizuku background device actions.
/// Offers `1회 허용` (`allow_once`), `이번 턴 허용` (`allow_turn`), and `취소` (`cancel`)
/// with a live 30-second countdown.
class PhoneApprovalCard extends StatefulWidget {
  const PhoneApprovalCard({
    super.key,
    required this.request,
    required this.onChoice,
  });

  final PhoneApprovalRequest request;
  final void Function(String choice) onChoice;

  @override
  State<PhoneApprovalCard> createState() => _PhoneApprovalCardState();
}

class _PhoneApprovalCardState extends State<PhoneApprovalCard> {
  Timer? _tick;
  late int _remainingSec;

  @override
  void initState() {
    super.initState();
    _remainingSec = _computeRemainingSec();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = _computeRemainingSec();
      if (next != _remainingSec) {
        setState(() => _remainingSec = next);
      }
      if (next <= 0) {
        _tick?.cancel();
      }
    });
  }

  int _computeRemainingSec() {
    final elapsed = DateTime.now().millisecondsSinceEpoch - widget.request.receivedAtMs;
    final leftMs = (widget.request.timeoutMs - elapsed).clamp(0, widget.request.timeoutMs);
    return (leftMs / 1000).ceil();
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final req = widget.request;

    return MistEnter(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: GlassSurface(
          tier: GlassTier.sheet,
          borderRadius: BorderRadius.circular(20),
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: ShapeDecoration(
                      color: ext.warn.withValues(alpha: 0.16),
                      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(9)),
                    ),
                    child: Icon(Icons.shield_outlined, size: 16, color: ext.warn),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          req.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: scheme.onSurface),
                        ),
                        if (req.packageName.isNotEmpty)
                          Text(
                            req.packageName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontFamily: 'monospace', fontSize: 11, color: ext.faint),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: ShapeDecoration(
                      color: ext.warn.withValues(alpha: 0.14),
                      shape: const StadiumBorder(),
                    ),
                    child: Text(
                      '${_remainingSec}s',
                      style: TextStyle(fontFamily: 'monospace', fontSize: 11, fontWeight: FontWeight.w700, color: ext.warn),
                    ),
                  ),
                ],
              ),
              if (req.detail.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  req.detail,
                  style: TextStyle(fontSize: 12.5, color: ext.muted, height: 1.4),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () => widget.onChoice('allow_once'),
                      child: const Text('1회 허용', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () => widget.onChoice('allow_turn'),
                      child: const Text('이번 턴 허용', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                    ),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                      minimumSize: Size.zero,
                      foregroundColor: ext.err,
                    ),
                    onPressed: () => widget.onChoice('cancel'),
                    child: const Text('취소', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
