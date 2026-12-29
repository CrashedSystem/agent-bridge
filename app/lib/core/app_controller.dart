import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../theme/palette.dart';
import 'broker_boot.dart';
import 'broker_client.dart';
import 'models.dart';
import 'platform_bridge.dart';

class AppController extends ChangeNotifier {
  AppController({
    PlatformBridge? platform,
    SharedChannel? sharedChannel,
    BrokerClient? initialClient,
  })  : platform = platform ?? PlatformBridge(),
        shared = sharedChannel ?? SharedChannel(),
        _client = initialClient;

  final PlatformBridge platform;
  final SharedChannel shared;

  // Boot & connection state
  BootPhase bootPhase = BootPhase.connecting;
  String bootDetail = 'Connecting to Termux broker...';
  bool termuxInstalled = true;
  bool wsConnected = false;
  BrokerClient? _client;
  StreamSubscription<Map<String, Object?>>? _streamSub;
  StreamSubscription<bool>? _wsSub;
  bool _booting = false;
  bool _autoReconnecting = false;
  DateTime? _lastAutoRepairAt;
  bool _leftApp = false;
  bool _waitingRetry = false;
  bool _keepAliveActive = false;
  int _openSessionGen = 0;
  Timer? _externalSyncTimer;
  bool _externalSyncInFlight = false;
  int _externalSyncUnchanged = 0;
  final Set<String> _needsParaBreakMsgIds = {};

  // Domain state
  List<EngineInfo> engines = const [];
  String activeEngineId = 'opencode'; // Priority 1 default
  List<SessionSummary> sessions = const [];
  String? activeSessionId;
  List<ChatMessage> messages = [];
  List<SlashCommand> slashCommands = const [];
  List<PlanItem> planItems = const [];
  List<ApprovalRequest> pendingApprovals = [];
  List<PhoneApprovalRequest> pendingPhoneApprovals = [];
  PhoneControlStatus? phoneStatus;
  bool phoneActionBusy = false;
  String? lastPhoneProbeMessage;
  List<AttachmentMeta> draftAttachments = [];
  String? latestDiff;
  UsageStats? sessionUsage;
  String defaultCwd = '/sdcard';
  String? bannerError;
  bool engineActionBusy = false;
  bool uploadingAttachment = false;
  bool loadingSession = false;
  bool isInForeground = true;

  // Appearance & behavior preferences
  ThemeMode themeMode = ThemeMode.system;
  AccentPreset accent = AccentPreset.mistBlue;
  bool glassBlur = true;
  bool keepAliveDuringTurn = true;
  bool notifyOnTurnComplete = true;
  bool notifyOnApproval = true;
  bool notificationPermissionGranted = true;
  bool _askedNotifPermOnce = false;
  int _notifSeq = 1;
  final Map<String, String> _lastSnippetByKey = {};

  BrokerCredentials? get credentials => _client?.credentials;
  BrokerClient? get client => _client;

  EngineInfo? get activeEngine {
    for (final e in engines) {
      if (e.id == activeEngineId) return e;
    }
    return engines.isNotEmpty ? engines.first : null;
  }

  SessionSummary? get activeSession {
    if (activeSessionId == null) return null;
    for (final s in sessions) {
      if (s.engine == activeEngineId && s.id == activeSessionId) return s;
    }
    return null;
  }

  bool get isStreaming => messages.any((m) => m.isStreaming);

  bool get hasExternalRunningTool {
    if (isStreaming || messages.isEmpty) return false;
    final last = messages.last;
    if (last.isUser) return false;
    return last.tools.any((t) => t.status == 'running' || t.status == 'in_progress' || t.status == 'pending');
  }

  Future<void> init() async {
    await _loadPrefs();
    platform.setNotificationTapHandler(_onNotificationTap);
    platform.setPhoneApprovalHandlers(
      onRequest: (req) {
        pendingPhoneApprovals.removeWhere((p) => p.approvalId == req.approvalId);
        pendingPhoneApprovals.add(req);
        notifyListeners();
      },
      onExpired: (approvalId) {
        pendingPhoneApprovals.removeWhere((p) => p.approvalId == approvalId);
        notifyListeners();
      },
      onStatusChanged: (status) {
        phoneStatus = status;
        notifyListeners();
      },
    );
    termuxInstalled = await platform.isTermuxInstalled();
    notificationPermissionGranted = await platform.hasNotificationPermission();
    phoneStatus = await platform.getPhoneStatus();
    notifyListeners();
    await boot();
    final pendingTap = await platform.consumePendingNotificationTap();
    if (pendingTap != null && bootPhase == BootPhase.ready) {
      await _onNotificationTap(pendingTap);
    }
  }

  Future<void> refreshPhoneStatus() async {
    phoneStatus = await platform.getPhoneStatus();
    notifyListeners();
  }

  Future<bool> requestShizukuPermission() async {
    phoneActionBusy = true;
    notifyListeners();
    try {
      final ok = await platform.requestShizukuPermission();
      phoneStatus = await platform.getPhoneStatus();
      return ok;
    } finally {
      phoneActionBusy = false;
      notifyListeners();
    }
  }

  Future<void> probePhoneDisplay() async {
    phoneActionBusy = true;
    lastPhoneProbeMessage = null;
    notifyListeners();
    try {
      final res = await platform.probePhoneDisplay();
      final ok = res['ok'] == true;
      if (ok) {
        final uid = res['uid'];
        final limit = res['scopeLimit'] ?? 3;
        lastPhoneProbeMessage = '연결 성공 · UID $uid · 최대 $limit슬롯';
      } else {
        lastPhoneProbeMessage = '점검 실패 · ${res['message'] ?? res['error'] ?? '알 수 없는 오류'}';
      }
      phoneStatus = await platform.getPhoneStatus();
    } finally {
      phoneActionBusy = false;
      notifyListeners();
    }
  }

  Future<void> releasePhoneDisplays() async {
    phoneActionBusy = true;
    notifyListeners();
    try {
      await platform.releasePhoneDisplays();
      pendingPhoneApprovals.clear();
      phoneStatus = await platform.getPhoneStatus();
      lastPhoneProbeMessage = '활성 가상 디스플레이를 모두 해제했습니다.';
    } finally {
      phoneActionBusy = false;
      notifyListeners();
    }
  }

  Future<void> answerPhoneApproval(PhoneApprovalRequest req, String choice) async {
    pendingPhoneApprovals.removeWhere((p) => p.approvalId == req.approvalId);
    notifyListeners();
    await platform.respondPhoneApproval(req.approvalId, choice);
  }

  Future<void> _loadPrefs() async {
    final p = await platform.readPrefs();
    final modeStr = p['themeMode'] as String?;
    themeMode = switch (modeStr) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    final accentStr = p['accent'] as String?;
    accent = AccentPreset.values.firstWhere(
      (a) => a.name == accentStr,
      orElse: () => AccentPreset.mistBlue,
    );
    if (p['glassBlur'] is bool) glassBlur = p['glassBlur'] as bool;
    if (p['keepAliveDuringTurn'] is bool) keepAliveDuringTurn = p['keepAliveDuringTurn'] as bool;
    if (p['notifyOnTurnComplete'] is bool) notifyOnTurnComplete = p['notifyOnTurnComplete'] as bool;
    if (p['notifyOnApproval'] is bool) notifyOnApproval = p['notifyOnApproval'] as bool;
    if (p['askedNotifPermOnce'] is bool) _askedNotifPermOnce = p['askedNotifPermOnce'] as bool;
    if (p['defaultCwd'] is String && (p['defaultCwd'] as String).isNotEmpty) {
      defaultCwd = p['defaultCwd'] as String;
    }
    notifyListeners();
  }

  Future<void> _savePrefs() async {
    await platform.savePrefs({
      'themeMode': themeMode.name,
      'accent': accent.name,
      'glassBlur': glassBlur,
      'keepAliveDuringTurn': keepAliveDuringTurn,
      'notifyOnTurnComplete': notifyOnTurnComplete,
      'notifyOnApproval': notifyOnApproval,
      'askedNotifPermOnce': _askedNotifPermOnce,
      'defaultCwd': defaultCwd,
    });
  }

  void setThemeMode(ThemeMode mode) {
    themeMode = mode;
    notifyListeners();
    _savePrefs();
  }

  void setAccent(AccentPreset preset) {
    accent = preset;
    notifyListeners();
    _savePrefs();
  }

  void setGlassBlur(bool value) {
    glassBlur = value;
    notifyListeners();
    _savePrefs();
  }

  void setKeepAliveDuringTurn(bool value) {
    keepAliveDuringTurn = value;
    if (!value) _syncKeepAlive();
    notifyListeners();
    _savePrefs();
  }

  void setNotifyOnTurnComplete(bool value) {
    notifyOnTurnComplete = value;
    notifyListeners();
    _savePrefs();
  }

  void setNotifyOnApproval(bool value) {
    notifyOnApproval = value;
    notifyListeners();
    _savePrefs();
  }

  Future<bool> requestNotificationPermission() async {
    _askedNotifPermOnce = true;
    final granted = await platform.requestNotificationPermission();
    notificationPermissionGranted = granted;
    notifyListeners();
    await _savePrefs();
    return granted;
  }

  Future<void> sendTestNotification() async {
    if (!notificationPermissionGranted) {
      final ok = await requestNotificationPermission();
      if (!ok) return;
    }
    await platform.showNotification(
      id: ++_notifSeq,
      channel: PlatformBridge.channelTurns,
      title: 'Agent Bridge 알림 테스트',
      body: '에이전트 응답 완료 및 도구 승인 요청 시 이처럼 알림이 표시됩니다.',
      engine: activeEngineId,
      sessionId: activeSessionId,
    );
  }

  void setDefaultCwd(String cwd) {
    if (cwd.trim().isEmpty) return;
    defaultCwd = cwd.trim();
    notifyListeners();
    _savePrefs();
  }

  void noteLeftApp() {
    _leftApp = true;
  }

  Future<void> _onNotificationTap(NotificationTarget target) async {
    if (bootPhase != BootPhase.ready || _client == null) return;
    await openSession(target.engine, target.sessionId);
  }

  void onAppLifecycleChanged(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      isInForeground = true;
      onAppResumed();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      isInForeground = false;
      _externalSyncTimer?.cancel();
      _externalSyncTimer = null;
    }
  }

  Future<void> onAppResumed() async {
    isInForeground = true;
    notificationPermissionGranted = await platform.hasNotificationPermission();
    unawaited(refreshPhoneStatus());
    await platform.cancelAlertNotifications();

    if (_leftApp) {
      _leftApp = false;
      if (!_booting && _waitingRetry && bootPhase != BootPhase.ready) {
        _waitingRetry = false;
        await boot();
        return;
      }
    }
    if (bootPhase == BootPhase.ready && _client != null) {
      if (!wsConnected) {
        _client!.connectStream();
      }
      await refreshAll();
      if (bootPhase != BootPhase.ready) return;
      final pendingTap = await platform.consumePendingNotificationTap();
      if (pendingTap != null) {
        await _onNotificationTap(pendingTap);
      }
    }
  }

  Future<void> boot() async {
    if (_booting) return;
    _booting = true;
    _waitingRetry = false;
    bootPhase = BootPhase.connecting;
    bootDetail = 'Checking saved Termux broker...';
    notifyListeners();

    try {
      final stored = await platform.readCredentials();
      if (stored != null) {
        if (await _tryConnect(stored, deleteSharedBeacon: false)) {
          _booting = false;
          return;
        }
      }

      final hasPerm = await platform.hasAllFilesAccess();
      if (!hasPerm) {
        bootPhase = BootPhase.storageBlocked;
        bootDetail = 'All-files access is needed to wake Termux via /sdcard/Download.';
        _waitingRetry = true;
        _booting = false;
        notifyListeners();
        return;
      }

      bootDetail = 'Waking Termux broker...';
      notifyListeners();
      if (!shared.requestStart()) {
        bootPhase = BootPhase.storageBlocked;
        bootDetail = 'Could not write /sdcard/Download/agent-up.';
        _waitingRetry = true;
        _booting = false;
        notifyListeners();
        return;
      }

      for (int attempt = 0; attempt < 15; attempt++) {
        final beacon = shared.readBeacon();
        if (beacon != null) {
          if (await _tryConnect(beacon, deleteSharedBeacon: true)) {
            _booting = false;
            return;
          }
        }
        if (attempt == 4) shared.requestStart();
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }

      if (!shared.keeperAlive()) {
        bootPhase = BootPhase.keeperMissing;
        bootDetail = 'Termux keeper is asleep or not installed yet.';
      } else {
        bootPhase = BootPhase.daemonSlow;
        bootDetail = 'Keeper is alive, but broker did not respond in time.';
      }
      _waitingRetry = true;
    } finally {
      _booting = false;
      notifyListeners();
    }
  }

  Future<String?> connectManual(String rawInput) async {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return 'Paste token JSON or port:token';

    BrokerCredentials? creds;
    if (trimmed.startsWith('{')) {
      try {
        final map = (jsonDecode(trimmed) as Map).cast<String, Object?>();
        creds = BrokerCredentials.fromStoredJson(map);
      } catch (_) {}
    } else if (trimmed.contains(':')) {
      final parts = trimmed.split(':');
      final port = int.tryParse(parts[0].trim());
      final tok = parts.sublist(1).join(':').trim();
      if (port != null && port >= 1024 && port <= 65535 && tok.length >= 16) {
        creds = BrokerCredentials(host: '127.0.0.1', port: port, token: tok);
      }
    } else if (trimmed.length >= 16) {
      creds = BrokerCredentials(host: '127.0.0.1', port: 18791, token: trimmed);
    }

    if (creds == null) {
      return 'Invalid format. Expected JSON or "<port>:<token>" (127.0.0.1 only).';
    }

    final ok = await _tryConnect(creds, deleteSharedBeacon: false);
    if (!ok) return 'Could not authenticate with 127.0.0.1:${creds.port}.';
    return null;
  }

  Future<bool> _tryConnect(BrokerCredentials creds, {required bool deleteSharedBeacon}) async {
    final candidate = BrokerClient(creds);
    try {
      final pingRes = await candidate.ping();
      if (pingRes['ok'] != true) {
        await candidate.dispose();
        return false;
      }
      if (pingRes['cwd'] is String && defaultCwd == '/sdcard') {
        defaultCwd = pingRes['cwd'] as String;
      }
      await platform.saveCredentials(creds);
      if (deleteSharedBeacon) shared.deleteBeacon();

      await _attachClient(candidate);
      bootPhase = BootPhase.ready;
      bootDetail = 'Connected';
      bannerError = null;
      notifyListeners();
      await refreshAll();
      if (!_askedNotifPermOnce && !notificationPermissionGranted && platform.isAndroid) {
        unawaited(requestNotificationPermission());
      }
      return true;
    } catch (_) {
      await candidate.dispose();
      return false;
    }
  }

  Future<void> _attachClient(BrokerClient next) async {
    await _streamSub?.cancel();
    await _wsSub?.cancel();
    await _client?.dispose();
    _client = next;

    _wsSub = next.wsConnected.listen((connected) {
      wsConnected = connected;
      notifyListeners();
    });
    _streamSub = next.stream.listen(_onBrokerMessage);
    next.connectStream();
  }

  Future<void> _triggerAutoRepair() async {
    if (_booting || _autoReconnecting) return;
    final now = DateTime.now();
    if (_lastAutoRepairAt != null && now.difference(_lastAutoRepairAt!) < const Duration(seconds: 10)) {
      return;
    }
    _autoReconnecting = true;
    _lastAutoRepairAt = now;
    try {
      await boot();
    } finally {
      _autoReconnecting = false;
    }
  }

  Future<void> refreshAll() async {
    final c = _client;
    if (c == null) return;
    try {
      engines = await c.listEngines();
      sessions = await c.listSessions();
      if (engines.isNotEmpty && !engines.any((e) => e.id == activeEngineId)) {
        activeEngineId = engines.first.id;
      }
      if (activeSessionId != null) {
        await openSession(activeEngineId, activeSessionId!, forceRefresh: true);
      }
      bannerError = null;
      _lastAutoRepairAt = null;
    } on BrokerHttpException catch (e) {
      if (e.statusCode == 401) {
        await disconnectAndReset();
        return;
      }
      bannerError = e.message;
    } on SocketException catch (e) {
      bannerError = '$e';
      notifyListeners();
      await _triggerAutoRepair();
      return;
    } catch (e) {
      bannerError = '$e';
    }
    notifyListeners();
  }

  Future<void> refreshSessions() async {
    final c = _client;
    if (c == null) return;
    try {
      sessions = await c.listSessions();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> selectEngine(String engineId) async {
    if (activeEngineId == engineId) return;
    activeEngineId = engineId;
    final matching = sessions.where((s) => s.engine == engineId).toList();
    if (matching.isNotEmpty) {
      await openSession(engineId, matching.first.id);
    } else {
      ++_openSessionGen;
      activeSessionId = null;
      loadingSession = false;
      messages = [];
      slashCommands = const [];
      planItems = const [];
      pendingApprovals = [];
      latestDiff = null;
      sessionUsage = null;
      notifyListeners();
      unawaited(refreshSessions());
    }
  }

  Future<void> startEngine(String engineId, {String? mode}) async {
    final c = _client;
    if (c == null) return;
    engineActionBusy = true;
    bannerError = null;
    notifyListeners();
    try {
      _upsertEngine(await c.startEngine(engineId, cwd: defaultCwd, mode: mode));
      sessions = await c.listSessions();
    } catch (e) {
      bannerError = '$engineId start failed: $e';
    } finally {
      engineActionBusy = false;
      notifyListeners();
    }
  }

  Future<void> stopEngine(String engineId) async {
    final c = _client;
    if (c == null) return;
    engineActionBusy = true;
    notifyListeners();
    try {
      _upsertEngine(await c.stopEngine(engineId));
    } catch (e) {
      bannerError = '$engineId stop failed: $e';
    } finally {
      engineActionBusy = false;
      notifyListeners();
    }
  }

  Future<void> restartEngine(String engineId, {String? mode}) async {
    final c = _client;
    if (c == null) return;
    engineActionBusy = true;
    notifyListeners();
    try {
      _upsertEngine(await c.restartEngine(engineId, cwd: defaultCwd, mode: mode));
      sessions = await c.listSessions();
    } catch (e) {
      bannerError = '$engineId restart failed: $e';
    } finally {
      engineActionBusy = false;
      notifyListeners();
    }
  }

  Future<void> addCustomAcp({
    required String key,
    required String name,
    required String command,
    required List<String> args,
  }) async {
    final c = _client;
    if (c == null) return;
    engines = await c.addCustomAcp(key: key, name: name, command: command, args: args);
    notifyListeners();
  }

  Future<void> removeCustomAcp(String id) async {
    final c = _client;
    if (c == null) return;
    engines = await c.removeCustomAcp(id);
    if (activeEngineId == id && engines.isNotEmpty) {
      activeEngineId = engines.first.id;
    }
    notifyListeners();
  }

  Future<List<String>> fetchEngineLogs(String engineId) async {
    final c = _client;
    if (c == null) return const [];
    try {
      return await c.getLogs(engineId);
    } catch (e) {
      return ['[error fetching logs: $e]'];
    }
  }

  Future<void> rotateToken() async {
    final c = _client;
    if (c == null) return;
    try {
      await c.rotateToken();
      await platform.saveCredentials(c.credentials);
      c.connectStream();
      bannerError = null;
    } catch (e) {
      bannerError = 'Token rotate failed: $e';
    }
    notifyListeners();
  }

  // Attachments
  Future<void> pickAndUploadAttachment({String mime = 'image/*'}) async {
    final c = _client;
    if (c == null) return;
    final picked = await platform.pickAttachment(mime: mime);
    if (picked == null || picked.base64.isEmpty) return;

    uploadingAttachment = true;
    bannerError = null;
    notifyListeners();
    try {
      final meta = await c.uploadAttachment(
        name: picked.name,
        mimeType: picked.mimeType,
        base64: picked.base64,
      );
      draftAttachments = [...draftAttachments, meta];
    } catch (e) {
      bannerError = 'Attachment upload failed: $e';
    } finally {
      uploadingAttachment = false;
      notifyListeners();
    }
  }

  void removeDraftAttachment(String id) {
    draftAttachments = draftAttachments.where((a) => a.id != id).toList();
    notifyListeners();
  }

  // Workspace search for @mention autocomplete
  Future<List<FsEntry>> searchWorkspaceFiles(String query) async {
    final c = _client;
    if (c == null) return const [];
    try {
      return await c.searchFiles(activeSession?.cwd ?? defaultCwd, query, limit: 15);
    } catch (_) {
      return const [];
    }
  }

  // Sessions
  Future<void> createNewSession({String? engineId, String? cwd}) async {
    final c = _client;
    if (c == null) return;
    final targetEngine = engineId ?? activeEngineId;
    activeEngineId = targetEngine;
    engineActionBusy = true;
    bannerError = null;
    notifyListeners();
    try {
      final created = await c.createSession(targetEngine, cwd: cwd ?? defaultCwd);
      sessions = [created, ...sessions.where((s) => s.key != created.key)];
      await openSession(targetEngine, created.id);
      engines = await c.listEngines();
    } catch (e) {
      bannerError = 'Could not create $targetEngine session: $e';
    } finally {
      engineActionBusy = false;
      notifyListeners();
    }
  }

  Future<void> refreshActiveSession() async {
    if (activeSessionId == null) {
      await refreshAll();
      return;
    }
    _externalSyncUnchanged = 0;
    await openSession(activeEngineId, activeSessionId!, forceRefresh: true);
  }

  Future<void> openSession(String engineId, String sessionId, {bool forceRefresh = false}) async {
    final c = _client;
    if (c == null) return;
    final isSameSession = activeEngineId == engineId && activeSessionId == sessionId;
    final gen = ++_openSessionGen;
    _externalSyncTimer?.cancel();
    _externalSyncTimer = null;
    if (!isSameSession) {
      _externalSyncUnchanged = 0;
      _needsParaBreakMsgIds.clear();
    }
    activeEngineId = engineId;
    activeSessionId = sessionId;
    if (!isSameSession) {
      messages = [];
      slashCommands = const [];
      planItems = const [];
      pendingApprovals = [];
      latestDiff = null;
      sessionUsage = null;
    }
    loadingSession = true;
    bannerError = null;
    notifyListeners();
    try {
      final snap = await c.getSessionMessages(engineId, sessionId, refresh: forceRefresh);
      if (gen != _openSessionGen) return;
      messages = List<ChatMessage>.from(snap.messages);
      slashCommands = snap.commands;
      planItems = snap.plan;
      pendingApprovals = List<ApprovalRequest>.from(snap.pendingApprovals);
      latestDiff = snap.diff;
      sessionUsage = snap.usage;
      _upsertSession(snap.session);
      c.trackSubscription(engineId, sessionId, afterSeq: snap.lastSeq);
      _syncKeepAlive();
      _syncExternalProgressTimer();
      loadingSession = false;
      notifyListeners();

      if (activeEngine?.models.isEmpty ?? true) {
        try {
          final refreshed = await c.listEngines();
          if (gen == _openSessionGen && refreshed.isNotEmpty) {
            engines = refreshed;
            notifyListeners();
          }
        } catch (_) {}
      }
    } on SocketException catch (e) {
      if (gen != _openSessionGen) return;
      bannerError = 'Failed to load session: $e';
      loadingSession = false;
      notifyListeners();
      await _triggerAutoRepair();
    } catch (e) {
      if (gen != _openSessionGen) return;
      bannerError = 'Failed to load session: $e';
    } finally {
      if (gen == _openSessionGen && loadingSession) {
        loadingSession = false;
        notifyListeners();
      }
    }
  }

  String _sessionSyncSig(List<ChatMessage> list) {
    if (list.isEmpty) return '0';
    final last = list.last;
    final toolsSig = last.tools.map((t) => '${t.callId}:${t.status}:${t.output.length}').join(',');
    return '${list.length}|${last.id}|${last.status}|${last.text.length}|$toolsSig';
  }

  void _syncExternalProgressTimer() {
    _externalSyncTimer?.cancel();
    _externalSyncTimer = null;
    if (!isInForeground ||
        bootPhase != BootPhase.ready ||
        _client == null ||
        activeSessionId == null ||
        !hasExternalRunningTool ||
        _externalSyncUnchanged >= 4) {
      return;
    }
    _externalSyncTimer = Timer(const Duration(seconds: 3), _pollExternalProgress);
  }

  Future<void> _pollExternalProgress() async {
    if (_externalSyncInFlight || !isInForeground || !hasExternalRunningTool) return;
    final c = _client;
    final sid = activeSessionId;
    final eng = activeEngineId;
    if (c == null || sid == null) return;
    final gen = _openSessionGen;
    final prevSig = _sessionSyncSig(messages);
    _externalSyncInFlight = true;
    try {
      final snap = await c.getSessionMessages(eng, sid, refresh: true);
      if (gen != _openSessionGen || activeEngineId != eng || activeSessionId != sid || isStreaming) return;
      final nextSig = _sessionSyncSig(snap.messages);
      if (nextSig != prevSig) {
        _externalSyncUnchanged = 0;
        messages = List<ChatMessage>.from(snap.messages);
        slashCommands = snap.commands;
        planItems = snap.plan;
        pendingApprovals = List<ApprovalRequest>.from(snap.pendingApprovals);
        latestDiff = snap.diff;
        sessionUsage = snap.usage;
        _upsertSession(snap.session);
        notifyListeners();
      } else {
        _externalSyncUnchanged++;
      }
    } catch (_) {
      _externalSyncUnchanged++;
    } finally {
      _externalSyncInFlight = false;
      _syncExternalProgressTimer();
    }
  }

  Future<void> renameSession(String engineId, String sessionId, String title) async {
    final c = _client;
    if (c == null || title.trim().isEmpty) return;
    final updated = await c.renameSession(engineId, sessionId, title.trim());
    _upsertSession(updated);
    notifyListeners();
  }

  Future<void> deleteSession(String engineId, String sessionId) async {
    final c = _client;
    if (c == null) return;
    await c.deleteSession(engineId, sessionId);
    sessions = sessions.where((s) => !(s.engine == engineId && s.id == sessionId)).toList();
    if (activeEngineId == engineId && activeSessionId == sessionId) {
      ++_openSessionGen;
      activeSessionId = null;
      loadingSession = false;
      messages = [];
      planItems = const [];
      pendingApprovals = [];
      latestDiff = null;
      sessionUsage = null;
    }
    notifyListeners();
  }

  Future<void> forkActiveSession() async {
    final c = _client;
    if (c == null || activeSessionId == null) return;
    try {
      final forked = await c.forkSession(activeEngineId, activeSessionId!);
      _upsertSession(forked);
      await openSession(forked.engine, forked.id);
    } catch (e) {
      bannerError = 'Fork failed: $e';
      notifyListeners();
    }
  }

  Future<void> compactActiveSession() async {
    final c = _client;
    if (c == null || activeSessionId == null) return;
    try {
      await c.compactSession(activeEngineId, activeSessionId!);
    } catch (e) {
      bannerError = 'Compact failed: $e';
      notifyListeners();
    }
  }

  Future<void> setActiveModel(String model) async {
    final c = _client;
    final trimmed = model.trim();
    if (c == null || trimmed.isEmpty) return;
    if (activeSessionId == null) {
      await createNewSession(engineId: activeEngineId);
    }
    if (activeSessionId == null) return;
    try {
      final updated = await c.setSessionModel(activeEngineId, activeSessionId!, trimmed);
      final effective = (updated.model != null && updated.model!.isNotEmpty)
          ? updated
          : SessionSummary(
              key: updated.key,
              engine: updated.engine,
              id: updated.id,
              title: updated.title,
              cwd: updated.cwd,
              model: trimmed,
              mode: updated.mode,
              busy: updated.busy,
              updatedAt: updated.updatedAt,
              lastSeq: updated.lastSeq,
              pendingApprovalCount: updated.pendingApprovalCount,
              usage: updated.usage,
            );
      _upsertSession(effective);

      final eng = activeEngine;
      if (eng != null) {
        if (eng.models.isEmpty) {
          try {
            final refreshed = await c.listEngines();
            if (refreshed.isNotEmpty) engines = refreshed;
          } catch (_) {}
        }
        final latestEng = activeEngine;
        if (latestEng != null && !latestEng.models.any((m) => m.id == trimmed)) {
          _upsertEngine(
            EngineInfo(
              id: latestEng.id,
              name: latestEng.name,
              priority: latestEng.priority,
              protocol: latestEng.protocol,
              status: latestEng.status,
              installed: latestEng.installed,
              custom: latestEng.custom,
              command: latestEng.command,
              pid: latestEng.pid,
              startedAt: latestEng.startedAt,
              error: latestEng.error,
              cwd: latestEng.cwd,
              mode: latestEng.mode,
              binaryPath: latestEng.binaryPath,
              models: [ModelOption(id: trimmed, name: trimmed), ...latestEng.models],
            ),
          );
        }
      }
      bannerError = null;
      notifyListeners();
    } catch (e) {
      bannerError = 'Model switch failed: $e';
      notifyListeners();
    }
  }

  Future<void> setActiveMode(String mode) async {
    final c = _client;
    if (c == null) return;
    if (activeSessionId == null) {
      await restartEngine(activeEngineId, mode: mode);
      return;
    }
    try {
      final updated = await c.setSessionMode(activeEngineId, activeSessionId!, mode);
      _upsertSession(updated);
      notifyListeners();
    } catch (e) {
      bannerError = 'Mode switch failed: $e';
      notifyListeners();
    }
  }

  Future<void> sendPrompt(String text) async {
    final c = _client;
    final trimmed = text.trim();
    if (c == null || (trimmed.isEmpty && draftAttachments.isEmpty)) return;

    bannerError = null;
    if (activeSessionId == null) {
      await createNewSession(engineId: activeEngineId);
      if (activeSessionId == null) return;
    }
    final sid = activeSessionId!;
    final attIds = draftAttachments.map((a) => a.id).toList();
    draftAttachments = [];
    notifyListeners();

    try {
      await c.prompt(activeEngineId, sid, trimmed, attachmentIds: attIds);
      _syncKeepAlive(forceActive: true);
    } catch (e) {
      bannerError = 'Send failed: $e';
      notifyListeners();
    }
  }

  Future<void> cancelActiveTurn() async {
    final c = _client;
    if (c == null || activeSessionId == null) return;
    try {
      await c.cancel(activeEngineId, activeSessionId!);
    } catch (e) {
      bannerError = 'Cancel failed: $e';
      notifyListeners();
    }
  }

  Future<void> answerApproval(ApprovalRequest req, String decision) async {
    final c = _client;
    if (c == null) return;
    try {
      await c.approve(req.engine, req.sessionId, req.approvalId, decision);
      pendingApprovals.removeWhere((a) => a.approvalId == req.approvalId);
      _syncKeepAlive();
      notifyListeners();
    } catch (e) {
      bannerError = 'Approval response failed: $e';
      notifyListeners();
    }
  }

  Future<void> disconnectAndReset() async {
    await platform.clearCredentials();
    await platform.stopKeepAlive();
    _keepAliveActive = false;
    await _streamSub?.cancel();
    await _wsSub?.cancel();
    await _client?.dispose();
    _client = null;
    wsConnected = false;
    bootPhase = BootPhase.keeperMissing;
    bootDetail = 'Session disconnected. Tap Reconnect or Wake Termux.';
    notifyListeners();
  }

  void _upsertEngine(EngineInfo info) {
    final idx = engines.indexWhere((e) => e.id == info.id);
    if (idx >= 0) {
      engines = [...engines]..[idx] = info;
    } else {
      engines = [...engines, info]..sort((a, b) => a.priority.compareTo(b.priority));
    }
  }

  void _upsertSession(SessionSummary summary) {
    final idx = sessions.indexWhere((s) => s.key == summary.key);
    if (idx >= 0) {
      sessions = [...sessions]..[idx] = summary;
    } else {
      sessions = [summary, ...sessions];
    }
  }

  void _onBrokerMessage(Map<String, Object?> msg) {
    final type = msg['type'];
    if (type == 'ready') {
      final rawEngines = msg['engines'];
      if (rawEngines is List) {
        engines = [
          for (final e in rawEngines)
            if (e is Map) EngineInfo.fromJson(e.cast<String, Object?>()),
        ];
        notifyListeners();
      }
      return;
    }
    if (type == 'engine.status' && msg['engine'] is Map) {
      _upsertEngine(EngineInfo.fromJson((msg['engine'] as Map).cast<String, Object?>()));
      notifyListeners();
      return;
    }
    if (type == 'phone.invoke') {
      final callId = msg['callId'] as String?;
      final name = msg['name'] as String?;
      final rawArgs = msg['args'];
      if (callId != null && name != null) {
        final args = rawArgs is Map ? rawArgs.cast<String, Object?>() : const <String, Object?>{};
        unawaited(_handlePhoneInvoke(callId, name, args));
      }
      return;
    }
    if (type == 'event' && msg['event'] is Map) {
      _applyEvent((msg['event'] as Map).cast<String, Object?>());
    }
  }

  Future<void> _handlePhoneInvoke(String callId, String name, Map<String, Object?> args) async {
    final res = await platform.invokePhoneTool(name, args);
    _client?.sendPhoneResult(callId, res);
    unawaited(refreshPhoneStatus());
  }

  void _applyEvent(Map<String, Object?> ev) {
    final eng = ev['engine'] as String?;
    final sid = ev['sessionId'] as String?;
    final type = ev['type'] as String?;
    final data = (ev['data'] is Map) ? (ev['data'] as Map).cast<String, Object?>() : const <String, Object?>{};
    if (eng == null || sid == null || type == null) return;

    final key = '$eng:$sid';
    final isViewingThisSession = isInForeground && eng == activeEngineId && sid == activeSessionId;

    if (type == 'text.delta') {
      final delta = data['text'] as String? ?? '';
      if (delta.isNotEmpty) {
        final prev = _lastSnippetByKey[key] ?? '';
        final next = (prev + delta);
        _lastSnippetByKey[key] = next.length > 220 ? next.substring(next.length - 220) : next;
      }
    } else if (type == 'turn.start') {
      _lastSnippetByKey[key] = '';
    } else if (type == 'session.title' && data['title'] is String) {
      final idx = sessions.indexWhere((s) => s.key == key);
      if (idx >= 0) {
        final old = sessions[idx];
        sessions = [...sessions]
          ..[idx] = SessionSummary(
            key: old.key,
            engine: old.engine,
            id: old.id,
            title: data['title'] as String,
            cwd: old.cwd,
            model: old.model,
            mode: old.mode,
            busy: old.busy,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
            lastSeq: old.lastSeq,
            pendingApprovalCount: old.pendingApprovalCount,
          );
      }
    }

    // Background / inactive-session notifications
    if (!isViewingThisSession) {
      final engLabel = engines.where((e) => e.id == eng).firstOrNull?.name ?? eng;
      if (type == 'approval.request' && notifyOnApproval) {
        final title = '${data['title'] ?? '도구 승인 필요'}';
        final cmd = '${data['command'] ?? ''}'.trim();
        unawaited(
          platform.showNotification(
            id: ++_notifSeq,
            channel: PlatformBridge.channelApprovals,
            title: '$engLabel · 승인 필요',
            body: cmd.isNotEmpty ? '$title: $cmd' : title,
            engine: eng,
            sessionId: sid,
          ),
        );
      } else if (type == 'turn.end' && notifyOnTurnComplete) {
        final status = '${data['status'] ?? 'done'}';
        final err = (data['error'] as String?)?.trim() ?? '';
        final sessTitle = sessions.where((s) => s.key == key).firstOrNull?.title;
        if (status == 'error') {
          unawaited(
            platform.showNotification(
              id: ++_notifSeq,
              channel: PlatformBridge.channelTurns,
              title: '$engLabel 오류',
              body: err.isNotEmpty ? err : '응답 생성 중 오류가 발생했습니다.',
              engine: eng,
              sessionId: sid,
            ),
          );
        } else if (status == 'done') {
          final snippet = (_lastSnippetByKey[key] ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
          final body = snippet.isNotEmpty
              ? snippet
              : (sessTitle != null && sessTitle.isNotEmpty ? '$sessTitle 응답이 완료되었습니다.' : '에이전트 응답이 완료되었습니다.');
          unawaited(
            platform.showNotification(
              id: ++_notifSeq,
              channel: PlatformBridge.channelTurns,
              title: '$engLabel 응답 완료',
              body: body,
              engine: eng,
              sessionId: sid,
            ),
          );
        }
      }
    }

    if (eng != activeEngineId || sid != activeSessionId) {
      notifyListeners();
      return;
    }

    ChatMessage ensureAssistant() {
      if (messages.isNotEmpty && !messages.last.isUser && messages.last.isStreaming) {
        return messages.last;
      }
      final m = ChatMessage(
        id: 'a_${DateTime.now().millisecondsSinceEpoch}',
        role: 'assistant',
        turnId: data['turnId'] as String?,
        status: 'streaming',
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      messages.add(m);
      return m;
    }

    switch (type) {
      case 'message.user':
        if (data['message'] is Map) {
          final incoming = ChatMessage.fromJson((data['message'] as Map).cast<String, Object?>());
          if (!messages.any((m) => m.id == incoming.id)) messages.add(incoming);
        }
        break;
      case 'turn.start':
        ensureAssistant();
        break;
      case 'text.delta':
        final delta = data['text'] as String? ?? '';
        if (delta.isNotEmpty) {
          final m = ensureAssistant();
          if (_needsParaBreakMsgIds.remove(m.id) &&
              m.text.isNotEmpty &&
              !m.text.endsWith('\n') &&
              !delta.startsWith('\n')) {
            m.text += '\n\n';
          }
          m.text += delta;
        }
        break;
      case 'thinking.delta':
        final delta = data['text'] as String? ?? '';
        if (delta.isNotEmpty) ensureAssistant().thinking += delta;
        break;
      case 'tool.call':
        final m = ensureAssistant();
        if (m.text.isNotEmpty) _needsParaBreakMsgIds.add(m.id);
        final item = ToolCallItem.fromJson(data);
        final idx = m.tools.indexWhere((t) => t.callId == item.callId);
        if (idx >= 0) {
          final cur = m.tools[idx];
          if (item.name.isNotEmpty) cur.name = item.name;
          if (item.title.isNotEmpty && (item.title != 'Tool' || cur.title.isEmpty)) cur.title = item.title;
          if (item.input.isNotEmpty) cur.input = item.input;
          if (item.output.isNotEmpty) cur.output = item.output;
          if (item.diff != null && item.diff!.isNotEmpty) cur.diff = item.diff;
          if (item.status.isNotEmpty) cur.status = item.status;
        } else {
          m.tools.add(item);
        }
        break;
      case 'tool.update':
        final m = ensureAssistant();
        if (m.text.isNotEmpty) _needsParaBreakMsgIds.add(m.id);
        final cid = '${data['callId'] ?? ''}';
        var idx = m.tools.indexWhere((t) => t.callId == cid);
        if (idx < 0) {
          m.tools.add(ToolCallItem(callId: cid, name: '${data['name'] ?? 'tool'}', title: '${data['title'] ?? 'Tool'}'));
          idx = m.tools.length - 1;
        }
        final t = m.tools[idx];
        final nextTitle = data['title'] is String ? (data['title'] as String).trim() : '';
        if (nextTitle.isNotEmpty && (nextTitle != 'Tool' || t.title.isEmpty)) t.title = nextTitle;
        if (data['input'] is String && (data['input'] as String).isNotEmpty) t.input = data['input'] as String;
        if (data['outputDelta'] is String) t.output += data['outputDelta'] as String;
        if (data['output'] is String && ((data['output'] as String).isNotEmpty || t.output.isEmpty)) {
          t.output = data['output'] as String;
        }
        if (data['diff'] is String && (data['diff'] as String).isNotEmpty) t.diff = data['diff'] as String;
        if (data['status'] is String && (data['status'] as String).isNotEmpty) t.status = data['status'] as String;
        break;
      case 'approval.request':
        final req = ApprovalRequest.fromJson({...data, 'engine': eng, 'sessionId': sid});
        pendingApprovals.removeWhere((a) => a.approvalId == req.approvalId);
        pendingApprovals.add(req);
        break;
      case 'approval.resolved':
        pendingApprovals.removeWhere((a) => a.approvalId == data['approvalId']);
        break;
      case 'commands.update':
        if (data['commands'] is List) {
          slashCommands = [
            for (final c in data['commands'] as List)
              if (c is Map) SlashCommand.fromJson(c.cast<String, Object?>()),
          ];
        }
        break;
      case 'plan.update':
        if (data['items'] is List) {
          planItems = [
            for (final p in data['items'] as List)
              if (p is Map) PlanItem.fromJson(p.cast<String, Object?>()),
          ];
        }
        break;
      case 'usage.update':
        sessionUsage = UsageStats.fromJson(data);
        break;
      case 'diff.update':
        latestDiff = data['diff'] as String?;
        break;
      case 'turn.end':
        if (messages.isNotEmpty && !messages.last.isUser) {
          final last = messages.last;
          _needsParaBreakMsgIds.remove(last.id);
          final endStatus = '${data['status'] ?? 'done'}';
          if (last.isStreaming) {
            last.status = endStatus;
            last.error = data['error'] as String?;
            last.completedAt = DateTime.now().millisecondsSinceEpoch;
          }
          final settledToolStatus =
              endStatus == 'error' ? 'error' : endStatus == 'cancelled' ? 'cancelled' : 'completed';
          for (final t in last.tools) {
            if (t.status == 'running' || t.status == 'in_progress' || t.status == 'pending') {
              t.status = settledToolStatus;
            }
          }
        }
        if (data['usage'] is Map) {
          sessionUsage = UsageStats.fromJson((data['usage'] as Map).cast<String, Object?>());
        }
        unawaited(platform.endPhoneTurn());
        break;
    }
    _syncKeepAlive();
    _syncExternalProgressTimer();
    notifyListeners();
  }

  @visibleForTesting
  void applyEventForTest(Map<String, Object?> ev) => _applyEvent(ev);

  void _syncKeepAlive({bool forceActive = false}) {
    final shouldKeep = keepAliveDuringTurn && (forceActive || isStreaming || pendingApprovals.isNotEmpty);
    if (shouldKeep && !_keepAliveActive) {
      _keepAliveActive = true;
      final engName = activeEngine?.name ?? activeEngineId;
      platform.startKeepAlive(
        title: '$engName active',
        text: pendingApprovals.isNotEmpty ? 'Waiting for your approval' : 'Streaming response in Termux',
      );
    } else if (!shouldKeep && _keepAliveActive) {
      _keepAliveActive = false;
      platform.stopKeepAlive();
    }
  }

  @override
  void dispose() {
    _externalSyncTimer?.cancel();
    _streamSub?.cancel();
    _wsSub?.cancel();
    _client?.dispose();
    super.dispose();
  }
}
