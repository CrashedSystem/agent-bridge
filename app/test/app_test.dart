import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:agent_bridge/core/app_controller.dart';
import 'package:agent_bridge/core/broker_boot.dart';
import 'package:agent_bridge/core/models.dart';
import 'package:agent_bridge/main.dart';
import 'package:agent_bridge/theme/app_theme.dart';
import 'package:agent_bridge/theme/palette.dart';
import 'package:agent_bridge/ui/diff_sheet.dart';

void main() {
  group('BrokerCredentials security validation', () {
    final validToken = 'a' * 64;
    final now = DateTime.fromMillisecondsSinceEpoch(1766760000 * 1000);

    test('accepts valid 127.0.0.1 beacon within TTL', () {
      final creds = BrokerCredentials.tryParseBeacon(
        {'host': '127.0.0.1', 'port': 18791, 'token': validToken, 'ts': 1766759990},
        now: now,
      );
      expect(creds, isNotNull);
      expect(creds!.host, '127.0.0.1');
      expect(creds.port, 18791);
    });

    test('rejects non-loopback host (SSRF protection)', () {
      expect(
        BrokerCredentials.tryParseBeacon(
          {'host': 'evil.example', 'port': 18791, 'token': validToken, 'ts': 1766759990},
          now: now,
        ),
        isNull,
      );
      expect(
        BrokerCredentials.tryParseBeacon(
          {'host': '0.0.0.0', 'port': 18791, 'token': validToken, 'ts': 1766759990},
          now: now,
        ),
        isNull,
      );
    });

    test('rejects expired beacon and weak tokens', () {
      expect(
        BrokerCredentials.tryParseBeacon(
          {'host': '127.0.0.1', 'port': 18791, 'token': validToken, 'ts': 1766759000},
          now: now,
        ),
        isNull,
      );
      expect(
        BrokerCredentials.tryParseBeacon(
          {'host': '127.0.0.1', 'port': 18791, 'token': 'short', 'ts': 1766759990},
          now: now,
        ),
        isNull,
      );
    });
  });

  testWidgets('ChatScreen renders engine pills, plan card, table markdown, tools, attachments, and approvals',
      (tester) async {
    final ctrl = AppController();
    ctrl.bootPhase = BootPhase.ready;
    ctrl.engines = const [
      EngineInfo(
        id: 'opencode',
        name: 'OpenCode',
        priority: 1,
        protocol: 'acp-stdio',
        status: 'running',
        installed: true,
        models: [ModelOption(id: 'claude-sonnet-4', name: 'Claude Sonnet 4')],
      ),
      EngineInfo(id: 'codex', name: 'Codex', priority: 2, protocol: 'codex-app-server', status: 'stopped', installed: true),
      EngineInfo(id: 'dsh', name: 'DSH', priority: 3, protocol: 'dsh-web-mux', status: 'stopped', installed: true),
    ];
    ctrl.activeEngineId = 'opencode';
    ctrl.activeSessionId = 's1';
    ctrl.planItems = const [
      PlanItem(content: 'Read files', status: 'completed'),
      PlanItem(content: 'Apply patch', status: 'in_progress'),
    ];
    ctrl.latestDiff = '--- a/main.dart\n+++ b/main.dart\n@@ -1 +1 @@\n-old\n+new';
    ctrl.messages = [
      ChatMessage(
        id: 'u1',
        role: 'user',
        text: 'Check repo',
        attachments: const [AttachmentMeta(id: 'a1', name: 'screen.png', mimeType: 'image/png', size: 1024)],
        createdAt: 1,
      ),
      ChatMessage(
        id: 'a1',
        role: 'assistant',
        thinking: 'Inspecting workspace...',
        text: '| File | Status |\n| --- | --- |\n| main.dart | ok |\n\n> Summary ready',
        tools: [
          ToolCallItem(callId: 't1', name: 'bash', title: 'git status', output: 'clean', status: 'completed'),
        ],
        status: 'done',
        createdAt: 2,
        completedAt: 1402,
      ),
    ];
    ctrl.pendingApprovals = const [
      ApprovalRequest(
        approvalId: 'apr1',
        engine: 'opencode',
        sessionId: 's1',
        toolName: 'bash',
        title: 'Run shell command',
        command: 'rm -rf build',
        options: [
          ApprovalOption(id: 'allow_once', label: 'Allow Once'),
          ApprovalOption(id: 'deny', label: 'Deny'),
        ],
      ),
    ];

    await tester.pumpWidget(AgentBridgeApp(controller: ctrl));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('OpenCode'), findsOneWidget);
    expect(find.text('Claude Sonnet 4'), findsOneWidget);
    expect(find.text('Diff 보기'), findsOneWidget);
    expect(find.text('실행 계획 (1/2)'), findsOneWidget);
    expect(find.text('screen.png'), findsOneWidget);
    expect(find.text('main.dart'), findsOneWidget);
    expect(find.text('Reasoning'), findsOneWidget);
    expect(find.text('git status'), findsOneWidget);
    expect(find.text('Run shell command'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    ctrl.dispose();
  });

  testWidgets('ChatScreen empty state renders engine switcher pills and 2x2 starter cards', (tester) async {
    final ctrl = AppController();
    ctrl.bootPhase = BootPhase.ready;
    ctrl.engines = const [
      EngineInfo(id: 'opencode', name: 'OpenCode', priority: 1, protocol: 'acp-stdio', status: 'running', installed: true),
      EngineInfo(id: 'codex', name: 'Codex', priority: 2, protocol: 'codex-app-server', status: 'stopped', installed: true),
      EngineInfo(id: 'dsh', name: 'DSH', priority: 3, protocol: 'dsh-web-mux', status: 'stopped', installed: true),
    ];
    ctrl.activeEngineId = 'opencode';

    await tester.pumpWidget(AgentBridgeApp(controller: ctrl));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('OpenCode'), findsWidgets);
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('DSH'), findsOneWidget);
    expect(find.text('터미널'), findsOneWidget);
    expect(find.text('워크스페이스 파악'), findsOneWidget);
    expect(find.text('변경점 정리'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    ctrl.dispose();
  });

  testWidgets('DiffSheet renders unified diff lines', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildMistTheme(brightness: Brightness.dark, accent: AccentPreset.mistBlue, glassBlur: false),
        home: const Scaffold(
          body: DiffSheet(diff: '--- a/foo.dart\n+++ b/foo.dart\n@@ -1 +1 @@\n-oldLine\n+newLine'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('--- a/foo.dart'), findsOneWidget);
    expect(find.text('-oldLine'), findsOneWidget);
    expect(find.text('+newLine'), findsOneWidget);
  });
}
