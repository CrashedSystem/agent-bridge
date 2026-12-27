import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../theme/app_theme.dart';
import '../theme/palette.dart';
import 'widgets/glass_bar.dart';
import 'widgets/mist_motion.dart';

class SettingsSheet extends StatefulWidget {
  const SettingsSheet({super.key, required this.controller});

  final AppController controller;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  late final TextEditingController _cwdCtrl;

  @override
  void initState() {
    super.initState();
    _cwdCtrl = TextEditingController(text: widget.controller.defaultCwd);
    widget.controller.refreshPhoneStatus();
  }

  @override
  void dispose() {
    _cwdCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final creds = ctrl.credentials;

        return MistSheetShell(
          padding: EdgeInsets.fromLTRB(20, 10, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('설정', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3)),
                const SizedBox(height: 16),

                // ── Notifications Section ─────────────────────────────────
                _sectionTitle(context, '알림'),
                const SizedBox(height: 8),
                GlassSurface(
                  tier: GlassTier.card,
                  borderRadius: BorderRadius.circular(18),
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    children: [
                      if (!ctrl.notificationPermissionGranted)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
                          child: Row(
                            children: [
                              Icon(Icons.notifications_off_outlined, size: 18, color: ext.warn),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Android 알림 권한이 꺼져 있어요.',
                                  style: TextStyle(fontSize: 13, color: ext.warn, fontWeight: FontWeight.w600),
                                ),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                                  minimumSize: Size.zero,
                                ),
                                onPressed: () async {
                                  final ok = await ctrl.requestNotificationPermission();
                                  if (!ok) await ctrl.platform.openNotificationSettings();
                                },
                                child: const Text('권한 허용', style: TextStyle(fontSize: 12.5)),
                              ),
                            ],
                          ),
                        ),
                      SwitchListTile(
                        title: const Text('응답 완료 · 오류 알림', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                        subtitle: Text('백그라운드나 다른 세션에서 응답이 끝나면 알립니다.', style: TextStyle(fontSize: 12, color: ext.faint)),
                        value: ctrl.notifyOnTurnComplete,
                        onChanged: ctrl.setNotifyOnTurnComplete,
                      ),
                      const Divider(indent: 16, endIndent: 16),
                      SwitchListTile(
                        title: const Text('도구 승인 요청 알림 (긴급)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                        subtitle: Text('명령 실행이나 파일 수정 승인이 필요할 때 상단 배너로 알립니다.', style: TextStyle(fontSize: 12, color: ext.faint)),
                        value: ctrl.notifyOnApproval,
                        onChanged: ctrl.setNotifyOnApproval,
                      ),
                      const Divider(indent: 16, endIndent: 16),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.notifications_active_outlined, size: 16),
                                label: const Text('테스트 알림'),
                                onPressed: ctrl.sendTestNotification,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.settings_outlined, size: 16),
                                label: const Text('시스템 알림 설정'),
                                onPressed: () => ctrl.platform.openNotificationSettings(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                // ── Shizuku Background Device Control Section ──────────────
                _sectionTitle(context, '백그라운드 기기 제어 (Shizuku)'),
                const SizedBox(height: 8),
                GlassSurface(
                  tier: GlassTier.card,
                  borderRadius: BorderRadius.circular(18),
                  padding: const EdgeInsets.all(14),
                  child: _shizukuSection(context, ctrl),
                ),
                const SizedBox(height: 18),

                // ── Appearance Section ────────────────────────────────────
                _sectionTitle(context, '화면 스타일'),
                const SizedBox(height: 8),
                GlassSurface(
                  tier: GlassTier.card,
                  borderRadius: BorderRadius.circular(18),
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          for (final (mode, label) in const [
                            (ThemeMode.system, '시스템'),
                            (ThemeMode.light, '라이트'),
                            (ThemeMode.dark, '다크'),
                          ])
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 3),
                                child: MistPressable(
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 220),
                                    curve: MistMotion.smoothOut,
                                    decoration: ShapeDecoration(
                                      color: ctrl.themeMode == mode ? scheme.primary.withValues(alpha: 0.16) : ext.quietChipFill,
                                      shape: const StadiumBorder(),
                                    ),
                                    child: Material(
                                      type: MaterialType.transparency,
                                      shape: const StadiumBorder(),
                                      clipBehavior: Clip.antiAlias,
                                      child: InkWell(
                                        onTap: () {
                                          HapticFeedback.selectionClick();
                                          ctrl.setThemeMode(mode);
                                        },
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(vertical: 9),
                                          child: Text(
                                            label,
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: ctrl.themeMode == mode ? FontWeight.w700 : FontWeight.w500,
                                              color: ctrl.themeMode == mode ? scheme.primary : ext.muted,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          for (final p in AccentPreset.values)
                            MistPressable(
                              pressedScale: 0.92,
                              child: GestureDetector(
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  ctrl.setAccent(p);
                                },
                                child: Column(
                                  children: [
                                    AnimatedContainer(
                                      duration: const Duration(milliseconds: 220),
                                      curve: MistMotion.smoothOut,
                                      width: 34,
                                      height: 34,
                                      decoration: BoxDecoration(
                                        color: dark ? p.darkPrimary : p.lightPrimary,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: ctrl.accent == p ? scheme.onSurface : Colors.transparent,
                                          width: 2.2,
                                        ),
                                      ),
                                      child: AnimatedSwitcher(
                                        duration: const Duration(milliseconds: 180),
                                        switchInCurve: MistMotion.smoothOut,
                                        child: ctrl.accent == p
                                            ? Icon(Icons.check_rounded, key: const ValueKey('check'), size: 17, color: dark ? p.onDarkPrimary : Colors.white)
                                            : const SizedBox.shrink(key: ValueKey('empty')),
                                      ),
                                    ),
                                  const SizedBox(height: 5),
                                  Text(
                                    p.label.split(' ').last,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: ctrl.accent == p ? FontWeight.w700 : FontWeight.w400,
                                      color: ctrl.accent == p ? scheme.onSurface : ext.faint,
                                    ),
                                  ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      const Divider(),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Mist Glass 블러', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                        subtitle: Text('반투명 유리 효과 사용', style: TextStyle(fontSize: 12, color: ext.faint)),
                        value: ctrl.glassBlur,
                        onChanged: ctrl.setGlassBlur,
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('백그라운드 연결 유지 (FGS)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                        subtitle: Text('생성 중 Android App Freezer로 WebSocket이 멈추지 않게 보호', style: TextStyle(fontSize: 12, color: ext.faint)),
                        value: ctrl.keepAliveDuringTurn,
                        onChanged: ctrl.setKeepAliveDuringTurn,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                // ── Workspace & Broker Section ────────────────────────────
                _sectionTitle(context, '워크스페이스 및 브로커'),
                const SizedBox(height: 8),
                GlassSurface(
                  tier: GlassTier.card,
                  borderRadius: BorderRadius.circular(18),
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _cwdCtrl,
                              style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                              decoration: InputDecoration(
                                isDense: true,
                                labelText: '기본 작업 디렉토리',
                                filled: true,
                                fillColor: ext.codeFill,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: () {
                              ctrl.setDefaultCwd(_cwdCtrl.text);
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('기본 작업 디렉토리가 저장되었습니다')),
                              );
                            },
                            child: const Text('적용'),
                          ),
                        ],
                      ),
                      if (creds != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Termux Broker · ${creds.host}:${creds.port}',
                          style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: ext.faint),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.key_rounded, size: 16),
                              label: const Text('토큰 재발급'),
                              onPressed: () async {
                                await ctrl.rotateToken();
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('브로커 토큰이 새로 발급되었습니다')),
                                  );
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              icon: Icon(Icons.logout_rounded, size: 16, color: ext.err),
                              label: Text('연결 해제', style: TextStyle(color: ext.err)),
                              onPressed: () async {
                                Navigator.pop(context);
                                await ctrl.disconnectAndReset();
                              },
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _shizukuSection(BuildContext context, AppController ctrl) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final st = ctrl.phoneStatus;
    final statusColor = st == null
        ? ext.faint
        : st.ready
            ? ext.ok
            : st.binderAlive
                ? ext.warn
                : ext.faint;
    final badgeText = st == null
        ? '확인 중'
        : !st.android14Supported
            ? 'API ${st.sdkInt} 미지원'
            : st.ready
                ? (st.serviceBound ? '연결됨' : '준비됨')
                : st.binderAlive
                    ? '권한 필요'
                    : '미실행';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                st?.suiDetected == true ? 'Sui · 가상 디스플레이' : 'Shizuku · 가상 디스플레이',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: scheme.onSurface),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: ShapeDecoration(
                color: statusColor.withValues(alpha: 0.14),
                shape: const StadiumBorder(),
              ),
              child: Text(
                badgeText,
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: statusColor),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          st?.detail ?? 'Android 14+ 기기에서 Shizuku 권한을 허용하면 메인 화면 방해 없이 AI가 백그라운드 앱을 조작할 수 있습니다.',
          style: TextStyle(fontSize: 12, color: ext.faint, height: 1.4),
        ),
        if (ctrl.lastPhoneProbeMessage != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: ShapeDecoration(
              color: ext.codeFill,
              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: Text(
              ctrl.lastPhoneProbeMessage!,
              style: TextStyle(fontFamily: 'monospace', fontSize: 11.5, color: scheme.onSurface),
            ),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (st != null && st.shizukuInstalled && !st.binderAlive)
              FilledButton.icon(
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('Shizuku 앱 열기'),
                onPressed: ctrl.phoneActionBusy ? null : () => ctrl.platform.openShizukuApp(),
              ),
            if (st != null && st.binderAlive && !st.permissionGranted)
              FilledButton.icon(
                icon: const Icon(Icons.verified_user_outlined, size: 16),
                label: const Text('Shizuku 권한 허용'),
                onPressed: ctrl.phoneActionBusy ? null : () => ctrl.requestShizukuPermission(),
              ),
            OutlinedButton.icon(
              icon: ctrl.phoneActionBusy
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 1.8, color: scheme.primary),
                    )
                  : const Icon(Icons.radar_rounded, size: 16),
              label: const Text('연결 점검 (probe)'),
              onPressed: ctrl.phoneActionBusy ? null : () => ctrl.probePhoneDisplay(),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('상태 새로고침'),
              onPressed: ctrl.phoneActionBusy ? null : () => ctrl.refreshPhoneStatus(),
            ),
            if (st != null && (st.serviceBound || st.activeOwners > 0))
              OutlinedButton.icon(
                icon: Icon(Icons.stop_circle_outlined, size: 16, color: ext.err),
                label: Text('디스플레이 해제', style: TextStyle(color: ext.err)),
                onPressed: ctrl.phoneActionBusy ? null : () => ctrl.releasePhoneDisplays(),
              ),
          ],
        ),
      ],
    );
  }

  Widget _sectionTitle(BuildContext context, String text) {
    final ext = MistThemeExt.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        text,
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: ext.faint, letterSpacing: 0.2),
      ),
    );
  }
}
