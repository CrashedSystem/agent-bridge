// Priority 2 Adapter: OpenAI Codex via `codex app-server` (JSON-RPC 2.0 over stdio).
// Full feature parity: models, read-only/auto/full-access modes, Plan/Todo, Diff,
// image attachments, thread rename/archive/fork/compact, and bidirectional approvals.
import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { StdioJsonRpc } from '../jsonrpc.mjs';
import {
  buildCodexPhoneMcpArgs,
  buildPhoneEnvVars,
  buildPhoneInstructionBlock,
  isPhoneMcpEnabled,
  isPhonePromptEnabled,
} from '../phone-mcp.mjs';

const CODEX_MODES = {
  'read-only': {
    approvalPolicy: 'on-request',
    sandbox: 'read-only',
    sandboxPolicy: { type: 'readOnly' },
  },
  auto: {
    approvalPolicy: 'on-request',
    sandbox: 'workspace-write',
    sandboxPolicy: { type: 'workspaceWrite' },
  },
  'full-access': {
    approvalPolicy: 'never',
    sandbox: 'danger-full-access',
    sandboxPolicy: { type: 'dangerFullAccess' },
  },
};

function parseTimestamp(v) {
  if (typeof v === 'number' && Number.isFinite(v)) return v < 1e12 ? v * 1000 : v;
  if (typeof v === 'string' && v.trim()) {
    const n = Number(v);
    if (Number.isFinite(n)) return n < 1e12 ? n * 1000 : n;
    const p = Date.parse(v);
    if (!Number.isNaN(p)) return p;
  }
  return Date.now();
}

export class CodexAdapter {
  constructor({ store, log }) {
    this.id = 'codex';
    this.name = 'Codex';
    this.priority = 2;
    this.store = store;
    this.log = log;
    this.status = 'stopped';
    this.error = null;
    this.pid = null;
    this.startedAt = null;
    this.child = null;
    this.rpc = null;
    this.models = [];
    this.defaultCwd = process.env.AGENT_BRIDGE_CWD || process.env.HOME || '/';
    this.mode = 'auto';
    this._activeTurns = new Map();
    this._approvals = new Map();
    this._resumedThreads = new Set();
    this._lastDiskScanAt = 0;
  }

  info() {
    return {
      id: this.id,
      name: this.name,
      priority: this.priority,
      protocol: 'codex-app-server',
      status: this.status,
      pid: this.pid,
      startedAt: this.startedAt,
      error: this.error,
      cwd: this.defaultCwd,
      mode: this.mode,
      models: this.models,
      phoneControl: {
        mcp: isPhoneMcpEnabled(),
        cli: true,
        instructions: isPhonePromptEnabled(),
      },
    };
  }

  _commandSpec() {
    const mcpArgs = buildCodexPhoneMcpArgs(this.brokerAuth);
    if (process.env.AGENT_BRIDGE_CODEX_CMD) {
      const parts = process.env.AGENT_BRIDGE_CODEX_CMD.split(/\s+/).filter(Boolean);
      return { cmd: parts[0], args: [...parts.slice(1), ...mcpArgs] };
    }
    return { cmd: 'codex', args: [...mcpArgs, 'app-server'] };
  }

  async start({ cwd, mode } = {}) {
    if (this.status === 'running' && this.child && !this.child.killed) {
      if (mode && CODEX_MODES[mode]) this.mode = mode;
      return this.info();
    }
    if (cwd) this.defaultCwd = cwd;
    if (mode && CODEX_MODES[mode]) this.mode = mode;
    this.status = 'starting';
    this.error = null;

    const { cmd, args } = this._commandSpec();
    const safeArgs = args.map((a) => a.replace(/(AGENT_BRIDGE_TOKEN=)("[^"]*"|[^,}\s]+)/g, '$1"<redacted>"'));
    this.log(`starting: ${cmd} ${safeArgs.join(' ')}`);

    const child = spawn(cmd, args, {
      cwd: this.defaultCwd,
      env: { ...process.env, ...buildPhoneEnvVars(this.brokerAuth) },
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

    const rpc = new StdioJsonRpc(child, { omitJsonRpcHeader: true });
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
        this._resumedThreads.clear();
        this._activeTurns.clear();
        this._approvals.clear();
        this.store.emit('engine', this.info());
      }
    });

    try {
      await rpc.request(
        'initialize',
        {
          clientInfo: { name: 'agent-bridge', version: '0.2.0' },
          capabilities: { experimentalApi: true },
        },
        { timeoutMs: 20_000 },
      );
      rpc.notify('initialized', {});

      try {
        const mRes = await rpc.request('model/list', {}, { timeoutMs: 5000 });
        const list = mRes?.data || mRes?.models || [];
        if (Array.isArray(list)) {
          this.models = list.map((m) => ({
            id: m.id || m.model || String(m),
            name: m.displayName || m.id || m.model || String(m),
          }));
        }
      } catch {}

      this.status = 'running';
      this.startedAt = Date.now();
      this.log('initialized Codex app-server');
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
    this._resumedThreads.clear();
    this._activeTurns.clear();
    this._approvals.clear();
    if (this.child) {
      const c = this.child;
      this.child = null;
      this.rpc = null;
      this.pid = null;
      try {
        c.kill('SIGTERM');
      } catch {}
      if (c.exitCode === null && c.signalCode === null) {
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
    }
    this._stopping = false;
    this.status = 'stopped';
    this.store.emit('engine', this.info());
    return this.info();
  }

  async ensureRunning() {
    if (this.status !== 'running' || !this.rpc) {
      await this.start();
    }
  }

  async createSession({ cwd, model, mode } = {}) {
    await this.ensureRunning();
    const targetCwd = cwd || this.defaultCwd;
    const mKey = mode && CODEX_MODES[mode] ? mode : this.mode;
    const modeParams = CODEX_MODES[mKey] || CODEX_MODES.auto;
    const developerInstructions = isPhonePromptEnabled() ? buildPhoneInstructionBlock({ mode: 'mcp' }) : null;
    const baseParams = {
      cwd: targetCwd,
      approvalPolicy: modeParams.approvalPolicy,
      sandbox: modeParams.sandbox,
      ...(model ? { model } : {}),
    };

    let res;
    if (developerInstructions) {
      try {
        res = await this.rpc.request('thread/start', { ...baseParams, developerInstructions });
      } catch (err) {
        this.log(`thread/start with developerInstructions rejected (${err.message}); retrying without it`);
        res = await this.rpc.request('thread/start', baseParams);
      }
    } else {
      res = await this.rpc.request('thread/start', baseParams);
    }

    const threadId = res?.thread?.id || res?.threadId || res?.id || `cx_${crypto.randomUUID()}`;
    this._resumedThreads.add(threadId);
    const rec = this.store.upsertSession(this.id, threadId, {
      cwd: targetCwd,
      model: model || res?.model || this.models[0]?.id || null,
      mode: mKey,
      commands: [
        { name: 'compact', description: 'Compact thread context' },
        { name: 'review', description: 'Run code review on current diff' },
      ],
    });
    return this.store.summaryOf(rec);
  }

  async listSessions() {
    if (this.status === 'running' && this.rpc) {
      try {
        let res;
        try {
          res = await this.rpc.request('thread/list', { limit: 50, archived: false }, { timeoutMs: 4000 });
        } catch {
          res = await this.rpc.request('thread/list', { limit: 50 }, { timeoutMs: 4000 });
        }
        const threads = res?.data || res?.threads || res?.items || [];
        for (const t of threads) {
          if (!t?.id) continue;
          this.store.upsertSession(this.id, t.id, {
            title: t.name || t.title || t.preview || 'Codex Thread',
            cwd: t.cwd || this.defaultCwd,
            model: t.model || undefined,
            updatedAt: parseTimestamp(t.updatedAt || t.createdAt),
          });
        }
      } catch {}
    }

    if (!process.env.AGENT_BRIDGE_CODEX_CMD && Date.now() - this._lastDiskScanAt > 4000) {
      this._lastDiskScanAt = Date.now();
      this._scanCodexDiskSessions();
    }

    return this.store.list(this.id);
  }

  _scanCodexDiskSessions() {
    const codexHome = process.env.CODEX_HOME || path.join(os.homedir(), '.codex');
    const root = path.join(codexHome, 'sessions');
    if (!fs.existsSync(root)) return;
    const files = [];
    const walk = (dir, depth = 0) => {
      if (depth > 4) return;
      let entries;
      try {
        entries = fs.readdirSync(dir, { withFileTypes: true });
      } catch {
        return;
      }
      for (const e of entries) {
        const full = path.join(dir, e.name);
        if (e.isDirectory()) walk(full, depth + 1);
        else if (e.isFile() && e.name.endsWith('.jsonl')) {
          try {
            files.push({ full, mtime: fs.statSync(full).mtimeMs });
          } catch {}
        }
      }
    };
    walk(root);
    files.sort((a, b) => b.mtime - a.mtime);

    for (const f of files.slice(0, 40)) {
      try {
        const fd = fs.openSync(f.full, 'r');
        const buf = Buffer.alloc(16384);
        const bytes = fs.readSync(fd, buf, 0, buf.length, 0);
        fs.closeSync(fd);
        const lines = buf.subarray(0, bytes).toString('utf8').split(/\r?\n/);
        let id = null;
        let cwd = this.defaultCwd;
        let title = null;
        for (const line of lines) {
          if (!line.trim()) continue;
          try {
            const obj = JSON.parse(line);
            if (obj.type === 'session_meta' && obj.payload?.id) {
              id = obj.payload.id;
              if (obj.payload.cwd) cwd = obj.payload.cwd;
            } else if (!id && obj.id) {
              id = obj.id;
            }
            if (!title && obj.type === 'event_msg' && obj.payload?.type === 'user_message' && obj.payload?.message) {
              title = String(obj.payload.message).trim().split('\n')[0].slice(0, 48);
            } else if (!title && obj.type === 'response_item' && obj.payload?.role === 'user') {
              const c = obj.payload.content;
              const txt = Array.isArray(c) ? c.map((x) => x.text || '').join(' ').trim() : '';
              if (txt && !txt.startsWith('<environment_context>')) {
                title = txt.split('\n')[0].slice(0, 48);
              }
            }
          } catch {}
        }
        if (id) {
          this.store.upsertSession(this.id, id, {
            title: title || 'Codex Thread',
            cwd,
            updatedAt: f.mtime,
          });
        }
      } catch {}
    }
  }

  _parseCodexTurns(turns) {
    if (!Array.isArray(turns)) return [];
    const msgs = [];
    for (const turn of turns) {
      const items = Array.isArray(turn?.items) ? turn.items : [];
      let assistant = null;
      const ensureAsst = () => {
        if (!assistant) {
          assistant = {
            id: `cx_a_${turn.id || msgs.length}`,
            role: 'assistant',
            text: '',
            thinking: '',
            tools: [],
            attachments: [],
            status: 'done',
            createdAt: Date.now(),
          };
          msgs.push(assistant);
        }
        return assistant;
      };
      for (const item of items) {
        if (!item) continue;
        if (item.type === 'userMessage') {
          assistant = null;
          const parts = Array.isArray(item.content) ? item.content : [];
          const text = parts
            .map((p) => (typeof p === 'string' ? p : p.text || ''))
            .filter(Boolean)
            .join('\n');
          if (text) {
            msgs.push({
              id: item.id || `cx_u_${msgs.length}`,
              role: 'user',
              text,
              thinking: '',
              tools: [],
              attachments: [],
              status: 'done',
              createdAt: Date.now(),
            });
          }
        } else if (item.type === 'agentMessage') {
          const a = ensureAsst();
          const t = item.text || (Array.isArray(item.content) ? item.content.map((c) => c.text || '').join('') : '');
          if (t) a.text += (a.text ? '\n' : '') + t;
        } else if (item.type === 'reasoning') {
          const a = ensureAsst();
          const s = Array.isArray(item.summary)
            ? item.summary.join('\n')
            : typeof item.text === 'string'
              ? item.text
              : '';
          if (s) a.thinking += (a.thinking ? '\n' : '') + s;
        } else if (item.type === 'commandExecution' || item.type === 'fileChange' || item.type === 'mcpToolCall') {
          const a = ensureAsst();
          a.tools.push({
            callId: item.id || `cx_tc_${a.tools.length}`,
            name: item.type,
            title:
              item.type === 'commandExecution'
                ? item.command || 'Shell command'
                : item.type === 'fileChange'
                  ? 'File edit'
                  : item.tool || 'MCP Tool',
            input: item.command || (item.arguments ? JSON.stringify(item.arguments, null, 2) : ''),
            output: item.aggregatedOutput || item.output || '',
            diff: item.diff || null,
            status: item.status === 'failed' ? 'error' : 'completed',
          });
        }
      }
    }
    return msgs;
  }

  async loadSession(sessionId, { force = false } = {}) {
    const existing = this.store.get(this.id, sessionId);
    if (existing?.busy) return;
    if (!this._lastLoadedAt) this._lastLoadedAt = new Map();
    const lastLoaded = this._lastLoadedAt.get(sessionId) || 0;
    if (!force && this._resumedThreads.has(sessionId) && existing && existing.messages.length > 0 && Date.now() - lastLoaded < 1500) {
      return;
    }
    await this.ensureRunning();
    let thread = null;
    if (!this._resumedThreads.has(sessionId)) {
      const developerInstructions = isPhonePromptEnabled() ? buildPhoneInstructionBlock({ mode: 'mcp' }) : null;
      try {
        let res;
        if (developerInstructions) {
          try {
            res = await this.rpc.request(
              'thread/resume',
              { threadId: sessionId, developerInstructions },
              { timeoutMs: 15_000 },
            );
          } catch {
            res = await this.rpc.request('thread/resume', { threadId: sessionId }, { timeoutMs: 15_000 });
          }
        } else {
          res = await this.rpc.request('thread/resume', { threadId: sessionId }, { timeoutMs: 15_000 });
        }
        this._resumedThreads.add(sessionId);
        thread = res?.thread || res;
      } catch {}
    }
    if (!thread?.turns || thread.turns.length === 0) {
      try {
        const r = await this.rpc.request(
          'thread/read',
          { threadId: sessionId, includeTurns: true },
          { timeoutMs: 10_000 },
        );
        thread = r?.thread || r || thread;
      } catch {}
    }
    if (thread) {
      const msgs = this._parseCodexTurns(thread.turns);
      if (msgs.length > 0) {
        this.store.hydrateMessages(
          this.id,
          sessionId,
          msgs,
          {
            title: thread.name || thread.title || thread.preview || undefined,
            cwd: thread.cwd || undefined,
            model: thread.model || undefined,
          },
          { force: true },
        );
      }
      this._lastLoadedAt.set(sessionId, Date.now());
    }
  }

  async setModel(sessionId, model) {
    await this.ensureRunning();
    try {
      await this.rpc.request('thread/settings/update', { threadId: sessionId, model });
    } catch {}
    const rec = this.store.upsertSession(this.id, sessionId, { model });
    return this.store.summaryOf(rec);
  }

  async setMode(sessionId, mode) {
    await this.ensureRunning();
    const mKey = CODEX_MODES[mode] ? mode : 'auto';
    this.mode = mKey;
    const mp = CODEX_MODES[mKey];
    try {
      await this.rpc.request('thread/settings/update', {
        threadId: sessionId,
        approvalPolicy: mp.approvalPolicy,
        sandbox: mp.sandbox,
      });
    } catch {}
    const rec = this.store.upsertSession(this.id, sessionId, { mode: mKey });
    this.store.emit('engine', this.info());
    return this.store.summaryOf(rec);
  }

  async renameSession(sessionId, title) {
    await this.ensureRunning();
    try {
      await this.rpc.request('thread/name/set', { threadId: sessionId, name: title });
    } catch {}
    const rec = this.store.upsertSession(this.id, sessionId, { title });
    this.store.emitEvent(this.id, sessionId, 'session.title', { title });
    return this.store.summaryOf(rec);
  }

  async deleteSession(sessionId) {
    this._resumedThreads.delete(sessionId);
    if (this.status === 'running' && this.rpc) {
      try {
        await this.rpc.request('thread/archive', { threadId: sessionId });
      } catch {}
    }
    this.store.delete(this.id, sessionId);
    return { deleted: true };
  }

  async forkSession(sessionId) {
    await this.ensureRunning();
    const orig = this.store.get(this.id, sessionId);
    try {
      const res = await this.rpc.request('thread/fork', { threadId: sessionId });
      const newId = res?.thread?.id || res?.threadId || `cx_${crypto.randomUUID()}`;
      this._resumedThreads.add(newId);
      const rec = this.store.upsertSession(this.id, newId, {
        title: `${orig?.title || 'Codex Thread'} (fork)`,
        cwd: orig?.cwd || this.defaultCwd,
        model: orig?.model || null,
        mode: orig?.mode || this.mode,
      });
      return this.store.summaryOf(rec);
    } catch {
      return this.createSession({ cwd: orig?.cwd || this.defaultCwd, model: orig?.model, mode: orig?.mode });
    }
  }

  async compactSession(sessionId) {
    await this.ensureRunning();
    try {
      await this.rpc.request('thread/compact/start', { threadId: sessionId });
      return { ok: true };
    } catch {
      return { ok: false };
    }
  }

  async prompt(sessionId, { text, requestId, resolvedAttachments = [] } = {}) {
    await this.ensureRunning();
    if (!this._resumedThreads.has(sessionId)) {
      await this.loadSession(sessionId).catch(() => {});
    }
    this.store.appendUserMessage(this.id, sessionId, { requestId, text, attachments: resolvedAttachments });

    const input = [];
    if (text) input.push({ type: 'text', text });
    for (const att of resolvedAttachments) {
      if (att.mimeType.startsWith('image/')) {
        input.push({ type: 'localImage', path: att.path });
      } else {
        input.push({ type: 'text', text: `[Attached file: ${att.path}]` });
      }
    }

    const rec = this.store.get(this.id, sessionId);
    const modeKey = rec?.mode && CODEX_MODES[rec.mode] ? rec.mode : this.mode;
    const modeParams = CODEX_MODES[modeKey] || CODEX_MODES.auto;
    const turnParams = {
      threadId: sessionId,
      input,
      approvalPolicy: modeParams.approvalPolicy,
      sandboxPolicy: modeParams.sandboxPolicy,
      ...(rec?.model ? { model: rec.model } : {}),
    };

    const res = await this.rpc.request(
      'turn/start',
      turnParams,
      { timeoutMs: 60_000 },
    );
    const turnId = res?.turn?.id || res?.turnId || `cx_turn_${Date.now()}`;
    this._activeTurns.set(sessionId, turnId);
    return { accepted: true, turnId };
  }

  async cancel(sessionId) {
    if (!this.rpc) return { accepted: false };
    const turnId = this._activeTurns.get(sessionId);
    try {
      await this.rpc.request('turn/interrupt', {
        threadId: sessionId,
        ...(turnId ? { turnId } : {}),
      });
      return { accepted: true };
    } catch {
      return { accepted: false };
    }
  }

  async approve(sessionId, { approvalId, decision }) {
    const entry = this._approvals.get(approvalId);
    if (!entry) throw Object.assign(new Error('approval not found'), { status: 404 });
    this._approvals.delete(approvalId);

    const mapped =
      decision === 'allow_session'
        ? 'acceptForSession'
        : decision === 'allow_once' || decision === 'allow'
          ? 'accept'
          : 'decline';

    this.rpc?.respond(entry.rpcId, { decision: mapped });
    this.store.emitEvent(this.id, sessionId, 'approval.resolved', { approvalId, decision });
    return { ok: true };
  }

  _onNotification(method, params) {
    const threadId = params.threadId || params.thread?.id;
    if (!threadId) return;

    switch (method) {
      case 'turn/started': {
        const turnId = params.turn?.id || params.turnId;
        if (turnId) this._activeTurns.set(threadId, turnId);
        this.store.emitEvent(this.id, threadId, 'turn.start', { turnId });
        break;
      }
      case 'turn/completed': {
        const turn = params.turn || {};
        const status = turn.status === 'interrupted' ? 'cancelled' : turn.status === 'failed' ? 'error' : 'done';
        this._activeTurns.delete(threadId);
        this.store.emitEvent(this.id, threadId, 'turn.end', {
          turnId: turn.id || params.turnId,
          status,
          error: turn.error?.message || params.error?.message || null,
        });
        break;
      }
      case 'item/agentMessage/delta': {
        if (params.delta) {
          this.store.emitEvent(this.id, threadId, 'text.delta', { turnId: params.turnId, text: params.delta });
        }
        break;
      }
      case 'item/reasoning/summaryTextDelta':
      case 'item/reasoning/textDelta': {
        if (params.delta) {
          this.store.emitEvent(this.id, threadId, 'thinking.delta', { turnId: params.turnId, text: params.delta });
        }
        break;
      }
      case 'item/started': {
        const item = params.item || {};
        if (item.type === 'commandExecution' || item.type === 'fileChange' || item.type === 'mcpToolCall') {
          this.store.emitEvent(this.id, threadId, 'tool.call', {
            turnId: params.turnId,
            callId: item.id || `cx_item_${Date.now()}`,
            name: item.type,
            title:
              item.type === 'commandExecution'
                ? item.command || 'Shell command'
                : item.type === 'fileChange'
                  ? 'File edit'
                  : item.tool || 'MCP Tool',
            input: item.command || (item.arguments ? JSON.stringify(item.arguments, null, 2) : ''),
            status: 'running',
          });
        }
        break;
      }
      case 'item/commandExecution/outputDelta': {
        if (params.delta) {
          this.store.emitEvent(this.id, threadId, 'tool.update', {
            turnId: params.turnId,
            callId: params.itemId,
            outputDelta: params.delta,
          });
        }
        break;
      }
      case 'item/completed': {
        const item = params.item || {};
        if (item.type === 'commandExecution' || item.type === 'fileChange' || item.type === 'mcpToolCall') {
          this.store.emitEvent(this.id, threadId, 'tool.update', {
            turnId: params.turnId,
            callId: item.id,
            output: item.aggregatedOutput ?? item.output ?? undefined,
            diff: item.diff ?? undefined,
            status: item.status === 'failed' ? 'error' : 'completed',
          });
        }
        break;
      }
      case 'turn/diff/updated': {
        if (params.diff) {
          this.store.emitEvent(this.id, threadId, 'diff.update', { diff: params.diff });
        }
        break;
      }
      case 'turn/plan/updated': {
        const steps = Array.isArray(params.plan) ? params.plan : Array.isArray(params.steps) ? params.steps : [];
        const items = steps.map((s) => ({
          content: String(s.step || s.content || s.explanation || ''),
          status: s.status === 'completed' || s.status === 'in_progress' ? s.status : 'pending',
        }));
        this.store.emitEvent(this.id, threadId, 'plan.update', { items });
        break;
      }
      case 'thread/tokenUsage/updated': {
        this.store.emitEvent(this.id, threadId, 'usage.update', {
          inputTokens: params.tokenUsage?.total?.inputTokens,
          outputTokens: params.tokenUsage?.total?.outputTokens,
          used: params.tokenUsage?.last?.totalTokens,
        });
        break;
      }
      case 'thread/name/updated': {
        if (params.threadName) {
          this.store.emitEvent(this.id, threadId, 'session.title', { title: params.threadName });
        }
        break;
      }
      default:
        break;
    }
  }

  _onServerRequest(rpcId, method, params) {
    if (
      method === 'item/commandExecution/requestApproval' ||
      method === 'item/fileChange/requestApproval' ||
      method === 'item/permissions/requestApproval'
    ) {
      const threadId = params.threadId || 'default';
      const approvalId = `cx_apr_${crypto.randomUUID()}`;
      this._approvals.set(approvalId, { rpcId, method });

      const isFile = method === 'item/fileChange/requestApproval';
      this.store.emitEvent(this.id, threadId, 'approval.request', {
        approvalId,
        toolName: isFile ? 'file_change' : 'command',
        title: isFile ? 'Codex wants to edit files' : 'Codex wants to run a command',
        command: params.command || params.reason || JSON.stringify(params, null, 2),
        diff: params.diff || null,
        options: [
          { id: 'allow_once', label: 'Accept' },
          { id: 'allow_session', label: 'Accept Session' },
          { id: 'deny', label: 'Decline' },
        ],
      });
      return;
    }
    this.rpc?.respondError(rpcId, -32601, `Unsupported method: ${method}`);
  }

  _rejectAllApprovals() {
    for (const [, entry] of this._approvals) {
      try {
        this.rpc?.respond(entry.rpcId, { decision: 'decline' });
      } catch {}
    }
    this._approvals.clear();
  }
}
