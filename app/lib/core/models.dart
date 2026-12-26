class BrokerCredentials {
  const BrokerCredentials({
    required this.host,
    required this.port,
    required this.token,
  });

  final String host;
  final int port;
  final String token;

  Uri get baseUri => Uri(scheme: 'http', host: '127.0.0.1', port: port);

  Map<String, Object?> toJson() => {'host': host, 'port': port, 'token': token};

  /// Strict validation against malicious or tampered shared-storage beacons.
  static BrokerCredentials? tryParseBeacon(
    Map<String, Object?> raw, {
    DateTime? now,
    int maxAgeSeconds = 90,
  }) {
    final host = raw['host'];
    final portRaw = raw['port'];
    final token = raw['token'];
    if (host != '127.0.0.1') return null;
    final port = portRaw is num ? portRaw.toInt() : int.tryParse('$portRaw');
    if (port == null || port < 1024 || port > 65535) return null;
    if (token is! String || token.trim().length < 32) return null;

    final tsRaw = raw['ts'];
    if (tsRaw is num) {
      final currentEpoch = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
      final age = currentEpoch - tsRaw.toInt();
      if (age > maxAgeSeconds || age < -30) return null;
    }

    return BrokerCredentials(host: '127.0.0.1', port: port, token: token.trim());
  }

  static BrokerCredentials? fromStoredJson(Map<String, Object?> raw) {
    final host = raw['host'];
    final portRaw = raw['port'];
    final token = raw['token'];
    if (host != '127.0.0.1') return null;
    final port = portRaw is num ? portRaw.toInt() : int.tryParse('$portRaw');
    if (port == null || port < 1024 || port > 65535) return null;
    if (token is! String || token.trim().length < 16) return null;
    return BrokerCredentials(host: '127.0.0.1', port: port, token: token.trim());
  }
}

class ModelOption {
  const ModelOption({required this.id, required this.name});

  final String id;
  final String name;

  factory ModelOption.fromJson(Map<String, Object?> json) => ModelOption(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? json['id'] ?? ''}',
      );
}

class EngineInfo {
  const EngineInfo({
    required this.id,
    required this.name,
    required this.priority,
    required this.protocol,
    required this.status,
    required this.installed,
    this.custom = false,
    this.command,
    this.pid,
    this.startedAt,
    this.error,
    this.cwd = '/',
    this.mode,
    this.binaryPath,
    this.models = const [],
  });

  final String id;
  final String name;
  final int priority;
  final String protocol;
  final String status;
  final bool installed;
  final bool custom;
  final String? command;
  final int? pid;
  final int? startedAt;
  final String? error;
  final String cwd;
  final String? mode;
  final String? binaryPath;
  final List<ModelOption> models;

  bool get isRunning => status == 'running';
  bool get isStarting => status == 'starting';

  factory EngineInfo.fromJson(Map<String, Object?> json) {
    final rawModels = json['models'];
    return EngineInfo(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? json['id'] ?? ''}',
      priority: (json['priority'] as num?)?.toInt() ?? 99,
      protocol: '${json['protocol'] ?? ''}',
      status: '${json['status'] ?? 'stopped'}',
      installed: json['installed'] == true,
      custom: json['custom'] == true,
      command: json['command'] as String?,
      pid: (json['pid'] as num?)?.toInt(),
      startedAt: (json['startedAt'] as num?)?.toInt(),
      error: json['error'] as String?,
      cwd: '${json['cwd'] ?? '/'}',
      mode: json['mode'] as String?,
      binaryPath: json['binaryPath'] as String?,
      models: rawModels is List
          ? [for (final m in rawModels) if (m is Map) ModelOption.fromJson(m.cast<String, Object?>())]
          : const [],
    );
  }
}

class UsageStats {
  const UsageStats({this.inputTokens, this.outputTokens, this.used, this.max, this.cost});

  final int? inputTokens;
  final int? outputTokens;
  final int? used;
  final int? max;
  final Object? cost;

  factory UsageStats.fromJson(Map<String, Object?> json) => UsageStats(
        inputTokens: (json['inputTokens'] as num?)?.toInt(),
        outputTokens: (json['outputTokens'] as num?)?.toInt(),
        used: (json['used'] as num?)?.toInt(),
        max: (json['max'] as num?)?.toInt(),
        cost: json['cost'],
      );
}

class SessionSummary {
  const SessionSummary({
    required this.key,
    required this.engine,
    required this.id,
    required this.title,
    required this.cwd,
    this.model,
    this.mode = 'auto',
    this.busy = false,
    required this.updatedAt,
    this.lastSeq = 0,
    this.pendingApprovalCount = 0,
    this.usage,
  });

  final String key;
  final String engine;
  final String id;
  final String title;
  final String cwd;
  final String? model;
  final String mode;
  final bool busy;
  final int updatedAt;
  final int lastSeq;
  final int pendingApprovalCount;
  final UsageStats? usage;

  factory SessionSummary.fromJson(Map<String, Object?> json) => SessionSummary(
        key: '${json['key'] ?? '${json['engine']}:${json['id']}'}',
        engine: '${json['engine'] ?? ''}',
        id: '${json['id'] ?? ''}',
        title: '${json['title'] ?? 'New Chat'}',
        cwd: '${json['cwd'] ?? '/'}',
        model: json['model'] as String?,
        mode: '${json['mode'] ?? 'auto'}',
        busy: json['busy'] == true,
        updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
        lastSeq: (json['lastSeq'] as num?)?.toInt() ?? 0,
        pendingApprovalCount: (json['pendingApprovalCount'] as num?)?.toInt() ?? 0,
        usage: json['usage'] is Map ? UsageStats.fromJson((json['usage'] as Map).cast<String, Object?>()) : null,
      );
}

class AttachmentMeta {
  const AttachmentMeta({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.size,
  });

  final String id;
  final String name;
  final String mimeType;
  final int size;

  bool get isImage => mimeType.startsWith('image/');

  factory AttachmentMeta.fromJson(Map<String, Object?> json) => AttachmentMeta(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? 'file'}',
        mimeType: '${json['mimeType'] ?? 'application/octet-stream'}',
        size: (json['size'] as num?)?.toInt() ?? 0,
      );
}

class PlanItem {
  const PlanItem({required this.content, required this.status});

  final String content;
  final String status; // pending | in_progress | completed

  factory PlanItem.fromJson(Map<String, Object?> json) => PlanItem(
        content: '${json['content'] ?? ''}',
        status: '${json['status'] ?? 'pending'}',
      );
}

class ToolCallItem {
  ToolCallItem({
    required this.callId,
    required this.name,
    required this.title,
    this.input = '',
    this.output = '',
    this.diff,
    this.status = 'running',
  });

  final String callId;
  String name;
  String title;
  String input;
  String output;
  String? diff;
  String status;

  factory ToolCallItem.fromJson(Map<String, Object?> json) => ToolCallItem(
        callId: '${json['callId'] ?? ''}',
        name: '${json['name'] ?? 'tool'}',
        title: '${json['title'] ?? json['name'] ?? 'Tool'}',
        input: '${json['input'] ?? ''}',
        output: '${json['output'] ?? ''}',
        diff: json['diff'] as String?,
        status: '${json['status'] ?? 'running'}',
      );
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.role,
    this.turnId,
    this.text = '',
    this.thinking = '',
    List<ToolCallItem>? tools,
    List<AttachmentMeta>? attachments,
    this.status = 'done',
    this.error,
    required this.createdAt,
    this.completedAt,
  })  : tools = tools ?? [],
        attachments = attachments ?? [];

  final String id;
  final String role;
  final String? turnId;
  String text;
  String thinking;
  final List<ToolCallItem> tools;
  final List<AttachmentMeta> attachments;
  String status;
  String? error;
  final int createdAt;
  int? completedAt;

  bool get isUser => role == 'user';
  bool get isStreaming => status == 'streaming';

  int? get elapsedMs => completedAt != null && createdAt > 0 ? completedAt! - createdAt : null;

  factory ChatMessage.fromJson(Map<String, Object?> json) {
    final rawTools = json['tools'];
    final rawAtts = json['attachments'];
    return ChatMessage(
      id: '${json['id'] ?? ''}',
      role: '${json['role'] ?? 'assistant'}',
      turnId: json['turnId'] as String?,
      text: '${json['text'] ?? ''}',
      thinking: '${json['thinking'] ?? ''}',
      tools: rawTools is List
          ? [for (final t in rawTools) if (t is Map) ToolCallItem.fromJson(t.cast<String, Object?>())]
          : [],
      attachments: rawAtts is List
          ? [for (final a in rawAtts) if (a is Map) AttachmentMeta.fromJson(a.cast<String, Object?>())]
          : [],
      status: '${json['status'] ?? 'done'}',
      error: json['error'] as String?,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      completedAt: (json['completedAt'] as num?)?.toInt(),
    );
  }
}

class ApprovalOption {
  const ApprovalOption({required this.id, required this.label});

  final String id;
  final String label;

  factory ApprovalOption.fromJson(Map<String, Object?> json) => ApprovalOption(
        id: '${json['id'] ?? ''}',
        label: '${json['label'] ?? json['id'] ?? ''}',
      );
}

class ApprovalRequest {
  const ApprovalRequest({
    required this.approvalId,
    required this.engine,
    required this.sessionId,
    required this.toolName,
    required this.title,
    required this.command,
    this.diff,
    required this.options,
  });

  final String approvalId;
  final String engine;
  final String sessionId;
  final String toolName;
  final String title;
  final String command;
  final String? diff;
  final List<ApprovalOption> options;

  factory ApprovalRequest.fromJson(Map<String, Object?> json) {
    final opts = json['options'];
    return ApprovalRequest(
      approvalId: '${json['approvalId'] ?? ''}',
      engine: '${json['engine'] ?? ''}',
      sessionId: '${json['sessionId'] ?? ''}',
      toolName: '${json['toolName'] ?? 'tool'}',
      title: '${json['title'] ?? 'Approval required'}',
      command: '${json['command'] ?? ''}',
      diff: json['diff'] as String?,
      options: opts is List
          ? [for (final o in opts) if (o is Map) ApprovalOption.fromJson(o.cast<String, Object?>())]
          : const [
              ApprovalOption(id: 'allow_once', label: 'Allow Once'),
              ApprovalOption(id: 'allow_session', label: 'Always Allow'),
              ApprovalOption(id: 'deny', label: 'Deny'),
            ],
    );
  }
}

class SlashCommand {
  const SlashCommand({required this.name, this.description = '', this.hint = ''});

  final String name;
  final String description;
  final String hint;

  factory SlashCommand.fromJson(Map<String, Object?> json) => SlashCommand(
        name: '${json['name'] ?? ''}',
        description: '${json['description'] ?? ''}',
        hint: '${json['hint'] ?? ''}',
      );
}

class FsEntry {
  const FsEntry({
    required this.name,
    required this.path,
    required this.isDir,
    this.size = 0,
  });

  final String name;
  final String path;
  final bool isDir;
  final int size;

  factory FsEntry.fromJson(Map<String, Object?> json) => FsEntry(
        name: '${json['name'] ?? ''}',
        path: '${json['path'] ?? ''}',
        isDir: json['isDir'] == true,
        size: (json['size'] as num?)?.toInt() ?? 0,
      );
}

class TerminalResult {
  const TerminalResult({
    required this.exitCode,
    required this.durationMs,
    required this.cwd,
    required this.stdout,
    required this.stderr,
    this.timedOut = false,
  });

  final int exitCode;
  final int durationMs;
  final String cwd;
  final String stdout;
  final String stderr;
  final bool timedOut;

  factory TerminalResult.fromJson(Map<String, Object?> json) => TerminalResult(
        exitCode: (json['exitCode'] as num?)?.toInt() ?? -1,
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        cwd: '${json['cwd'] ?? '/'}',
        stdout: '${json['stdout'] ?? ''}',
        stderr: '${json['stderr'] ?? ''}',
        timedOut: json['timedOut'] == true,
      );
}

class SessionSnapshot {
  const SessionSnapshot({
    required this.session,
    required this.messages,
    required this.commands,
    required this.plan,
    required this.pendingApprovals,
    this.diff,
    this.usage,
    required this.lastSeq,
  });

  final SessionSummary session;
  final List<ChatMessage> messages;
  final List<SlashCommand> commands;
  final List<PlanItem> plan;
  final List<ApprovalRequest> pendingApprovals;
  final String? diff;
  final UsageStats? usage;
  final int lastSeq;

  factory SessionSnapshot.fromJson(Map<String, Object?> json) {
    final rawMsgs = json['messages'];
    final rawCmds = json['commands'];
    final rawPlan = json['plan'];
    final rawAprs = json['pendingApprovals'];
    return SessionSnapshot(
      session: SessionSummary.fromJson((json['session'] as Map).cast<String, Object?>()),
      messages: rawMsgs is List
          ? [for (final m in rawMsgs) if (m is Map) ChatMessage.fromJson(m.cast<String, Object?>())]
          : [],
      commands: rawCmds is List
          ? [for (final c in rawCmds) if (c is Map) SlashCommand.fromJson(c.cast<String, Object?>())]
          : [],
      plan: rawPlan is List
          ? [for (final p in rawPlan) if (p is Map) PlanItem.fromJson(p.cast<String, Object?>())]
          : [],
      pendingApprovals: rawAprs is List
          ? [for (final a in rawAprs) if (a is Map) ApprovalRequest.fromJson(a.cast<String, Object?>())]
          : [],
      diff: json['diff'] as String?,
      usage: json['usage'] is Map ? UsageStats.fromJson((json['usage'] as Map).cast<String, Object?>()) : null,
      lastSeq: (json['lastSeq'] as num?)?.toInt() ?? 0,
    );
  }
}
