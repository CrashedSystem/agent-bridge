import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../theme/app_theme.dart';
import '../theme/palette.dart';

class SettingsSheet extends StatelessWidget {
  const SettingsSheet({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final creds = controller.credentials;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(color: ext.hairline, borderRadius: BorderRadius.circular(999)),
                ),
              ),
              const SizedBox(height: 16),
              const Text('설정', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 16),
              Text('테마', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: ext.muted)),
              const SizedBox(height: 8),
              SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(value: ThemeMode.system, label: Text('시스템')),
                  ButtonSegment(value: ThemeMode.light, label: Text('라이트')),
                  ButtonSegment(value: ThemeMode.dark, label: Text('다크')),
                ],
                selected: {controller.themeMode},
                onSelectionChanged: (s) => controller.setThemeMode(s.first),
              ),
              const SizedBox(height: 16),
              Text('강조색 (Mist Glass)', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: ext.muted)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final preset in AccentPreset.values)
                    ChoiceChip(
                      label: Text(preset.label),
                      avatar: CircleAvatar(
                        backgroundColor: Theme.of(context).brightness == Brightness.dark
                            ? preset.darkPrimary
                            : preset.lightPrimary,
                        radius: 6,
                      ),
                      selected: controller.accent == preset,
                      onSelected: (_) => controller.setAccent(preset),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('글래스 블러 효과'),
                subtitle: Text('저사양 기기에서 끄면 렌더링이 더 빨라집니다', style: TextStyle(fontSize: 12, color: ext.faint)),
                value: controller.glassBlur,
                onChanged: controller.setGlassBlur,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('스트리밍 중 백그라운드 유지 (FGS)'),
                subtitle: Text('Android 12+ 동결로 소켓이 끊기는 것을 방지합니다', style: TextStyle(fontSize: 12, color: ext.faint)),
                value: controller.keepAliveDuringTurn,
                onChanged: controller.setKeepAliveDuringTurn,
              ),
              const Divider(height: 24),
              if (creds != null)
                Text(
                  '연결: 127.0.0.1:${creds.port} · 토큰 ****${creds.token.substring(creds.token.length - 6)}',
                  style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: ext.muted),
                ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.key_rounded, size: 17),
                      label: const Text('토큰 회전'),
                      onPressed: () async {
                        await controller.rotateToken();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('새 토큰으로 회전 완료'), behavior: SnackBarBehavior.floating),
                          );
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(foregroundColor: ext.err),
                      icon: const Icon(Icons.logout_rounded, size: 17),
                      label: const Text('연결 초기화'),
                      onPressed: () async {
                        Navigator.pop(context);
                        await controller.disconnectAndReset();
                      },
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
}
