import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';

class BrokerHttpException implements Exception {
  const BrokerHttpException(this.statusCode, this.message);
  final int statusCode;
  final String message;

  @override
  String toString() => 'BrokerHttpException($statusCode): $message';
}

/// Pure `dart:io` HTTP + WebSocket client to the local Termux `agent-broker`.
class BrokerClient {
  BrokerClient(this.credentials)
      : _http = HttpClient()
          ..connectionTimeout = const Duration(seconds: 4)
          ..idleTimeout = const Duration(seconds: 15);

  BrokerCredentials credentials;
  final HttpClient _http;
  WebSocket? _ws;
  Timer? _reconnectTimer;
  bool _disposed = false;
  int _reconnectAttempt = 0;

  final _streamController = StreamController<Map<String, Object?>>.broadcast();
  Stream<Map<String, Object?>> get stream => _streamController.stream;

  final _wsConnectedController = StreamController<bool>.broadcast();
  Stream<bool> get wsConnected => _wsConnectedController.stream;
  bool _isWsConnected = false;
  bool get isWsConnected => _isWsConnected;

  String? _subEngine;
  String? _subSessionId;
  final Map<String, int> _lastSeqBySession = {};
  String? _brokerInstanceId;

  String _sessionKey(String engine, String sessionId) => '$engine:$sessionId';

  int lastSeqFor(String engine, String sessionId) =>
      _lastSeqBySession[_sessionKey(engine, sessionId)] ?? 0;

  String? get brokerInstanceId => _brokerInstanceId;

  Uri _uri(String path, [Map<String, String>? query]) => Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: credentials.port,
        path: path,
        queryParameters: query,
      );

  Future<Map<String, Object?>> _request(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final req = await _http.openUrl(method, _uri(path, query)).timeout(timeout);
    req.followRedirects = false;
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${credentials.token}');
    req.headers.set(HttpHeaders.hostHeader, '127.0.0.1:${credentials.port}');
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      req.headers.contentType = ContentType.json;
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    final res = await req.close().timeout(timeout);
    final text = await res.transform(utf8.decoder).join().timeout(timeout);
    Map<String, Object?>? decoded;
    if (text.isNotEmpty) {
      try {
        final obj = jsonDecode(text);
        if (obj is Map) decoded = obj.cast<String, Object?>();
      } catch (_) {}
    }
    if (res.statusCode >= 400) {
      final errObj = decoded?['error'];
      final msg = errObj is Map ? '${errObj['message'] ?? text}' : text;
      throw BrokerHttpException(res.statusCode, msg.isEmpty ? 'HTTP ${res.statusCode}' : msg);
    }
    return decoded ?? const {};
  }

  Future<Map<String, Object?>> ping() =>
      _request('GET', '/v1/ping', timeout: const Duration(seconds: 3));

  Future<List<EngineInfo>> listEngines() async {
    final res = await _request('GET', '/v1/engines');
    final list = res['engines'];
    if (list is! List) return const [];
    return [for (final e in list) if (e is Map) EngineInfo.fromJson(e.cast<String, Object?>())];
  }

  Future<List<EngineInfo>> addCustomAcp({
    required String key,
    required String name,
    required String command,
    required List<String> args,
  }) async {
    final res = await _request('POST', '/v1/engines/custom-acp', body: {
      'key': key,
      'name': name,
      'command': command,
      'args': args,
    });
    final list = res['engines'];
    if (list is! List) return listEngines();
    return [for (final e in list) if (e is Map) EngineInfo.fromJson(e.cast<String, Object?>())];
  }

  Future<List<EngineInfo>> removeCustomAcp(String id) async {
    final res = await _request('DELETE', '/v1/engines/custom-acp/$id');
    final list = res['engines'];
    if (list is! List) return listEngines();
    return [for (final e in list) if (e is Map) EngineInfo.fromJson(e.cast<String, Object?>())];
  }

  Future<EngineInfo> startEngine(String engineId, {String? cwd, String? mode}) async {
    final res = await _request(
      'POST',
      '/v1/engines/$engineId/start',
      body: {
        if (cwd != null && cwd.isNotEmpty) 'cwd': cwd,
        if (mode != null && mode.isNotEmpty) 'mode': mode,
      },
      timeout: const Duration(seconds: 35),
    );
    return EngineInfo.fromJson((res['engine'] as Map).cast<String, Object?>());
  }

  Future<EngineInfo> stopEngine(String engineId) async {
    final res = await _request('POST', '/v1/engines/$engineId/stop', body: const {});
    return EngineInfo.fromJson((res['engine'] as Map).cast<String, Object?>());
  }

  Future<EngineInfo> restartEngine(String engineId, {String? cwd, String? mode}) async {
    final res = await _request(
      'POST',
      '/v1/engines/$engineId/restart',
      body: {
        if (cwd != null && cwd.isNotEmpty) 'cwd': cwd,
        if (mode != null && mode.isNotEmpty) 'mode': mode,
      },
      timeout: const Duration(seconds: 35),
    );
    return EngineInfo.fromJson((res['engine'] as Map).cast<String, Object?>());
  }

  Future<List<String>> getLogs(String engineId, {int tail = 200}) async {
    final res = await _request('GET', '/v1/engines/$engineId/logs', query: {'tail': '$tail'});
    final lines = res['lines'];
    if (lines is! List) return const [];
    return [for (final l in lines) '$l'];
  }

  Future<String> rotateToken() async {
    final res = await _request('POST', '/v1/token/rotate', body: const {});
    final next = '${res['token'] ?? ''}';
    if (next.length >= 32) {
      credentials = BrokerCredentials(host: credentials.host, port: credentials.port, token: next);
    }
    return next;
  }

  // Workspace FS
  Future<({String root, String rel, List<FsEntry> entries})> listDir(String root, {String rel = '.'}) async {
    final res = await _request('GET', '/v1/fs/list', query: {'root': root, 'path': rel});
    final raw = res['entries'];
    return (
      root: '${res['root'] ?? root}',
      rel: '${res['rel'] ?? rel}',
      entries: raw is List
          ? [for (final e in raw) if (e is Map) FsEntry.fromJson(e.cast<String, Object?>())]
          : const <FsEntry>[],
    );
  }

  Future<({String path, String content, bool truncated, bool isBinary, int size})> readFile(
    String root,
    String rel,
  ) async {
    final res = await _request('GET', '/v1/fs/read', query: {'root': root, 'path': rel});
    return (
      path: '${res['path'] ?? rel}',
      content: '${res['content'] ?? ''}',
      truncated: res['truncated'] == true,
      isBinary: res['isBinary'] == true,
      size: (res['size'] as num?)?.toInt() ?? 0,
    );
  }

  Future<List<FsEntry>> searchFiles(String root, String query, {int limit = 25}) async {
    final res = await _request('GET', '/v1/fs/search', query: {'root': root, 'q': query, 'limit': '$limit'});
    final raw = res['files'];
    if (raw is! List) return const [];
    return [
      for (final f in raw)
        if (f is Map) FsEntry(name: '${f['name'] ?? ''}', path: '${f['path'] ?? ''}', isDir: false),
    ];
  }

  // Attachments
  Future<AttachmentMeta> uploadAttachment({
    required String name,
    required String mimeType,
    required String base64,
  }) async {
    final res = await _request(
      'POST',
      '/v1/attachments',
      body: {'name': name, 'mimeType': mimeType, 'base64': base64},
      timeout: const Duration(seconds: 30),
    );
    return AttachmentMeta.fromJson((res['attachment'] as Map).cast<String, Object?>());
  }

  // Terminal runner
  Future<TerminalResult> execTerminal(String command, {required String cwd}) async {
    final res = await _request(
      'POST',
      '/v1/terminal/exec',
      body: {'command': command, 'cwd': cwd},
      timeout: const Duration(seconds: 70),
    );
    return TerminalResult.fromJson(res);
  }

  // Sessions
  Future<List<SessionSummary>> listSessions({String? engine}) async {
    final res = await _request(
      'GET',
      '/v1/sessions',
      query: engine == null ? null : {'engine': engine},
    );
    final list = res['sessions'];
    if (list is! List) return const [];
    return [for (final s in list) if (s is Map) SessionSummary.fromJson(s.cast<String, Object?>())];
  }

  Future<SessionSummary> createSession(String engine, {String? cwd, String? model, String? mode}) async {
    final res = await _request(
      'POST',
      '/v1/sessions',
      body: {
        'engine': engine,
        if (cwd != null && cwd.isNotEmpty) 'cwd': cwd,
        if (model != null && model.isNotEmpty) 'model': model,
        if (mode != null && mode.isNotEmpty) 'mode': mode,
      },
      timeout: const Duration(seconds: 35),
    );
    return SessionSummary.fromJson((res['session'] as Map).cast<String, Object?>());
  }

  Future<SessionSnapshot> getSessionMessages(String engine, String sessionId, {bool refresh = false}) async {
    final res = await _request(
      'GET',
      '/v1/sessions/$engine/${Uri.encodeComponent(sessionId)}/messages',
      query: refresh ? const {'refresh': '1'} : null,
      timeout: const Duration(seconds: 45),
    );
    final snap = SessionSnapshot.fromJson(res);
    final key = _sessionKey(engine, sessionId);
    final prev = _lastSeqBySession[key] ?? 0;
    if (snap.lastSeq > prev) _lastSeqBySession[key] = snap.lastSeq;
    return snap;
  }

  Future<SessionSummary> renameSession(String engine, String sessionId, String title) async {
    final res = await _request(
      'PATCH',
      '/v1/sessions/$engine/${Uri.encodeComponent(sessionId)}',
      body: {'title': title},
    );
    return SessionSummary.fromJson((res['session'] as Map).cast<String, Object?>());
  }

  Future<void> deleteSession(String engine, String sessionId) async {
    await _request('DELETE', '/v1/sessions/$engine/${Uri.encodeComponent(sessionId)}');
  }

  Future<SessionSummary> forkSession(String engine, String sessionId) async {
    final res = await _request(
      'POST',
      '/v1/sessions/$engine/${Uri.encodeComponent(sessionId)}/fork',
      body: const {},
    );
    return SessionSummary.fromJson((res['session'] as Map).cast<String, Object?>());
  }

  Future<void> compactSession(String engine, String sessionId) async {
    await _request(
      'POST',
      '/v1/sessions/$engine/${Uri.encodeComponent(sessionId)}/compact',
      body: const {},
    );
  }

  Future<SessionSummary> setSessionModel(String engine, String sessionId, String model) async {
    final res = await _request(
      'POST',
      '/v1/sessions/$engine/${Uri.encodeComponent(sessionId)}/model',
      body: {'model': model},
    );
    return SessionSummary.fromJson((res['session'] as Map).cast<String, Object?>());
  }

  Future<SessionSummary> setSessionMode(String engine, String sessionId, String mode) async {
    final res = await _request(
      'POST',
      '/v1/sessions/$engine/${Uri.encodeComponent(sessionId)}/mode',
      body: {'mode': mode},
    );
    return SessionSummary.fromJson((res['session'] as Map).cast<String, Object?>());
  }

  Future<void> prompt(
    String engine,
    String sessionId,
    String text, {
    String? requestId,
    List<String> attachmentIds = const [],
  }) async {
    await _request(
      'POST',
      '/v1/sessions/$engine/${Uri.encodeComponent(sessionId)}/prompt',
      body: {
        'text': text,
        'requestId': ?requestId,
        if (attachmentIds.isNotEmpty) 'attachmentIds': attachmentIds,
      },
      timeout: const Duration(seconds: 65),
    );
  }

  Future<void> cancel(String engine, String sessionId) async {
    await _request('POST', '/v1/sessions/$engine/${Uri.encodeComponent(sessionId)}/cancel', body: const {});
  }

  Future<void> approve(String engine, String sessionId, String approvalId, String decision) async {
    await _request(
      'POST',
      '/v1/sessions/$engine/${Uri.encodeComponent(sessionId)}/approve',
      body: {'approvalId': approvalId, 'decision': decision},
    );
  }

  void trackSubscription(String engine, String sessionId, {int afterSeq = 0}) {
    _subEngine = engine;
    _subSessionId = sessionId;
    final key = _sessionKey(engine, sessionId);
    final prev = _lastSeqBySession[key] ?? 0;
    if (afterSeq > prev) _lastSeqBySession[key] = afterSeq;
    _sendSubscribe();
  }

  /// Processes a decoded WebSocket message from the broker, updating
  /// per-session sequence cursors and resetting them if `instanceId` changes.
  void processIncomingMessage(Map<String, Object?> map) {
    if (map['type'] == 'ready') {
      final nextInstanceId = map['instanceId'] as String?;
      if (nextInstanceId != null && nextInstanceId.isNotEmpty) {
        final instanceChanged = _brokerInstanceId != null && _brokerInstanceId != nextInstanceId;
        _brokerInstanceId = nextInstanceId;
        if (instanceChanged) {
          _lastSeqBySession.clear();
          _sendSubscribe();
        }
      }
    }
    final ev = map['event'];
    if (ev is Map) {
      final eng = ev['engine'] as String?;
      final sid = ev['sessionId'] as String?;
      final seq = (ev['seq'] as num?)?.toInt();
      if (eng != null && sid != null && seq != null) {
        final key = _sessionKey(eng, sid);
        final prev = _lastSeqBySession[key] ?? 0;
        if (seq > prev) _lastSeqBySession[key] = seq;
      }
    }
    if (!_streamController.isClosed) {
      _streamController.add(map);
    }
  }

  void connectStream() {
    if (_disposed) return;
    _reconnectTimer?.cancel();
    _openWs();
  }

  Future<void> _openWs() async {
    if (_disposed) return;
    try {
      await _ws?.close();
    } catch (_) {}
    _ws = null;

    final wsUri = 'ws://127.0.0.1:${credentials.port}/v1/stream';
    try {
      final ws = await WebSocket.connect(
        wsUri,
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer ${credentials.token}',
          HttpHeaders.hostHeader: '127.0.0.1:${credentials.port}',
        },
      ).timeout(const Duration(seconds: 5));

      if (_disposed) {
        await ws.close();
        return;
      }

      ws.pingInterval = const Duration(seconds: 20);
      _ws = ws;
      _reconnectAttempt = 0;
      _setWsConnected(true);
      _sendSubscribe();

      ws.listen(
        (raw) {
          if (raw is! String) return;
          try {
            final parsed = jsonDecode(raw);
            if (parsed is Map) {
              processIncomingMessage(parsed.cast<String, Object?>());
            }
          } catch (_) {}
        },
        onDone: _scheduleReconnect,
        onError: (_) => _scheduleReconnect(),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void sendPhoneResult(String callId, Map<String, Object?> result) {
    final ws = _ws;
    if (ws == null || ws.readyState != WebSocket.open) return;
    ws.add(jsonEncode({
      'type': 'phone.result',
      'callId': callId,
      'result': result,
    }));
  }

  void _sendSubscribe() {
    final ws = _ws;
    if (ws == null || ws.readyState != WebSocket.open) return;
    final eng = _subEngine;
    final sid = _subSessionId;
    if (eng != null && sid != null) {
      ws.add(jsonEncode({
        'type': 'subscribe',
        'engine': eng,
        'sessionId': sid,
        'afterSeq': lastSeqFor(eng, sid),
      }));
    }
  }

  void _setWsConnected(bool value) {
    if (_isWsConnected == value) return;
    _isWsConnected = value;
    if (!_wsConnectedController.isClosed) _wsConnectedController.add(value);
  }

  void _scheduleReconnect() {
    _setWsConnected(false);
    if (_disposed) return;
    _reconnectTimer?.cancel();
    final delays = [500, 1000, 2000, 4000, 8000];
    final ms = delays[_reconnectAttempt < delays.length ? _reconnectAttempt : delays.length - 1];
    _reconnectAttempt++;
    _reconnectTimer = Timer(Duration(milliseconds: ms), _openWs);
  }

  Future<void> dispose() async {
    _disposed = true;
    _reconnectTimer?.cancel();
    try {
      await _ws?.close();
    } catch (_) {}
    _http.close(force: true);
    await _streamController.close();
    await _wsConnectedController.close();
  }
}
