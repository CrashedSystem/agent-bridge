// Priority 1 Adapter: OpenCode via official ACP (`opencode acp`, JSON-RPC 2.0 over stdio).
// Supports streaming text/thinking, tool calls, diffs, Plan/Todo, bidirectional permissions,
// image attachments, model selection, session fork/compact/rename/delete, and slash commands.
import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import { StdioJsonRpc } from '../jsonrpc.mjs';

function extractText(content) {
  if (!content) return '';
  if (typeof content === 'string') return content;
  if (Array.isArray(content)) return content.map(extractText).filter(Boolean).join('\n');
  if (typeof content === 'object') {
    if (content.type === 'text' && typeof content.text === 'string') return content.text;
    if (content.type === 'content' && content.content) return extractText(content.content);
    if (typeof content.text === 'string') return content.text;
  }
  return '';
}

function extractDiff(call) {
  if (!Array.isArray(call?.content)) return null;
  const diffs = call.content
    .filter((item) => item && item.type === 'diff')
    .map((d) => {
      const filePath = d.path || 'file';
      const oldText = typeof d.oldText === 'string' ? d.oldText : '';
      const newText = typeof d.newText === 'string' ? d.newText : '';
      const oldLines = oldText ? oldText.split('\n').map((l) => `-${l}`).join('\n') : '';
      const newLines = newText ? newText.split('\n').map((l) => `+${l}`).join('\n') : '';
      return `--- a/${filePath}\n+++ b/${filePath}\n@@ -1 +1 @@\n${[oldLines, newLines].filter(Boolean).join('\n')}`;
    });
  return diffs.length ? diffs.join('\n\n') : null;
}

export class OpenCodeAdapter {
  constructor({ store, log }) {
    this.id = 'opencode';
    this.name = 'OpenCode';
    this.priority = 1;
    this.store = store;
    this.log = log;
    this.status = 'stopped';
    this.error = null;
    this.pid = null;
    this.startedAt = null;
    this.child = null;
    this.rpc = null;
    this.capabilities = null;
    this.models = [];
    this.defaultCwd = process.env.AGENT_BRIDGE_CWD || process.env.HOME || '/';
    this._approvals = new Map();
  }

  info() {
    return {
      id: this.id,
      name: this.name,
      priority: this.priority,
      protocol: 'acp-stdio',
      status: this.status,
      pid: this.pid,
      startedAt: this.startedAt,
      error: this.error,
      cwd: this.defaultCwd,
      models: this.models,
    };
  }

  _commandSpec() {
    if (process.env.AGENT_BRIDGE_OPENCODE_CMD) {
      const parts = process.env.AGENT_BRIDGE_OPENCODE_CMD.split(/\s+/).filter(Boolean);
      return { cmd: parts[0], args: parts.slice(1) };
    }
    return { cmd: 'opencode', args: ['acp'] };
  }

  async start({ cwd } = {}) {
    if (this.status === 'running' && this.child && !this.child.killed) {
      return this.info();
    }
    if (cwd) this.defaultCwd = cwd;
    this.status = 'starting';
    this.error = null;

    const { cmd, args } = this._commandSpec();
    this.log(`starting: ${cmd} ${args.join(' ')}`);

    const child = spawn(cmd, args, {
      cwd: this.defaultCwd,
      env: { ...process.env },
      stdio: ['pipe', 'pipe', 'pipe'],
    });

    this.child = child;
    this.pid = child.pid || null;

    child.stderr.setEncoding('utf8');
    child.stderr.on('data', (chunk) => {
      for (const line of chunk.split(/\r?\n/)) {
        if (line.trim()) this.log(`[stderr] ${line}`);
      }
    });

    const rpc = new StdioJsonRpc(child);
    this.rpc = rpc;

    rpc.on('notification', (method, params) => this._onNotification(method, params));
    rpc.on('request', (id, method, params) => this._onServerRequest(id, method, params));
    rpc.on('nonjson', (line) => this.log(`[stdout] ${line}`));
    rpc.on('close', (err) => {
      if (this.child === child) {
        this.status = 'stopped';
        this.pid = null;
        this.child = null;
        this.rpc = null;
        if (err && !this._stopping) {
          this.error = err.message;
          this.log(`closed unexpectedly: ${err.message}`);
        }
        this._stopping = false;
        this._rejectAllApprovals();
        this.store.emit('engine', this.info());
      }
    });

    try {
      const init = await rpc.request(
        'initialize',
        {
          protocolVersion: 1,
          clientCapabilities: {
            fs: { readTextFile: false, writeTextFile: false },
            terminal: false,
          },
          clientInfo: { name: 'agent-bridge', version: '0.2.0' },
        },
        { timeoutMs: 20_000 },
      );
      this.capabilities = init?.agentCapabilities || {};
      this.status = 'running';
      this.startedAt = Date.now();
      this.log(`initialized ACP (protocol=${init?.protocolVersion ?? 1})`);
      this.store.emit('engine', this.info());
      return this.info();
    } catch (err) {
      this.error = err.message;
      this.status = 'error';
      this.log(`initialize failed: ${err.message}`);
      await this.stop();
      throw err;
    }
  }

  async stop() {
    this._stopping = true;
    this._rejectAllApprovals();
    if (this.child) {
      const c = this.child;
      this.child = null;
      this.rpc = null;
      this.pid = null;
      try {
        c.kill('SIGTERM');
      } catch {}
      await new Promise((resolve) => {
        const t = setTimeout(() => {
          try {
            c.kill('SIGKILL');
          } catch {}
          resolve();
        }, 2000);
        t.unref?.();
        c.once('exit', () => {
          clearTimeout(t);
          resolve();
        });
      });
    }
    this.status = 'stopped';
    this.store.emit('engine', this.info());
    return this.info();
  }

  async ensureRunning() {
    if (this.status !== 'running' || !this.rpc) {
      await this.start();
    }
  }

  async createSession({ cwd, model } = {}) {
    await this.ensureRunning();
    const targetCwd = cwd || this.defaultCwd;
    const res = await this.rpc.request('session/new', {
      cwd: targetCwd,
      mcpServers: [],
    });
    const sessionId = res?.sessionId || `oc_${crypto.randomUUID()}`;
    if (Array.isArray(res?.models?.availableModels)) {
      this.models = res.models.availableModels.map((m) => ({
        id: m.modelId || m.id || String(m),
        name: m.name || m.modelId || String(m),
      }));
      this.store.emit('engine', this.info());
    }
    const activeModel = model || res?.models?.currentModelId || null;
    if (model && model !== res?.models?.currentModelId) {
      await this.setModel(sessionId, model).catch(() => {});
    }
    const rec = this.store.upsertSession(this.id, sessionId, {
      cwd: targetCwd,
      model: activeModel,
    });
    return this.store.summaryOf(rec);
  }

  async listSessions() {
    return this.store.list(this.id);
  }

  async setModel(sessionId, model) {
    await this.ensureRunning();
    try {
      await this.rpc.request('session/set_model', { sessionId, modelId: model });
    } catch {
      try {
        await this.rpc.request('session/set_config_option', { sessionId, configId: 'model', value: model });
      } catch {}
    }
    const rec = this.store.upsertSession(this.id, sessionId, { model });
    return this.store.summaryOf(rec);
  }

  async renameSession(sessionId, title) {
    const rec = this.store.upsertSession(this.id, sessionId, { title });
    this.store.emitEvent(this.id, sessionId, 'session.title', { title });
    return this.store.summaryOf(rec);
  }

  async deleteSession(sessionId) {
    this.store.delete(this.id, sessionId);
    return { deleted: true };
  }

  async forkSession(sessionId) {
    await this.ensureRunning();
    const orig = this.store.get(this.id, sessionId);
    try {
      const res = await this.rpc.request('session/fork', { sessionId, cwd: orig?.cwd || this.defaultCwd });
      const newId = res?.sessionId || `oc_${crypto.randomUUID()}`;
      const rec = this.store.upsertSession(this.id, newId, {
        title: `${orig?.title || 'Chat'} (fork)`,
        cwd: orig?.cwd || this.defaultCwd,
        model: orig?.model || null,
      });
      return this.store.summaryOf(rec);
    } catch {
      return this.createSession({ cwd: orig?.cwd || this.defaultCwd, model: orig?.model });
    }
  }

  async compactSession(sessionId) {
    await this.ensureRunning();
    return this.prompt(sessionId, { text: '/compact' });
  }

  async prompt(sessionId, { text, requestId, resolvedAttachments = [] } = {}) {
    await this.ensureRunning();
    this.store.appendUserMessage(this.id, sessionId, { requestId, text, attachments: resolvedAttachments });
    const turnId = `oc_turn_${Date.now()}`;
    this.store.emitEvent(this.id, sessionId, 'turn.start', { turnId });

    const promptBlocks = [];
    if (text) promptBlocks.push({ type: 'text', text });
    for (const att of resolvedAttachments) {
      if (att.mimeType.startsWith('image/') && att.base64) {
        promptBlocks.push({ type: 'image', mimeType: att.mimeType, data: att.base64 });
      } else {
        promptBlocks.push({
          type: 'resource_link',
          uri: `file://${att.path}`,
          name: att.name,
          mimeType: att.mimeType,
        });
      }
    }

    this.rpc
      .request('session/prompt', { sessionId, prompt: promptBlocks }, { timeoutMs: 0 })
      .then((res) => {
        const stopReason = res?.stopReason || 'end_turn';
        this.store.emitEvent(this.id, sessionId, 'turn.end', {
          turnId,
          status: stopReason === 'cancelled' ? 'cancelled' : 'done',
          stopReason,
          usage: res?.usage || null,
        });
      })
      .catch((err) => {
        this.store.emitEvent(this.id, sessionId, 'turn.end', {
          turnId,
          status: 'error',
          error: err.message,
        });
      });

    return { accepted: true, turnId };
  }

  async cancel(sessionId) {
    if (!this.rpc) return { accepted: false };
    this.rpc.notify('session/cancel', { sessionId });
    return { accepted: true };
  }

  async approve(sessionId, { approvalId, decision }) {
    const entry = this._approvals.get(approvalId);
    if (!entry) throw Object.assign(new Error('approval not found'), { status: 404 });
    this._approvals.delete(approvalId);

    const outcome = this._mapDecision(decision, entry.options);
    this.rpc?.respond(entry.rpcId, { outcome });
    this.store.emitEvent(this.id, sessionId, 'approval.resolved', { approvalId, decision });
    return { ok: true };
  }

  _mapDecision(decision, options) {
    if (decision === 'deny' || decision === 'reject' || decision === 'cancelled') {
      const rejectOpt = options.find((o) => String(o.kind || o.optionId || '').includes('reject'));
      if (rejectOpt) return { outcome: 'selected', optionId: rejectOpt.optionId };
      return { outcome: 'cancelled' };
    }
    if (decision === 'allow_session' || decision === 'allow_always') {
      const alwaysOpt = options.find((o) => String(o.kind || o.optionId || '').includes('always'));
      if (alwaysOpt) return { outcome: 'selected', optionId: alwaysOpt.optionId };
    }
    const onceOpt =
      options.find((o) => String(o.kind || o.optionId || '').includes('once')) ||
      options.find((o) => String(o.kind || o.optionId || '').includes('allow')) ||
      options[0];
    if (onceOpt) return { outcome: 'selected', optionId: onceOpt.optionId };
    return { outcome: 'cancelled' };
  }

  _onNotification(method, params) {
    if (method !== 'session/update') return;
    const sessionId = params.sessionId;
    const update = params.update;
    if (!sessionId || !update) return;

    switch (update.sessionUpdate) {
      case 'agent_message_chunk': {
        const text = extractText(update.content);
        if (text) this.store.emitEvent(this.id, sessionId, 'text.delta', { text });
        break;
      }
      case 'agent_thought_chunk': {
        const text = extractText(update.content);
        if (text) this.store.emitEvent(this.id, sessionId, 'thinking.delta', { text });
        break;
      }
      case 'tool_call': {
        const callId = update.toolCallId || `tc_${Date.now()}`;
        const diff = extractDiff(update);
        this.store.emitEvent(this.id, sessionId, 'tool.call', {
          callId,
          name: update.kind || update.title || 'tool',
          title: update.title || update.kind || 'Tool',
          input: update.rawInput ? JSON.stringify(update.rawInput, null, 2) : '',
          output: extractText(update.content),
          diff,
          status: update.status || 'running',
        });
        if (diff) this.store.emitEvent(this.id, sessionId, 'diff.update', { diff });
        break;
      }
      case 'tool_call_update': {
        const callId = update.toolCallId;
        const diff = extractDiff(update);
        this.store.emitEvent(this.id, sessionId, 'tool.update', {
          callId,
          title: update.title,
          output: update.content ? extractText(update.content) : undefined,
          diff: diff ?? undefined,
          status: update.status || 'completed',
        });
        if (diff) this.store.emitEvent(this.id, sessionId, 'diff.update', { diff });
        break;
      }
      case 'plan': {
        const entries = Array.isArray(update.entries) ? update.entries : [];
        const items = entries.map((e) => ({
          content: String(e.content || ''),
          status: e.status === 'completed' || e.status === 'in_progress' ? e.status : 'pending',
        }));
        this.store.emitEvent(this.id, sessionId, 'plan.update', { items });
        break;
      }
      case 'available_commands_update': {
        const cmds = (update.availableCommands || []).map((c) => ({
          name: c.name,
          description: c.description || '',
          hint: c.input?.hint || '',
        }));
        this.store.emitEvent(this.id, sessionId, 'commands.update', { commands: cmds });
        break;
      }
      case 'session_info_update': {
        if (typeof update.title === 'string') {
          this.store.emitEvent(this.id, sessionId, 'session.title', { title: update.title });
        }
        break;
      }
      case 'usage_update': {
        this.store.emitEvent(this.id, sessionId, 'usage.update', {
          used: update.used,
          max: update.size,
          cost: update.cost,
        });
        break;
      }
      default:
        break;
    }
  }

  _onServerRequest(rpcId, method, params) {
    if (method !== 'session/request_permission') {
      this.rpc?.respondError(rpcId, -32601, `Unsupported method: ${method}`);
      return;
    }
    const sessionId = params.sessionId || 'default';
    const call = params.toolCall || {};
    const rawOptions = Array.isArray(params.options) ? params.options : [];
    const approvalId = `oc_apr_${crypto.randomUUID()}`;
    this._approvals.set(approvalId, { rpcId, options: rawOptions });

    const command = [
      ...(call.locations || []).map((l) => (l.line != null ? `${l.path}:${l.line}` : l.path)),
      extractText(call.content),
      call.rawInput ? JSON.stringify(call.rawInput, null, 2) : '',
    ]
      .filter(Boolean)
      .join('\n');

    this.store.emitEvent(this.id, sessionId, 'approval.request', {
      approvalId,
      toolName: call.kind || call.title || 'tool',
      title: call.title || 'OpenCode permission request',
      command,
      diff: extractDiff(call),
      options: [
        { id: 'allow_once', label: 'Allow Once' },
        { id: 'allow_session', label: 'Always Allow' },
        { id: 'deny', label: 'Deny' },
      ],
    });
  }

  _rejectAllApprovals() {
    for (const [, entry] of this._approvals) {
      try {
        this.rpc?.respond(entry.rpcId, { outcome: { outcome: 'cancelled' } });
      } catch {}
    }
    this._approvals.clear();
  }
}
