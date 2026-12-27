import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/app_theme.dart';
import 'diff_sheet.dart';
import 'engine_sheet.dart';
import 'model_sheet.dart';
import 'session_drawer.dart';
import 'settings_sheet.dart';
import 'terminal_sheet.dart';
import 'widgets/approval_card.dart';
import 'widgets/glass_bar.dart';
import 'widgets/markdown_view.dart';
import 'widgets/mist_motion.dart';
import 'widgets/phone_approval_card.dart';
import 'widgets/plan_card.dart';
import 'widgets/thinking_card.dart';
import 'widgets/tool_card.dart';
import 'workspace_sheet.dart';

class _StarterCardData {
  const _StarterCardData({
    required this.icon,
    required this.title,
    required this.detail,
    required this.prompt,
    required this.tint,
  });

  final IconData icon;
  final String title;
  final String detail;
  final String prompt;
  final _StarterTint tint;
}

enum _StarterTint { teal, violet, amber, blue }

const _starters = <_StarterCardData>[
  _StarterCardData(
    icon: Icons.folder_open_rounded,
    title: '워크스페이스 파악',
    detail: '프로젝트 구조와 핵심 파일 요약',
    prompt: '현재 워크스페이스 구조와 핵심 파일을 간단히 요약해줘.',
    tint: _StarterTint.teal,
  ),
  _StarterCardData(
    icon: Icons.commit_rounded,
    title: '변경점 정리',
    detail: 'git status와 최근 수정 요약',
    prompt: 'git status와 최근 변경점을 확인해서 요약해줘.',
    tint: _StarterTint.violet,
  ),
  _StarterCardData(
    icon: Icons.bug_report_outlined,
    title: '테스트 · 진단',
    detail: '테스트 실행 후 실패 원인 분석',
    prompt: '프로젝트 테스트를 실행하고 실패 원인이 있다면 정리해줘.',
    tint: _StarterTint.amber,
  ),
  _StarterCardData(
    icon: Icons.terminal_rounded,
    title: '환경 점검',
    detail: 'Termux 런타임과 도구 상태 확인',
    prompt: '현재 Termux 환경에서 설치된 런타임(node, python, git 등)과 버전을 확인해줘.',
    tint: _StarterTint.blue,
  ),
];

const _tips = <String>[
  '입력창에 @ 를 입력하면 워크스페이스 파일을 바로 참조할 수 있어요',
  '입력창에 / 를 입력하면 에이전트 슬래시 명령 팔레트가 열려요',
  '상단 제목 캡슐을 탭하면 OpenCode · Codex · DSH 엔진을 즉시 전환해요',
  '백그라운드로 전환해도 응답 완료와 도구 승인 요청을 알림으로 받아볼 수 있어요',
];

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  bool _showSlash = false;
  bool _hasDraft = false;
  bool _scrolledTop = false;
  bool _showScrollToBottom = false;
  String? _lastSessionKey;
  int _tipIndex = 0;
  List<FsEntry> _mentionResults = const [];
  String? _activeMentionToken;
  Timer? _mentionDebounce;

  @override
  void initState() {
    super.initState();
    _lastSessionKey = _sessionKeyOf(widget.controller);
    _inputCtrl.addListener(_onInputChanged);
    _scrollCtrl.addListener(_onScroll);
    widget.controller.addListener(_onControllerUpdate);
  }

  @override
  void dispose() {
    _mentionDebounce?.cancel();
    widget.controller.removeListener(_onControllerUpdate);
    _scrollCtrl.removeListener(_onScroll);
    _inputCtrl.removeListener(_onInputChanged);
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  String? _sessionKeyOf(AppController ctrl) =>
      ctrl.activeSessionId == null ? null : '${ctrl.activeEngineId}:${ctrl.activeSessionId}';

  void _scrollToBottom({bool animate = false}) {
    if (!_scrollCtrl.hasClients) return;
    if (animate) {
      _scrollCtrl.animateTo(
        0.0,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scrollCtrl.jumpTo(0.0);
    }
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    // In a `reverse: true` list, offset 0 is the bottom (latest message) and
    // maxScrollExtent is the top (oldest message).
    final nextTopVeil = pos.maxScrollExtent > 8 && (pos.maxScrollExtent - pos.pixels) > 8;
    final nextJump = pos.pixels > 180;
    if (nextTopVeil != _scrolledTop || nextJump != _showScrollToBottom) {
      setState(() {
        _scrolledTop = nextTopVeil;
        _showScrollToBottom = nextJump;
      });
    }
  }

  void _onInputChanged() {
    final t = _inputCtrl.text;
    final hasDraft = t.trim().isNotEmpty;
    final wantSlash = t.startsWith('/') && !t.contains(' ') && widget.controller.slashCommands.isNotEmpty;
    if (wantSlash != _showSlash || hasDraft != _hasDraft) {
      setState(() {
        _showSlash = wantSlash;
        _hasDraft = hasDraft;
      });
    }

    final match = RegExp(r'(?:^|\s)@([^\s@]*)$').firstMatch(t);
    if (match != null) {
      final query = match.group(1) ?? '';
      _activeMentionToken = '@$query';
      _mentionDebounce?.cancel();
      _mentionDebounce = Timer(const Duration(milliseconds: 160), () async {
        final found = await widget.controller.searchWorkspaceFiles(query);
        if (!mounted) return;
        setState(() => _mentionResults = found);
      });
    } else if (_mentionResults.isNotEmpty || _activeMentionToken != null) {
      _activeMentionToken = null;
      setState(() => _mentionResults = const []);
    }
  }

  void _insertFileRef(String relPath) {
    final cur = _inputCtrl.text;
    String next;
    if (_activeMentionToken != null && cur.endsWith(_activeMentionToken!)) {
      next = '${cur.substring(0, cur.length - _activeMentionToken!.length)}@$relPath ';
    } else {
      next = cur.isEmpty || cur.endsWith(' ') ? '$cur@$relPath ' : '$cur @$relPath ';
    }
    _inputCtrl.text = next;
    _inputCtrl.selection = TextSelection.collapsed(offset: next.length);
    _activeMentionToken = null;
    setState(() => _mentionResults = const []);
  }

  void _onControllerUpdate() {
    if (!mounted) return;
    final nextKey = _sessionKeyOf(widget.controller);
    final sessionChanged = nextKey != _lastSessionKey;
    if (sessionChanged) {
      _lastSessionKey = nextKey;
      if (_showScrollToBottom) {
        setState(() => _showScrollToBottom = false);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _scrollToBottom(animate: false);
        _onScroll();
      });
      return;
    }

    // Recompute top veil after history finishes hydrating into the list.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _onScroll();
    });
  }

  Future<void> _submit() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty && widget.controller.draftAttachments.isEmpty) return;
    HapticFeedback.lightImpact();
    _inputCtrl.clear();
    setState(() {
      _showSlash = false;
      _hasDraft = false;
      _mentionResults = const [];
    });
    await widget.controller.sendPrompt(text);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToBottom(animate: true);
    });
  }

  void _openDrawer() {
    widget.controller.refreshSessions();
    _scaffoldKey.currentState?.openDrawer();
  }

  void _openEngines() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        sheetAnimationStyle: MistMotion.sheetAnimationStyle,
        builder: (_) => EngineSheet(controller: widget.controller),
      );

  void _openSettings() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        sheetAnimationStyle: MistMotion.sheetAnimationStyle,
        builder: (_) => SettingsSheet(controller: widget.controller),
      );

  void _openWorkspace() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        sheetAnimationStyle: MistMotion.sheetAnimationStyle,
        builder: (_) => WorkspaceSheet(
          controller: widget.controller,
          onInsertReference: _insertFileRef,
        ),
      );

  void _openModels() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        sheetAnimationStyle: MistMotion.sheetAnimationStyle,
        builder: (_) => ModelSheet(controller: widget.controller),
      );

  void _openTerminal() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        sheetAnimationStyle: MistMotion.sheetAnimationStyle,
        builder: (_) => TerminalSheet(controller: widget.controller),
      );

  void _openDiff(String diff) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        sheetAnimationStyle: MistMotion.sheetAnimationStyle,
        builder: (_) => DiffSheet(diff: diff),
      );

  void _openComposerActions(AppController ctrl) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    showModalBottomSheet<void>(
      context: context,
      sheetAnimationStyle: MistMotion.sheetAnimationStyle,
      builder: (ctx) => MistSheetShell(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('첨부 및 도구', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 14),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 2.35,
              children: [
                _actionTile(
                  ctx,
                  icon: Icons.image_outlined,
                  tint: ext.info,
                  label: '이미지 첨부',
                  onTap: () {
                    Navigator.pop(ctx);
                    ctrl.pickAndUploadAttachment(mime: 'image/*');
                  },
                ),
                _actionTile(
                  ctx,
                  icon: Icons.attach_file_rounded,
                  tint: ext.dusk,
                  label: '파일 첨부',
                  onTap: () {
                    Navigator.pop(ctx);
                    ctrl.pickAndUploadAttachment(mime: '*/*');
                  },
                ),
                _actionTile(
                  ctx,
                  icon: Icons.folder_open_rounded,
                  tint: ext.ok,
                  label: '워크스페이스 @파일',
                  onTap: () {
                    Navigator.pop(ctx);
                    _openWorkspace();
                  },
                ),
                _actionTile(
                  ctx,
                  icon: Icons.terminal_rounded,
                  tint: ext.warn,
                  label: 'Termux 터미널',
                  onTap: () {
                    Navigator.pop(ctx);
                    _openTerminal();
                  },
                ),
              ],
            ),
            if (ctrl.activeSessionId != null) ...[
              const SizedBox(height: 10),
              _actionTile(
                ctx,
                icon: Icons.sync_rounded,
                tint: scheme.primary,
                label: '세션 최신 상태 동기화',
                onTap: () {
                  Navigator.pop(ctx);
                  ctrl.refreshActiveSession();
                },
              ),
            ],
            if (ctrl.latestDiff != null && ctrl.latestDiff!.isNotEmpty) ...[
              const SizedBox(height: 10),
              _actionTile(
                ctx,
                icon: Icons.difference_outlined,
                tint: scheme.primary,
                label: '최근 Diff 변경점 보기',
                onTap: () {
                  Navigator.pop(ctx);
                  _openDiff(ctrl.latestDiff!);
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _actionTile(
    BuildContext context, {
    required IconData icon,
    required Color tint,
    required String label,
    required VoidCallback onTap,
  }) {
    return GlassSurface(
      tier: GlassTier.card,
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: ShapeDecoration(
              color: tint.withValues(alpha: 0.14),
              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: Icon(icon, size: 17, color: tint),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurface),
            ),
          ),
        ],
      ),
    );
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h >= 5 && h < 11) return '좋은 아침이에요';
    if (h >= 11 && h < 14) return '점심 시간이에요';
    if (h >= 14 && h < 18) return '좋은 오후에요';
    if (h >= 18 && h < 23) return '좋은 저녁이에요';
    return '늦은 밤이에요';
  }

  String _shortPath(String full) {
    final trimmed = full.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return '/';
    final parts = trimmed.split('/');
    return parts.last.isEmpty ? '/' : parts.last;
  }

  String _shortModel(String? raw) {
    if (raw == null || raw.isEmpty) return '모델';
    final seg = raw.contains('/') ? raw.split('/').last : raw;
    return seg.length > 16 ? '${seg.substring(0, 15)}…' : seg;
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final topPad = MediaQuery.paddingOf(context).top;
    final headerHeight = topPad + 64.0;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final activeEng = ctrl.activeEngine;
        final activeSess = ctrl.activeSession;
        final msgs = ctrl.messages;
        final hasConversation = msgs.isNotEmpty || ctrl.loadingSession;

        return Scaffold(
          key: _scaffoldKey,
          drawer: SessionDrawer(
            controller: ctrl,
            onOpenEngines: _openEngines,
            onOpenTerminal: _openTerminal,
            onOpenSettings: _openSettings,
          ),
          body: MistBackdrop(
            child: Stack(
              children: [
                // 1) Full-bleed conversation or empty state (scrolls smoothly under floating glass)
                Positioned.fill(
                  child: ctrl.loadingSession && msgs.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(strokeWidth: 2.2, color: scheme.primary),
                              ),
                              const SizedBox(height: 12),
                              Text('세션 대화 불러오는 중...', style: TextStyle(fontSize: 13.5, color: ext.muted)),
                            ],
                          ),
                        )
                      : msgs.isEmpty
                          ? Padding(
                              padding: EdgeInsets.only(top: headerHeight, bottom: 96),
                              child: _emptyState(context, ctrl, activeEng),
                            )
                          : ListView.builder(
                              key: ValueKey('chat_list_${ctrl.activeEngineId}_${ctrl.activeSessionId}'),
                              controller: _scrollCtrl,
                              reverse: true,
                              padding: EdgeInsets.fromLTRB(16, headerHeight + 10, 16, 156),
                              itemCount: msgs.length + (ctrl.planItems.isNotEmpty ? 1 : 0),
                              itemBuilder: (context, idx) {
                                final hasPlan = ctrl.planItems.isNotEmpty;
                                if (hasPlan && idx == 0) {
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 10),
                                    child: PlanCard(items: ctrl.planItems),
                                  );
                                }
                                final reversedIdx = hasPlan ? idx - 1 : idx;
                                final msgIdx = msgs.length - 1 - reversedIdx;
                                return _messageRow(context, msgs[msgIdx], ctrl);
                              },
                            ),
                ),

                // 2) Top soft veil when content has scrolled underneath
                if (hasConversation && _scrolledTop)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: MistEdgeVeil(top: true, height: headerHeight + 18),
                  ),

                // 3) Bottom soft veil behind composer when conversation exists
                if (hasConversation)
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: MistEdgeVeil(top: false, height: 112 + MediaQuery.paddingOf(context).bottom),
                  ),

                // 4) Iconic dsh-Go floating glass header pieces sharing ONE BackdropGroup
                Positioned(
                  top: topPad + 8,
                  left: 12,
                  right: 12,
                  child: _floatingHeader(context, ctrl, activeEng, activeSess, hasConversation),
                ),

                // 5) Optional unobtrusive floating error pill or external-sync pill below header
                if (ctrl.bannerError != null)
                  Positioned(
                    top: headerHeight + 4,
                    left: 14,
                    right: 14,
                    child: GlassSurface(
                      tier: GlassTier.card,
                      borderRadius: BorderRadius.circular(16),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: [
                          Icon(Icons.error_outline_rounded, size: 17, color: ext.err),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              ctrl.bannerError!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12.5, color: ext.err, height: 1.35),
                            ),
                          ),
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              foregroundColor: scheme.primary,
                            ),
                            onPressed: _openEngines,
                            child: const Text('엔진'),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (ctrl.hasExternalRunningTool)
                  Positioned(
                    top: headerHeight + 4,
                    left: 14,
                    right: 14,
                    child: Center(
                      child: GlassSurface(
                        tier: GlassTier.pill,
                        stadium: true,
                        onTap: ctrl.loadingSession ? null : ctrl.refreshActiveSession,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (ctrl.loadingSession)
                              SizedBox(
                                width: 13,
                                height: 13,
                                child: CircularProgressIndicator(strokeWidth: 1.8, color: scheme.primary),
                              )
                            else
                              Icon(Icons.sync_rounded, size: 15, color: scheme.primary),
                            const SizedBox(width: 7),
                            Text(
                              ctrl.loadingSession ? '최신 상태 동기화 중...' : '진행 상태 동기화 · 탭하여 새로고침',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: scheme.onSurface),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // 6) Bottom dock: jump-to-bottom key, approvals, @mention / slash palettes, draft attachments, floating 28dp glass composer
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: SafeArea(
                    top: false,
                    minimum: const EdgeInsets.only(bottom: 8),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          MistReveal(
                            visible: hasConversation && _showScrollToBottom,
                            slideOffset: const Offset(0, 0.25),
                            beginScale: 0.85,
                            child: Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Center(
                                child: SizedBox.square(
                                  dimension: 40,
                                  child: GlassSurface(
                                    tier: GlassTier.chrome,
                                    circle: true,
                                    onTap: () => _scrollToBottom(animate: true),
                                    child: Tooltip(
                                      message: '맨 아래로',
                                      child: Center(
                                        child: Icon(
                                          Icons.keyboard_arrow_down_rounded,
                                          size: 22,
                                          color: scheme.onSurface,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          for (final apr in ctrl.pendingApprovals)
                            ApprovalCard(
                              key: ValueKey('apr_${apr.approvalId}'),
                              request: apr,
                              onDecision: (d) => ctrl.answerApproval(apr, d),
                            ),
                          for (final phoneApr in ctrl.pendingPhoneApprovals)
                            PhoneApprovalCard(
                              key: ValueKey('phone_apr_${phoneApr.approvalId}'),
                              request: phoneApr,
                              onChoice: (c) => ctrl.answerPhoneApproval(phoneApr, c),
                            ),
                          MistReveal(
                            visible: _mentionResults.isNotEmpty,
                            slideOffset: const Offset(0, 0.08),
                            beginScale: 0.96,
                            child: _mentionResults.isNotEmpty
                                ? _mentionPopup(context)
                                : const SizedBox.shrink(),
                          ),
                          MistReveal(
                            visible: _showSlash,
                            slideOffset: const Offset(0, 0.08),
                            beginScale: 0.96,
                            child: _showSlash
                                ? _slashPalette(context, ctrl)
                                : const SizedBox.shrink(),
                          ),
                          MistReveal(
                            visible: ctrl.draftAttachments.isNotEmpty || (ctrl.latestDiff != null && ctrl.latestDiff!.isNotEmpty),
                            slideOffset: const Offset(0, 0.12),
                            beginScale: 0.97,
                            child: (ctrl.draftAttachments.isNotEmpty || (ctrl.latestDiff != null && ctrl.latestDiff!.isNotEmpty))
                                ? _composerTray(context, ctrl)
                                : const SizedBox.shrink(),
                          ),
                          _floatingComposer(context, ctrl, activeEng),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _floatingHeader(
    BuildContext context,
    AppController ctrl,
    EngineInfo? eng,
    SessionSummary? sess,
    bool hasConversation,
  ) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dotColor = !ctrl.wsConnected
        ? ext.err
        : ctrl.isStreaming
            ? scheme.primary
            : (eng?.isRunning ?? false)
                ? ext.ok
                : (eng?.isStarting ?? false)
                    ? ext.warn
                    : ext.faint;
    final statusText = !ctrl.wsConnected
        ? '재연결 중'
        : ctrl.isStreaming
            ? '생성 중'
            : (eng?.isRunning ?? false)
                ? '실행 중'
                : (eng?.isStarting ?? false)
                    ? '시작 중'
                    : '대기';
    final rawModel = sess?.model;
    final matchedModelName = (rawModel != null && rawModel.isNotEmpty && eng != null)
        ? eng.models.where((m) => m.id == rawModel).firstOrNull?.name
        : null;
    final modelLabel = _shortModel(
      matchedModelName ?? (rawModel != null && rawModel.isNotEmpty ? rawModel : null) ?? eng?.models.firstOrNull?.name,
    );

    return BackdropGroup(
      child: SizedBox(
        height: 46,
        child: Row(
          children: [
            // (≡) Floating circular menu key
            SizedBox.square(
              dimension: 44,
              child: GlassSurface(
                tier: GlassTier.chrome,
                circle: true,
                grouped: true,
                onTap: _openDrawer,
                child: Tooltip(
                  message: '세션 목록',
                  child: Center(child: Icon(Icons.menu_rounded, size: 21, color: scheme.onSurface)),
                ),
              ),
            ),
            const SizedBox(width: 8),

            // ( Session Title · ● Engine ) Floating stadium title capsule
            Expanded(
              child: GlassSurface(
                tier: GlassTier.chrome,
                stadium: true,
                grouped: true,
                onTap: _openEngines,
                padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 5),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      sess?.title ?? (eng?.name ?? 'Agent Bridge'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            '${eng?.name ?? 'Termux'} · $statusText',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: ext.faint, height: 1.2),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),

            // ( ✦ Model ⌄ ) Floating model capsule
            GlassSurface(
              tier: GlassTier.chrome,
              stadium: true,
              grouped: true,
              onTap: _openModels,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                height: 44,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.auto_awesome_rounded, size: 14, color: scheme.primary),
                    const SizedBox(width: 5),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 88),
                      child: Text(
                        modelLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: scheme.onSurface),
                      ),
                    ),
                    Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: ext.faint),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),

            // (+) New chat when in conversation, or (⚙) Settings on new-chat screen
            SizedBox.square(
              dimension: 44,
              child: GlassSurface(
                tier: GlassTier.chrome,
                circle: true,
                grouped: true,
                onTap: hasConversation ? () => ctrl.createNewSession() : _openSettings,
                child: Tooltip(
                  message: hasConversation ? '새 대화' : '설정',
                  child: Center(
                    child: Icon(
                      hasConversation ? Icons.add_rounded : Icons.tune_rounded,
                      size: 21,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyState(BuildContext context, AppController ctrl, EngineInfo? eng) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final isRunning = eng?.isRunning ?? false;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Subtle glowing emblem (dsh-Go hero mark style)
              Container(
                width: 48,
                height: 48,
                decoration: ShapeDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: scheme.primary.withValues(alpha: 0.22), width: 0.6),
                  ),
                ),
                child: Icon(Icons.auto_awesome_rounded, color: scheme.primary, size: 24),
              ),
              const SizedBox(height: 14),

              // Time-of-day greeting
              Text(
                _greeting(),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.6,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                eng == null
                    ? 'Termux 브로커와 연결되었습니다'
                    : isRunning
                        ? '${eng.name} 실행 중 · 무엇을 함께 만들까요?'
                        : '${eng.name} 엔진을 시작하거나 바로 메시지를 보내세요',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14.5, color: ext.faint, height: 1.4),
              ),
              const SizedBox(height: 16),

              // Quiet stadium pills row (Engine switcher / Workspace / Terminal)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  for (final e in ctrl.engines.take(3))
                    _quietEngineChip(context, e, e.id == ctrl.activeEngineId, ctrl),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  _quietChip(
                    context,
                    icon: Icons.folder_outlined,
                    label: _shortPath(ctrl.defaultCwd),
                    trailing: Icons.keyboard_arrow_down_rounded,
                    onTap: _openWorkspace,
                  ),
                  _quietChip(
                    context,
                    icon: Icons.terminal_rounded,
                    label: '터미널',
                    onTap: _openTerminal,
                  ),
                ],
              ),

              if (eng != null && !isRunning) ...[
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: ctrl.engineActionBusy ? null : () => ctrl.startEngine(eng.id),
                  icon: ctrl.engineActionBusy
                      ? SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2, color: scheme.onPrimary),
                        )
                      : const Icon(Icons.play_arrow_rounded, size: 18),
                  label: Text('${eng.name} 시작하기'),
                ),
              ],

              const SizedBox(height: 24),

              // dsh-Go 2x2 tinted-icon suggestion cards grid
              LayoutBuilder(
                builder: (context, constraints) {
                  const gap = 10.0;
                  final twoCols = (constraints.maxWidth - gap) / 2 >= 150;
                  if (!twoCols) {
                    return Column(
                      children: [
                        for (final s in _starters) ...[
                          _suggestionCard(context, s),
                          const SizedBox(height: gap),
                        ],
                      ],
                    );
                  }
                  return Column(
                    children: [
                      Row(
                        children: [
                          Expanded(child: _suggestionCard(context, _starters[0])),
                          const SizedBox(width: gap),
                          Expanded(child: _suggestionCard(context, _starters[1])),
                        ],
                      ),
                      const SizedBox(height: gap),
                      Row(
                        children: [
                          Expanded(child: _suggestionCard(context, _starters[2])),
                          const SizedBox(width: gap),
                          Expanded(child: _suggestionCard(context, _starters[3])),
                        ],
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 14),

              // Quiet rotating tip line (tap to cycle)
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() => _tipIndex = (_tipIndex + 1) % _tips.length),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.lightbulb_outline_rounded, size: 14, color: ext.faint),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _tips[_tipIndex],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: ext.faint),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${_tipIndex + 1}/${_tips.length} ›',
                        style: TextStyle(fontSize: 11, color: ext.faint.withValues(alpha: 0.7)),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _quietEngineChip(BuildContext context, EngineInfo eng, bool selected, AppController ctrl) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dot = eng.isRunning ? ext.ok : (eng.isStarting ? ext.warn : ext.faint.withValues(alpha: 0.6));
    return MistPressable(
      child: Material(
        color: selected ? scheme.primary.withValues(alpha: 0.14) : ext.quietChipFill,
        shape: StadiumBorder(
          side: BorderSide(
            color: selected ? scheme.primary.withValues(alpha: 0.35) : Colors.transparent,
            width: 0.7,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () {
            HapticFeedback.selectionClick();
            ctrl.selectEngine(eng.id);
          },
          onLongPress: _openEngines,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(width: 6.5, height: 6.5, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                const SizedBox(width: 6),
                Text(
                  eng.name,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? scheme.primary : ext.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _quietChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    IconData? trailing,
    required VoidCallback onTap,
  }) {
    final ext = MistThemeExt.of(context);
    return MistPressable(
      child: Material(
        color: ext.quietChipFill,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, 7, trailing != null ? 8 : 13, 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: ext.muted),
                const SizedBox(width: 6),
                Text(label, style: TextStyle(fontSize: 13, color: ext.muted, fontWeight: FontWeight.w500)),
                if (trailing != null) ...[
                  const SizedBox(width: 2),
                  Icon(trailing, size: 16, color: ext.faint),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _suggestionCard(BuildContext context, _StarterCardData s) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final tint = switch (s.tint) {
      _StarterTint.teal => ext.ok,
      _StarterTint.violet => ext.dusk,
      _StarterTint.amber => ext.warn,
      _StarterTint.blue => ext.info,
    };

    return GlassSurface(
      tier: GlassTier.card,
      borderRadius: BorderRadius.circular(18),
      onTap: () {
        _inputCtrl.text = s.prompt;
        _submit();
      },
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: ShapeDecoration(
              color: tint.withValues(alpha: 0.14),
              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(11)),
            ),
            child: Icon(s.icon, size: 18, color: tint),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: scheme.onSurface),
                ),
                const SizedBox(height: 1),
                Text(
                  s.detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: ext.faint),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _composerTray(BuildContext context, AppController ctrl) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SizedBox(
        height: 32,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            if (ctrl.latestDiff != null && ctrl.latestDiff!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: GlassSurface(
                  tier: GlassTier.pill,
                  stadium: true,
                  onTap: () => _openDiff(ctrl.latestDiff!),
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.difference_outlined, size: 14, color: scheme.primary),
                      const SizedBox(width: 5),
                      Text('Diff 보기', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: scheme.primary)),
                    ],
                  ),
                ),
              ),
            for (final att in ctrl.draftAttachments)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: GlassSurface(
                  tier: GlassTier.pill,
                  stadium: true,
                  padding: const EdgeInsets.fromLTRB(10, 0, 6, 0),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(att.isImage ? Icons.image_outlined : Icons.attach_file_rounded, size: 14, color: ext.muted),
                      const SizedBox(width: 5),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 140),
                        child: Text(att.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                      ),
                      const SizedBox(width: 4),
                      GestureDetector(
                        onTap: () => ctrl.removeDraftAttachment(att.id),
                        child: Icon(Icons.close_rounded, size: 14, color: ext.faint),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _floatingComposer(BuildContext context, AppController ctrl, EngineInfo? eng) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final canSend = _hasDraft || ctrl.draftAttachments.isNotEmpty;

    return GlassSurface(
      tier: GlassTier.chrome,
      borderRadius: BorderRadius.circular(28),
      padding: const EdgeInsets.all(6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          // Left concentric 36x36 circular (+) key
          MistPressable(
            child: Material(
              color: ext.quietChipFill,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () {
                  HapticFeedback.selectionClick();
                  _openComposerActions(ctrl);
                },
                child: SizedBox.square(
                  dimension: 36,
                  child: Center(
                    child: ctrl.uploadingAttachment
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary),
                          )
                        : Icon(Icons.add_rounded, size: 21, color: scheme.onSurface),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),

          // Multiline borderless input
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Center(
                child: TextField(
                  controller: _inputCtrl,
                  minLines: 1,
                  maxLines: 6,
                  textInputAction: TextInputAction.newline,
                  style: TextStyle(fontSize: 15, height: 1.42, color: scheme.onSurface),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 7),
                    border: InputBorder.none,
                    hintText: '${eng?.name ?? 'Agent'}에게 메시지 보내기...',
                    hintStyle: TextStyle(color: ext.faint, fontSize: 15),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),

          // Right concentric 36x36 circular Send / Stop key
          MistPressable(
            enabled: ctrl.isStreaming || canSend,
            child: Material(
              color: ctrl.isStreaming
                  ? ext.err
                  : canSend
                      ? scheme.primary
                      : ext.quietChipFill,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: ctrl.isStreaming ? ctrl.cancelActiveTurn : (canSend ? _submit : null),
                child: SizedBox.square(
                  dimension: 36,
                  child: Center(
                    child: Icon(
                      ctrl.isStreaming ? Icons.stop_rounded : Icons.arrow_upward_rounded,
                      size: 19,
                      color: ctrl.isStreaming
                          ? Colors.white
                          : canSend
                              ? scheme.onPrimary
                              : ext.faint,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _messageRow(BuildContext context, ChatMessage msg, AppController ctrl) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;

    if (msg.isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(bottom: 16, left: 52),
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
          decoration: ShapeDecoration(
            color: ext.userBubble,
            shape: const RoundedSuperellipseBorder(
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(20),
                topRight: Radius.circular(20),
                bottomLeft: Radius.circular(20),
                bottomRight: Radius.circular(6),
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (msg.attachments.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final a in msg.attachments)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: ShapeDecoration(
                            color: ext.quietChipFill,
                            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(a.isImage ? Icons.image_outlined : Icons.attach_file_rounded, size: 13, color: ext.muted),
                              const SizedBox(width: 4),
                              Text(a.name, style: TextStyle(fontSize: 11.5, color: ext.onUserBubble)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              if (msg.text.isNotEmpty)
                SelectableText(
                  msg.text,
                  style: TextStyle(fontSize: 15, height: 1.48, color: ext.onUserBubble),
                ),
            ],
          ),
        ),
      );
    }

    final elapsed = msg.elapsedMs;
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (msg.thinking.isNotEmpty)
            ThinkingCard(text: msg.thinking, isStreaming: msg.isStreaming && msg.text.isEmpty),
          for (final tool in msg.tools) ToolCard(tool: tool),
          if (msg.text.isNotEmpty) FastMarkdownView(text: msg.text),
          if (msg.isStreaming && msg.text.isEmpty && msg.thinking.isEmpty && msg.tools.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary)),
                  const SizedBox(width: 9),
                  Text('생각하는 중...', style: TextStyle(fontSize: 13.5, color: ext.faint)),
                ],
              ),
            ),
          if (msg.error != null && msg.error!.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(11),
              decoration: ShapeDecoration(
                color: ext.err.withValues(alpha: 0.11),
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: ext.err.withValues(alpha: 0.28), width: 0.7),
                ),
              ),
              child: Text(msg.error!, style: TextStyle(fontSize: 13, color: ext.err, height: 1.4)),
            ),
          if (!msg.isStreaming && msg.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: msg.text));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('응답이 복사되었습니다'), duration: Duration(milliseconds: 1100)),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                      child: Row(
                        children: [
                          Icon(Icons.copy_rounded, size: 13, color: ext.faint),
                          const SizedBox(width: 4),
                          Text('복사', style: TextStyle(fontSize: 11.5, color: ext.faint)),
                        ],
                      ),
                    ),
                  ),
                  if (elapsed != null && elapsed > 0) ...[
                    const SizedBox(width: 8),
                    Text(
                      '${(elapsed / 1000).toStringAsFixed(1)}s',
                      style: TextStyle(fontSize: 11, fontFamily: 'monospace', color: ext.faint),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _mentionPopup(BuildContext context) {
    final ext = MistThemeExt.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: GlassSurface(
        tier: GlassTier.sheet,
        borderRadius: BorderRadius.circular(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 196),
          child: ListView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 4),
            itemCount: _mentionResults.length,
            itemBuilder: (_, idx) {
              final f = _mentionResults[idx];
              return ListTile(
                dense: true,
                leading: Icon(Icons.description_outlined, size: 16, color: ext.muted),
                title: Text(
                  f.path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                ),
                onTap: () => _insertFileRef(f.path),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _slashPalette(BuildContext context, AppController ctrl) {
    final query = _inputCtrl.text.substring(1).toLowerCase();
    final matched = ctrl.slashCommands.where((c) => c.name.toLowerCase().contains(query)).take(5).toList();
    if (matched.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: GlassSurface(
        tier: GlassTier.sheet,
        borderRadius: BorderRadius.circular(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final c in matched)
              ListTile(
                dense: true,
                title: Text('/${c.name}', style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700)),
                subtitle: c.description.isNotEmpty
                    ? Text(c.description, maxLines: 1, overflow: TextOverflow.ellipsis)
                    : null,
                onTap: () {
                  _inputCtrl.text = '/${c.name} ';
                  _inputCtrl.selection = TextSelection.collapsed(offset: _inputCtrl.text.length);
                  setState(() => _showSlash = false);
                },
              ),
          ],
        ),
      ),
    );
  }
}
