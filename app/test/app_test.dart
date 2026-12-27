import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:agent_bridge/core/app_controller.dart';
import 'package:agent_bridge/core/broker_boot.dart';
import 'package:agent_bridge/core/broker_client.dart';
import 'package:agent_bridge/core/models.dart';
import 'package:agent_bridge/core/platform_bridge.dart';
import 'package:agent_bridge/main.dart';
import 'package:agent_bridge/theme/app_theme.dart';
import 'package:agent_bridge/theme/palette.dart';
import 'package:agent_bridge/ui/diff_sheet.dart';
import 'package:agent_bridge/ui/model_sheet.dart';

class _FakeBrokerClient extends BrokerClient {
  _FakeBrokerClient({
    required this.onGetSessionMessages,
    this.onListEngines,
  }) : super(BrokerCredentials(host: '127.0.0.1', port: 18791, token: 't' * 32));

  final Future<SessionSnapshot> Function(String engine, String sessionId) onGetSessionMessages;
  final Future<List<EngineInfo>> Function()? onListEngines;
  final List<(String engine, String sessionId, int afterSeq)> subscriptions = [];

  @override
  Future<SessionSnapshot> getSessionMessages(String engine, String sessionId, {bool refresh = false}) =>
      onGetSessionMessages(engine, sessionId);

  @override
  Future<List<EngineInfo>> listEngines() async => onListEngines != null ? onListEngines!() : const [];

  @override
  void trackSubscription(String engine, String sessionId, {int afterSeq = 0}) {
    subscriptions.add((engine, sessionId, afterSeq));
    super.trackSubscription(engine, sessionId, afterSeq: afterSeq);
  }
}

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

  group('BrokerClient per-session seq isolation & instanceId reset', () {
    test('tracks sequence cursors independently per engine:sessionId and resets on broker restart', () async {
      final client = BrokerClient(BrokerCredentials(host: '127.0.0.1', port: 18791, token: 'a' * 32));
      addTearDown(client.dispose);

      client.processIncomingMessage({'type': 'ready', 'instanceId': 'broker-1'});
      expect(client.brokerInstanceId, 'broker-1');

      client.trackSubscription('opencode', 's1', afterSeq: 12);
      client.processIncomingMessage({
        'type': 'event',
        'event': {'engine': 'opencode', 'sessionId': 's1', 'seq': 42, 'type': 'text.delta', 'data': const {}},
      });
      client.processIncomingMessage({
        'type': 'event',
        'event': {'engine': 'codex', 'sessionId': 's2', 'seq': 5, 'type': 'text.delta', 'data': const {}},
      });

      expect(client.lastSeqFor('opencode', 's1'), 42);
      expect(client.lastSeqFor('codex', 's2'), 5);
      expect(client.lastSeqFor('dsh', 's3'), 0);

      // Same instanceId does not reset cursors
      client.processIncomingMessage({'type': 'ready', 'instanceId': 'broker-1'});
      expect(client.lastSeqFor('opencode', 's1'), 42);
      expect(client.lastSeqFor('codex', 's2'), 5);

      // Different instanceId (broker restarted) clears all cursors cleanly
      client.processIncomingMessage({'type': 'ready', 'instanceId': 'broker-2'});
      expect(client.brokerInstanceId, 'broker-2');
      expect(client.lastSeqFor('opencode', 's1'), 0);
      expect(client.lastSeqFor('codex', 's2'), 0);
    });
  });

  group('AppController openSession stale-guard & clearing behavior', () {
    SessionSnapshot makeSnap(String engine, String sid, String msgText, int lastSeq) => SessionSnapshot(
          session: SessionSummary(
            key: '$engine:$sid',
            engine: engine,
            id: sid,
            title: 'Session $sid',
            cwd: '/tmp',
            updatedAt: 1000,
            lastSeq: lastSeq,
          ),
          messages: [ChatMessage(id: 'm_$sid', role: 'assistant', text: msgText, createdAt: 1000)],
          commands: const [],
          plan: const [],
          pendingApprovals: const [],
          lastSeq: lastSeq,
        );

    test('clears previous session state on switch, discards stale responses, and refreshes empty models', () async {
      final slowS2 = Completer<SessionSnapshot>();
      final fastS3 = Completer<SessionSnapshot>();
      int listEnginesCalls = 0;

      final fake = _FakeBrokerClient(
        onGetSessionMessages: (engine, sid) {
          if (sid == 's2') return slowS2.future;
          if (sid == 's3') return fastS3.future;
          return Future.value(makeSnap(engine, sid, 'Fresh $sid', 9));
        },
        onListEngines: () async {
          listEnginesCalls++;
          return const [
            EngineInfo(
              id: 'opencode',
              name: 'OpenCode',
              priority: 1,
              protocol: 'acp-stdio',
              status: 'running',
              installed: true,
              models: [ModelOption(id: 'anthropic/claude-sonnet-4', name: 'Claude Sonnet 4')],
            ),
          ];
        },
      );

      final ctrl = AppController(initialClient: fake);
      addTearDown(() async {
        ctrl.dispose();
        await fake.dispose();
      });

      ctrl.engines = const [
        EngineInfo(
          id: 'opencode',
          name: 'OpenCode',
          priority: 1,
          protocol: 'acp-stdio',
          status: 'running',
          installed: true,
        ),
      ];
      ctrl.activeEngineId = 'opencode';
      ctrl.activeSessionId = 's1';
      ctrl.messages = [ChatMessage(id: 'old', role: 'user', text: 'Old message', createdAt: 1)];
      ctrl.planItems = const [PlanItem(content: 'Old step', status: 'in_progress')];
      ctrl.pendingApprovals = [
        const ApprovalRequest(
          approvalId: 'a1',
          engine: 'opencode',
          sessionId: 's1',
          toolName: 'bash',
          title: 'Old approval',
          command: 'ls',
          options: [],
        ),
      ];
      ctrl.latestDiff = '--- old';
      ctrl.sessionUsage = const UsageStats(used: 99);

      // Start opening s2: previous session state must clear immediately
      final openS2 = ctrl.openSession('opencode', 's2');
      expect(ctrl.messages, isEmpty);
      expect(ctrl.planItems, isEmpty);
      expect(ctrl.pendingApprovals, isEmpty);
      expect(ctrl.latestDiff, isNull);
      expect(ctrl.sessionUsage, isNull);

      // User rapidly taps s3 before s2 resolves
      final openS3 = ctrl.openSession('opencode', 's3');
      fastS3.complete(makeSnap('opencode', 's3', 'Hello from s3', 7));
      await openS3;

      expect(ctrl.activeSessionId, 's3');
      expect(ctrl.messages.single.text, 'Hello from s3');
      expect(listEnginesCalls, 1);
      expect(ctrl.activeEngine?.models.single.id, 'anthropic/claude-sonnet-4');

      // Now stale s2 finally completes — must be discarded!
      slowS2.complete(makeSnap('opencode', 's2', 'Stale from s2', 4));
      await openS2;

      expect(ctrl.activeSessionId, 's3');
      expect(ctrl.messages.single.text, 'Hello from s3');

      // Refreshing the SAME active session keeps existing messages until replaced
      final refreshSame = ctrl.openSession('opencode', 's3');
      expect(ctrl.messages.single.text, 'Hello from s3');
      await refreshSame;
    });
  });

  testWidgets('ModelSheet filters 100 models live with search field and count badge', (tester) async {
    final models = List<ModelOption>.generate(
      100,
      (i) => ModelOption(
        id: i == 77 ? 'anthropic/claude-sonnet-4.5' : 'provider/model-$i',
        name: i == 77 ? 'Claude Sonnet 4.5' : 'Model Option $i',
      ),
    );

    final ctrl = AppController();
    ctrl.bootPhase = BootPhase.ready;
    ctrl.engines = [
      EngineInfo(
        id: 'opencode',
        name: 'OpenCode',
        priority: 1,
        protocol: 'acp-stdio',
        status: 'running',
        installed: true,
        models: models,
      ),
    ];
    ctrl.activeEngineId = 'opencode';
    ctrl.activeSessionId = 's1';
    ctrl.sessions = const [
      SessionSummary(
        key: 'opencode:s1',
        engine: 'opencode',
        id: 's1',
        title: 'Test Session',
        cwd: '/tmp',
        model: 'anthropic/claude-sonnet-4.5',
        mode: 'auto',
        updatedAt: 1000,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMistTheme(brightness: Brightness.dark, accent: AccentPreset.mistBlue, glassBlur: false),
        home: Scaffold(body: ModelSheet(controller: ctrl)),
      ),
    );
    await tester.pumpAndSettle();

    // Full count badge shows 100
    expect(find.text('100'), findsOneWidget);

    // Search for model #77 by display name / provider ID
    final searchField = find.widgetWithText(TextField, '모델 이름 또는 ID 검색...');
    expect(searchField, findsOneWidget);
    await tester.enterText(searchField, 'sonnet-4.5');
    await tester.pumpAndSettle();

    expect(find.text('1 / 100'), findsOneWidget);
    expect(find.text('Claude Sonnet 4.5'), findsOneWidget);
    expect(find.text('anthropic/claude-sonnet-4.5'), findsOneWidget);
    expect(find.text('선택됨'), findsOneWidget);

    // Search with no match shows empty message
    await tester.enterText(searchField, 'non-existent-xyz');
    await tester.pumpAndSettle();
    expect(find.text('0 / 100'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    ctrl.dispose();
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

  testWidgets('ChatScreen opens existing long session anchored at the latest (bottom) message', (tester) async {
    final ctrl = AppController();
    ctrl.bootPhase = BootPhase.ready;
    ctrl.engines = const [
      EngineInfo(id: 'opencode', name: 'OpenCode', priority: 1, protocol: 'acp-stdio', status: 'running', installed: true),
    ];
    ctrl.activeEngineId = 'opencode';
    ctrl.activeSessionId = 'long_sess';
    ctrl.messages = [
      for (int i = 0; i < 40; i++)
        ChatMessage(
          id: 'm_$i',
          role: i.isEven ? 'user' : 'assistant',
          text: 'Historical message #$i',
          status: 'done',
          createdAt: i + 1,
        ),
    ];

    await tester.pumpWidget(AgentBridgeApp(controller: ctrl));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Latest message (#39) must be immediately visible at the bottom; oldest (#0) is scrolled above viewport.
    expect(find.text('Historical message #39'), findsOneWidget);
    expect(find.text('Historical message #0'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    ctrl.dispose();
  });

  test('AppController settles dangling in_progress tools on turn.end, preserves tool titles, and separates paragraphs',
      () {
    final ctrl = AppController();
    addTearDown(ctrl.dispose);
    ctrl.activeEngineId = 'opencode';
    ctrl.activeSessionId = 's_progress';

    ctrl.applyEventForTest({'engine': 'opencode', 'sessionId': 's_progress', 'type': 'turn.start', 'data': {'turnId': 't1'}});
    ctrl.applyEventForTest({'engine': 'opencode', 'sessionId': 's_progress', 'type': 'text.delta', 'data': {'text': 'Checking.'}});
    ctrl.applyEventForTest({
      'engine': 'opencode',
      'sessionId': 's_progress',
      'type': 'tool.call',
      'data': {'callId': 'tc_1', 'name': 'bash', 'title': 'python3 run_tests.py', 'status': 'in_progress'},
    });
    ctrl.applyEventForTest({
      'engine': 'opencode',
      'sessionId': 's_progress',
      'type': 'tool.update',
      'data': {'callId': 'tc_1', 'title': 'Tool', 'output': 'ok', 'status': 'completed'},
    });
    ctrl.applyEventForTest({
      'engine': 'opencode',
      'sessionId': 's_progress',
      'type': 'tool.call',
      'data': {'callId': 'tc_2', 'name': 'bash', 'title': 'npm run build', 'status': 'in_progress'},
    });
    ctrl.applyEventForTest({'engine': 'opencode', 'sessionId': 's_progress', 'type': 'text.delta', 'data': {'text': 'Done.'}});
    ctrl.applyEventForTest({'engine': 'opencode', 'sessionId': 's_progress', 'type': 'turn.end', 'data': {'status': 'done'}});

    expect(ctrl.messages.length, 1);
    final msg = ctrl.messages.single;
    expect(msg.text, 'Checking.\n\nDone.');
    expect(msg.tools[0].title, 'python3 run_tests.py');
    expect(msg.tools[0].status, 'completed');
    expect(msg.tools[1].title, 'npm run build');
    expect(msg.tools[1].status, 'completed');
    expect(ctrl.hasExternalRunningTool, isFalse);
  });

  test('AppController detects external running tool on non-streaming message', () {
    final ctrl = AppController();
    addTearDown(ctrl.dispose);
    ctrl.activeEngineId = 'opencode';
    ctrl.activeSessionId = 's_ext';
    ctrl.messages = [
      ChatMessage(
        id: 'a1',
        role: 'assistant',
        text: 'Running in Termux...',
        status: 'done',
        tools: [ToolCallItem(callId: 't1', name: 'bash', title: 'pytest', status: 'in_progress')],
        createdAt: 1,
      ),
    ];
    expect(ctrl.isStreaming, isFalse);
    expect(ctrl.hasExternalRunningTool, isTrue);
  });

  testWidgets('ChatScreen renders SafetyGate PhoneApprovalCard with allow_once, allow_turn, and cancel actions',
      (tester) async {
    final ctrl = AppController();
    ctrl.bootPhase = BootPhase.ready;
    ctrl.engines = const [
      EngineInfo(id: 'opencode', name: 'OpenCode', priority: 1, protocol: 'acp-stdio', status: 'running', installed: true),
    ];
    ctrl.activeEngineId = 'opencode';
    ctrl.activeSessionId = 's1';
    ctrl.pendingPhoneApprovals = [
      PhoneApprovalRequest(
        approvalId: 'phone_apr_1',
        action: 'tap',
        packageName: 'com.example.shop',
        title: '민감 동작 실행 승인',
        detail: "앱 'com.example.shop'에서 '결제하기' 버튼을 누를까요?",
        timeoutMs: 30000,
        receivedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    ];

    await tester.pumpWidget(AgentBridgeApp(controller: ctrl));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('민감 동작 실행 승인'), findsOneWidget);
    expect(find.text('1회 허용'), findsOneWidget);
    expect(find.text('이번 턴 허용'), findsOneWidget);
    expect(find.text('취소'), findsOneWidget);

    await tester.tap(find.text('취소'));
    await tester.pumpAndSettle();
    expect(ctrl.pendingPhoneApprovals, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    ctrl.dispose();
  });
}
