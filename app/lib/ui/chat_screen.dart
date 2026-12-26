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
import 'widgets/plan_card.dart';
import 'widgets/thinking_card.dart';
import 'widgets/tool_card.dart';
import 'workspace_sheet.dart';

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
  List<FsEntry> _mentionResults = const [];
  String? _activeMentionToken;
  Timer? _mentionDebounce;

  @override
  void initState() {
    super.initState();
    _inputCtrl.addListener(_onInputChanged);
    widget.controller.addListener(_onControllerUpdate);
  }

  @override
  void dispose() {
    _mentionDebounce?.cancel();
    widget.controller.removeListener(_onControllerUpdate);
    _inputCtrl.removeListener(_onInputChanged);
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    final t = _inputCtrl.text;
    final wantSlash = t.startsWith('/') && !t.contains(' ') && widget.controller.slashCommands.isNotEmpty;
    if (wantSlash != _showSlash) {
      setState(() => _showSlash = wantSlash);
    }

    // Live @file mention trigger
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
    if (_scrollCtrl.hasClients && widget.controller.isStreaming) {
      final pos = _scrollCtrl.position;
      if (pos.maxScrollExtent - pos.pixels < 140) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scrollCtrl.hasClients) {
            _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
          }
        });
      }
    }
  }

  Future<void> _submit() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty && widget.controller.draftAttachments.isEmpty) return;
    _inputCtrl.clear();
    setState(() {
      _showSlash = false;
      _mentionResults = const [];
    });
    await widget.controller.sendPrompt(text);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _openEngines() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => EngineSheet(controller: widget.controller),
      );

  void _openSettings() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => SettingsSheet(controller: widget.controller),
      );

  void _openWorkspace() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => WorkspaceSheet(
          controller: widget.controller,
          onInsertReference: _insertFileRef,
        ),
      );

  void _openModels() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => ModelSheet(controller: widget.controller),
      );

  void _openTerminal() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => TerminalSheet(controller: widget.controller),
      );

  void _openDiff(String diff) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => DiffSheet(diff: diff),
      );

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final activeEng = ctrl.activeEngine;
        final activeSess = ctrl.activeSession;
        final msgs = ctrl.messages;

        return Scaffold(
          key: _scaffoldKey,
          drawer: SessionDrawer(controller: ctrl),
          body: MistBackdrop(
            child: SafeArea(
              child: Column(
                children: [
                  // Frosted glass top bar
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    child: GlassSurface(
                      borderRadius: BorderRadius.circular(20),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                      child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.menu_rounded, size: 22),
                            tooltip: '세션 목록',
                            onPressed: () => _scaffoldKey.currentState?.openDrawer(),
                          ),
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final eng in ctrl.engines)
                                    _enginePill(context, eng, eng.id == ctrl.activeEngineId, ctrl),
                                ],
                              ),
                            ),
                          ),
                          IconButton(
                            icon: Icon(
                              Icons.dns_outlined,
                              size: 20,
                              color: ctrl.wsConnected ? ext.ok : ext.warn,
                            ),
                            tooltip: 'Termux 엔진 제어',
                            onPressed: _openEngines,
                          ),
                          IconButton(
                            icon: const Icon(Icons.tune_rounded, size: 20),
                            tooltip: '설정',
                            onPressed: _openSettings,
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Quick action bar (Model / Mode / Workspace / Terminal / Diff)
                  SizedBox(
                    height: 36,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      children: [
                        _miniPill(
                          context,
                          icon: Icons.auto_awesome_rounded,
                          label: activeSess?.model ?? activeEng?.models.firstOrNull?.name ?? '모델·세션',
                          onTap: _openModels,
                        ),
                        const SizedBox(width: 6),
                        _miniPill(
                          context,
                          icon: Icons.folder_outlined,
                          label: '파일',
                          onTap: _openWorkspace,
                        ),
                        const SizedBox(width: 6),
                        _miniPill(
                          context,
                          icon: Icons.terminal_rounded,
                          label: '터미널',
                          onTap: _openTerminal,
                        ),
                        if (ctrl.latestDiff != null && ctrl.latestDiff!.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          _miniPill(
                            context,
                            icon: Icons.difference_outlined,
                            label: 'Diff',
                            accent: true,
                            onTap: () => _openDiff(ctrl.latestDiff!),
                          ),
                        ],
                      ],
                    ),
                  ),

                  // Optional error banner
                  if (ctrl.bannerError != null)
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: ext.err.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: ext.err.withValues(alpha: 0.4)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.warning_amber_rounded, size: 16, color: ext.err),
                          const SizedBox(width: 8),
                          Expanded(child: Text(ctrl.bannerError!, style: TextStyle(fontSize: 12.5, color: ext.err))),
                          TextButton(onPressed: _openEngines, child: const Text('엔진 보기')),
                        ],
                      ),
                    ),

                  // Live Plan / Todo card
                  if (ctrl.planItems.isNotEmpty) PlanCard(items: ctrl.planItems),

                  // Chat body
                  Expanded(
                    child: msgs.isEmpty
                        ? _emptyState(context, ctrl, activeEng)
                        : ListView.builder(
                            controller: _scrollCtrl,
                            padding: const EdgeInsets.fromLTRB(14, 8, 14, 16),
                            itemCount: msgs.length,
                            itemBuilder: (context, idx) => _messageRow(context, msgs[idx], ctrl),
                          ),
                  ),

                  // Pending tool approvals dock
                  for (final apr in ctrl.pendingApprovals)
                    ApprovalCard(
                      request: apr,
                      onDecision: (d) => ctrl.answerApproval(apr, d),
                    ),

                  // @file mention autocomplete popup
                  if (_mentionResults.isNotEmpty) _mentionPopup(context),

                  // /slash command palette
                  if (_showSlash) _slashPalette(context, ctrl),

                  // Draft attachments strip
                  if (ctrl.draftAttachments.isNotEmpty)
                    SizedBox(
                      height: 38,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        children: [
                          for (final att in ctrl.draftAttachments)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: InputChip(
                                avatar: Icon(
                                  att.isImage ? Icons.image_outlined : Icons.attach_file_rounded,
                                  size: 16,
                                ),
                                label: Text(att.name, style: const TextStyle(fontSize: 12)),
                                onDeleted: () => ctrl.removeDraftAttachment(att.id),
                              ),
                            ),
                        ],
                      ),
                    ),

                  // Floating frosted-glass composer
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                    child: GlassSurface(
                      borderRadius: BorderRadius.circular(22),
                      padding: const EdgeInsets.fromLTRB(6, 6, 8, 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          PopupMenuButton<String>(
                            tooltip: '첨부 / 파일 참조',
                            icon: ctrl.uploadingAttachment
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary),
                                  )
                                : Icon(Icons.add_circle_outline_rounded, size: 22, color: ext.muted),
                            onSelected: (choice) {
                              if (choice == 'image') ctrl.pickAndUploadAttachment(mime: 'image/*');
                              if (choice == 'file') ctrl.pickAndUploadAttachment(mime: '*/*');
                              if (choice == 'workspace') _openWorkspace();
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'image', child: Text('이미지 첨부')),
                              PopupMenuItem(value: 'file', child: Text('파일 첨부')),
                              PopupMenuItem(value: 'workspace', child: Text('워크스페이스 @파일 참조')),
                            ],
                          ),
                          Expanded(
                            child: TextField(
                              controller: _inputCtrl,
                              minLines: 1,
                              maxLines: 6,
                              textInputAction: TextInputAction.newline,
                              style: const TextStyle(fontSize: 15, height: 1.4),
                              decoration: InputDecoration(
                                border: InputBorder.none,
                                hintText: '${activeEng?.name ?? 'Agent'}에게 요청 (@파일, /명령)...',
                                hintStyle: TextStyle(color: ext.faint),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (ctrl.isStreaming)
                            IconButton.filled(
                              style: IconButton.styleFrom(backgroundColor: ext.err, foregroundColor: Colors.white),
                              icon: const Icon(Icons.stop_rounded, size: 20),
                              tooltip: '중단',
                              onPressed: ctrl.cancelActiveTurn,
                            )
                          else
                            IconButton.filled(
                              style: IconButton.styleFrom(
                                backgroundColor: scheme.primary,
                                foregroundColor: scheme.onPrimary,
                              ),
                              icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                              tooltip: '전송',
                              onPressed: _submit,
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
      },
    );
  }

  Widget _miniPill(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool accent = false,
  }) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: accent ? scheme.primary.withValues(alpha: 0.14) : ext.cardFill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: accent ? scheme.primary.withValues(alpha: 0.45) : ext.hairline,
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: accent ? scheme.primary : ext.muted),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: accent ? scheme.primary : ext.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _enginePill(BuildContext context, EngineInfo eng, bool selected, AppController ctrl) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dotColor = eng.isRunning
        ? ext.ok
        : eng.isStarting
            ? ext.warn
            : ext.faint;

    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => ctrl.selectEngine(eng.id),
        onLongPress: _openEngines,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? scheme.primary.withValues(alpha: 0.14) : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? scheme.primary.withValues(alpha: 0.45) : ext.hairline,
              width: 0.85,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 7, height: 7, decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text(
                eng.name,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? scheme.primary : ext.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyState(BuildContext context, AppController ctrl, EngineInfo? eng) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: scheme.primary.withValues(alpha: 0.25)),
                ),
                child: Icon(Icons.auto_awesome_rounded, color: scheme.primary, size: 28),
              ),
              const SizedBox(height: 16),
              Text(
                eng == null ? 'Agent Bridge' : '${eng.name} 준비됨',
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3),
              ),
              const SizedBox(height: 6),
              Text(
                eng == null
                    ? 'Termux 브로커와 연결되었습니다.'
                    : eng.isRunning
                        ? 'Termux에서 실행 중 · ${ctrl.defaultCwd}'
                        : '메시지를 보내거나 아래 버튼으로 ${eng.name} 엔진을 시작하세요.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13.5, color: ext.muted, height: 1.45),
              ),
              const SizedBox(height: 20),
              if (eng != null && !eng.isRunning)
                FilledButton.icon(
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: Text('${eng.name} 지금 시작하기'),
                  onPressed: ctrl.engineActionBusy ? null : () => ctrl.startEngine(eng.id),
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final prompt in const [
                      '현재 프로젝트 구조 요약해줘',
                      'git status 확인하고 변경점 정리해줘',
                      '테스트 실행하고 실패 원인 찾아줘',
                    ])
                      ActionChip(
                        label: Text(prompt, style: const TextStyle(fontSize: 12.5)),
                        onPressed: () {
                          _inputCtrl.text = prompt;
                          _submit();
                        },
                      ),
                  ],
                ),
            ],
          ),
        ),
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
          margin: const EdgeInsets.only(bottom: 14, left: 48),
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.14),
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(18),
              topRight: Radius.circular(18),
              bottomLeft: Radius.circular(18),
              bottomRight: Radius.circular(6),
            ),
            border: Border.all(color: scheme.primary.withValues(alpha: 0.28), width: 0.8),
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
                          decoration: BoxDecoration(
                            color: ext.cardFill,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: ext.hairline, width: 0.7),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(a.isImage ? Icons.image_outlined : Icons.attach_file_rounded, size: 13),
                              const SizedBox(width: 4),
                              Text(a.name, style: const TextStyle(fontSize: 11.5)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              if (msg.text.isNotEmpty)
                SelectableText(msg.text, style: const TextStyle(fontSize: 15, height: 1.45)),
            ],
          ),
        ),
      );
    }

    final elapsed = msg.elapsedMs;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (msg.thinking.isNotEmpty)
            ThinkingCard(text: msg.thinking, isStreaming: msg.isStreaming && msg.text.isEmpty),
          for (final tool in msg.tools) ToolCard(tool: tool),
          if (msg.text.isNotEmpty) FastMarkdownView(text: msg.text),
          if (msg.isStreaming && msg.text.isEmpty && msg.thinking.isEmpty && msg.tools.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary)),
                  const SizedBox(width: 8),
                  Text('응답 생성 중...', style: TextStyle(fontSize: 13, color: ext.faint)),
                ],
              ),
            ),
          if (msg.error != null && msg.error!.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: ext.err.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ext.err.withValues(alpha: 0.35)),
              ),
              child: Text(msg.error!, style: TextStyle(fontSize: 12.5, color: ext.err)),
            ),
          if (!msg.isStreaming && msg.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: msg.text));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('응답 복사됨'),
                          duration: Duration(milliseconds: 1000),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      child: Row(
                        children: [
                          Icon(Icons.copy_rounded, size: 13, color: ext.faint),
                          const SizedBox(width: 4),
                          Text('복사', style: TextStyle(fontSize: 11, color: ext.faint)),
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
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      constraints: const BoxConstraints(maxHeight: 190),
      decoration: BoxDecoration(
        color: ext.cardFill,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ext.hairline, width: 0.8),
      ),
      child: ListView.builder(
        shrinkWrap: true,
        itemCount: _mentionResults.length,
        itemBuilder: (_, idx) {
          final f = _mentionResults[idx];
          return ListTile(
            dense: true,
            leading: Icon(Icons.description_outlined, size: 16, color: ext.muted),
            title: Text(f.path, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5)),
            onTap: () => _insertFileRef(f.path),
          );
        },
      ),
    );
  }

  Widget _slashPalette(BuildContext context, AppController ctrl) {
    final ext = MistThemeExt.of(context);
    final query = _inputCtrl.text.substring(1).toLowerCase();
    final matched = ctrl.slashCommands.where((c) => c.name.toLowerCase().contains(query)).take(5).toList();
    if (matched.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      decoration: BoxDecoration(
        color: ext.cardFill,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ext.hairline, width: 0.8),
      ),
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
    );
  }
}
