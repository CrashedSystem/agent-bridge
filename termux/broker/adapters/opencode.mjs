// Priority 1 Adapter: OpenCode via official ACP (`opencode acp`, JSON-RPC 2.0 over stdio).
// Supports streaming text/thinking, tool calls, diffs, Plan/Todo, bidirectional permissions,
// image attachments, model selection, session fork/compact/rename/delete, and slash commands.
import { execFile, spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { promisify } from 'node:util';
import { StdioJsonRpc } from '../jsonrpc.mjs';
import {
  buildAcpPhoneMcpServers,
  buildPhoneEnvVars,
  hasPhoneContextBlock,
  isPhoneMcpEnabled,
  isPhonePromptEnabled,
  stripPhoneContextBlock,
  wrapPhoneContextBlock,
} from '../phone-mcp.mjs';

const execFileAsync = promisify(execFile);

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

// OpenCode ACP 2.6+ (and ACP session config options generally) reports the model picker
// as configOptions[] entries rather than the legacy models.availableModels/currentModelId
// pair. Read the `model` option and fall back to the legacy shape for older builds.
function parseConfigOptions(configOptions) {
  if (!Array.isArray(configOptions)) return null;
  const modelOpt = configOptions.find((c) => c && c.id === 'model');
  if (!modelOpt) return { models: [], currentModelId: null };
  const models = Array.isArray(modelOpt.options)
    ? modelOpt.options
        .filter((o) => o && o.value != null)
        .map((o) => ({ id: String(o.value), name: String(o.name || o.value) }))
    : [];
  const currentModelId = modelOpt.currentValue != null ? String(modelOpt.currentValue) : null;
  return { models, currentModelId };
}

function sessionModelsFromResult(res) {
  if (Array.isArray(res?.configOptions)) return parseConfigOptions(res.configOptions);
  if (Array.isArray(res?.models?.availableModels)) {
    return {
      models: res.models.availableModels.map((m) => ({
        id: m.modelId || m.id || String(m),
        name: m.name || m.modelId || String(m),
      })),
      currentModelId: res.models.currentModelId != null ? String(res.models.currentModelId) : null,
    };
  }
  return null;
}

function extractRawOutput(raw) {
  if (!raw) return '';
  if (typeof raw === 'string') return raw;
  if (typeof raw === 'object') {
    if (typeof raw.output === 'string') return raw.output;
    if (typeof raw.stdout === 'string') return raw.stdout;
    if (typeof raw.text === 'string') return raw.text;
  }
  return '';
}

function deriveToolTitle(update) {
  const rawTitle = typeof update?.title === 'string' ? update.title.trim() : '';
  if (rawTitle && rawTitle.toLowerCase() !== 'tool') return rawTitle;
  const ri = update?.rawInput;
  if (ri && typeof ri === 'object') {
    if (typeof ri.command === 'string' && ri.command.trim()) return ri.command.trim();
    if (typeof ri.description === 'string' && ri.description.trim()) return ri.description.trim();
    if (typeof ri.filePath === 'string' && ri.filePath.trim()) return ri.filePath.trim();
    if (typeof ri.path === 'string' && ri.path.trim()) return ri.path.trim();
    if (typeof ri.pattern === 'string' && ri.pattern.trim()) return ri.pattern.trim();
  }
  return rawTitle || (typeof update?.kind === 'string' && update.kind.trim() ? update.kind.trim() : 'Tool');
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
    this._loadedSessions = new Set();
    this._lastLoadedAt = new Map();
    this._loadingPromises = new Map();
    this._replayBuffers = new Map(); // sessionId -> ChatMessage[] during session/load
    this._replayNeedsBreak = new WeakSet();
    this._replayTextAfterToolCount = new WeakMap();
    this._phoneMcpAttached = new Map(); // sessionId -> boolean
    this._phonePromptInjected = new Set(); // sessionId
    this._lastCliScanAt = 0;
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
      phoneControl: {
        mcp: isPhoneMcpEnabled(),
        cli: true,
        instructions: isPhonePromptEnabled(),
      },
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
        this._loadedSessions.clear();
        this._lastLoadedAt.clear();
        this._loadingPromises.clear();
        this._replayBuffers.clear();
        this._approvals.clear();
        this._phoneMcpAttached.clear();
        this._phonePromptInjected.clear();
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
          clientInfo: { name: 'agent-bridge', version: '0.4.2' },
        },
        { timeoutMs: 20_000 },
      );
      this.capabilities = init?.agentCapabilities || {};
      this.status = 'running';
      this.startedAt = Date.now();
      await this._probeCliModels();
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

  async _probeCliModels() {
    if (this.id !== 'opencode' || process.env.AGENT_BRIDGE_OPENCODE_CMD || this.models.length > 0) return;
    try {
      const { stdout } = await execFileAsync('opencode', ['models'], {
        cwd: this.defaultCwd,
        timeout: 2500,
        maxBuffer: 2 * 1024 * 1024,
      });
      const clean = stdout.replace(/\x1b\[[0-9;]*m/g, '');
      const seen = new Set();
      const models = [];
      for (const rawLine of clean.split(/\r?\n/)) {
        const line = rawLine.trim();
        if (!line || /\s/.test(line) || !line.includes('/')) continue;
        if (seen.has(line)) continue;
        seen.add(line);
        models.push({ id: line, name: line });
      }
      if (models.length > 0 && this.models.length === 0) {
        this.models = models;
      }
    } catch {}
  }

  async stop() {
    this._stopping = true;
    this._rejectAllApprovals();
    this._loadedSessions.clear();
    this._lastLoadedAt.clear();
    this._loadingPromises.clear();
    this._replayBuffers.clear();
    this._approvals.clear();
    this._phoneMcpAttached.clear();
    this._phonePromptInjected.clear();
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

  _phoneMcpServers() {
    return buildAcpPhoneMcpServers(this.brokerAuth);
  }

  async createSession({ cwd, model } = {}) {
    await this.ensureRunning();
    const targetCwd = cwd || this.defaultCwd;
    const mcpServers = this._phoneMcpServers();
    let res;
    let mcpAttached = false;
    try {
      res = await this.rpc.request('session/new', { cwd: targetCwd, mcpServers });
      mcpAttached = mcpServers.length > 0;
    } catch (err) {
      if (mcpServers.length === 0) throw err;
      this.log(`session/new with phone MCP rejected (${err.message}); retrying without mcpServers`);
      res = await this.rpc.request('session/new', { cwd: targetCwd, mcpServers: [] });
      mcpAttached = false;
    }
    const sessionId = res?.sessionId || `oc_${crypto.randomUUID()}`;
    this._loadedSessions.add(sessionId);
    this._lastLoadedAt.set(sessionId, Date.now());
    this._phoneMcpAttached.set(sessionId, mcpAttached);
    if (mcpAttached) this.log(`session/new ${sessionId}: phone MCP attached`);
    const sessionModels = sessionModelsFromResult(res);
    if (sessionModels && sessionModels.models.length > 0) {
      this.models = sessionModels.models;
      this.store.emit('engine', this.info());
    }
    const activeModel = model || sessionModels?.currentModelId || null;
    if (model && model !== sessionModels?.currentModelId) {
      await this.setModel(sessionId, model).catch(() => {});
    }
    const rec = this.store.upsertSession(this.id, sessionId, {
      cwd: targetCwd,
      model: activeModel,
    });
    return this.store.summaryOf(rec);
  }

  async listSessions() {
    // 1) Live ACP session/list if running
    if (this.status === 'running' && this.rpc) {
      try {
        let res;
        try {
          res = await this.rpc.request('session/list', { cwd: this.defaultCwd }, { timeoutMs: 4000 });
        } catch {
          res = await this.rpc.request('session/list', {}, { timeoutMs: 4000 });
        }
        const rows = Array.isArray(res) ? res : res?.sessions || res?.items || [];
        for (const row of rows) {
          const id = row?.sessionId || row?.id;
          if (!id) continue;
          this.store.upsertSession(this.id, id, {
            title: row.title || row.name || row.summary || undefined,
            cwd: row.cwd || row.directory || this.defaultCwd,
            updatedAt: parseTimestamp(row.updatedAt || row.updated || row.time?.updated),
          });
        }
      } catch {}
    }

    // 2) CLI / local disk discovery for OpenCode only (never GenericAcpAdapter subclasses)
    if (this.id === 'opencode' && !process.env.AGENT_BRIDGE_OPENCODE_CMD && Date.now() - this._lastCliScanAt > 4000) {
      this._lastCliScanAt = Date.now();
      await this._scanLocalSessions().catch(() => {});
    }

    return this.store.list(this.id);
  }

  async _scanLocalSessions() {
    if (this.id !== 'opencode' || process.env.AGENT_BRIDGE_OPENCODE_CMD) return;
    // Try `opencode session list --format json` first (supports both SQLite & JSON storage)
    try {
      const { stdout } = await execFileAsync('opencode', ['session', 'list', '--format', 'json'], {
        cwd: this.defaultCwd,
        timeout: 3500,
        maxBuffer: 2 * 1024 * 1024,
      });
      const parsed = JSON.parse(stdout.trim() || '[]');
      const rows = Array.isArray(parsed) ? parsed : parsed?.sessions || parsed?.items || [];
      for (const row of rows.slice(0, 50)) {
        const id = row?.id || row?.sessionId;
        if (!id) continue;
        this.store.upsertSession(this.id, id, {
          title: row.title || row.name || undefined,
          cwd: row.directory || row.cwd || this.defaultCwd,
          updatedAt: parseTimestamp(row.updated || row.updatedAt || row.time?.updated || row.created),
        });
      }
      if (rows.length > 0) return;
    } catch {}

    // Fallback: scan ~/.local/share/opencode/storage/session/*/*.json
    const root = path.join(os.homedir(), '.local', 'share', 'opencode', 'storage', 'session');
    if (!fs.existsSync(root)) return;
    try {
      for (const proj of fs.readdirSync(root, { withFileTypes: true })) {
        if (!proj.isDirectory()) continue;
        const projDir = path.join(root, proj.name);
        for (const f of fs.readdirSync(projDir, { withFileTypes: true })) {
          if (!f.isFile() || !f.name.endsWith('.json')) continue;
          try {
            const raw = JSON.parse(fs.readFileSync(path.join(projDir, f.name), 'utf8'));
            const id = raw?.id;
            if (!id || raw.parentID) continue;
            this.store.upsertSession(this.id, id, {
              title: raw.title || undefined,
              cwd: raw.directory || this.defaultCwd,
              updatedAt: parseTimestamp(raw.time?.updated || raw.time?.created),
            });
          } catch {}
        }
      }
    } catch {}
  }

  async loadSession(sessionId, { force = false } = {}) {
    const existing = this.store.get(this.id, sessionId);
    if (existing?.busy) {
      return;
    }
    const lastLoaded = this._lastLoadedAt.get(sessionId) || 0;
    if (!force && this._loadedSessions.has(sessionId) && existing && existing.messages.length > 0 && Date.now() - lastLoaded < 1500) {
      return;
    }

    if (this._loadingPromises.has(sessionId)) {
      return this._loadingPromises.get(sessionId);
    }

    const p = this._doLoadSession(sessionId, existing, { force }).finally(() => {
      if (this._loadingPromises.get(sessionId) === p) {
        this._loadingPromises.delete(sessionId);
      }
    });
    this._loadingPromises.set(sessionId, p);
    return p;
  }

  async _doLoadSession(sessionId, existing, { force = false } = {}) {
    // Attempt ACP session/load (replays conversation as session/update notifications)
    if (this.status === 'running' && this.rpc) {
      await this._loadViaAcp(sessionId, existing?.cwd || this.defaultCwd, { force });
    } else if (this.id === 'opencode' && !process.env.AGENT_BRIDGE_OPENCODE_CMD) {
      // If stopped, try CLI export first so opening history is instant without waiting for boot
      const hydrated = await this._loadViaCliExport(sessionId, { force: true });
      if (!hydrated) {
        await this.ensureRunning();
        await this._loadViaAcp(sessionId, existing?.cwd || this.defaultCwd, { force });
      }
    } else {
      await this.ensureRunning();
      await this._loadViaAcp(sessionId, existing?.cwd || this.defaultCwd, { force });
    }
  }

  _settleReplayTools(buf) {
    for (let i = 0; i < buf.length; i++) {
      const m = buf[i];
      if (!m || m.role !== 'assistant' || !Array.isArray(m.tools) || m.tools.length === 0) continue;
      const isLastMsg = i === buf.length - 1;
      const textAfterCount = this._replayTextAfterToolCount?.get(m) || 0;
      for (let j = 0; j < m.tools.length; j++) {
        const t = m.tools[j];
        if (t.status !== 'running' && t.status !== 'in_progress' && t.status !== 'pending') continue;
        const isLastToolOfLastMsg = isLastMsg && j === m.tools.length - 1;
        // Any historical tool in earlier messages, any tool followed by a later tool,
        // or a final tool followed by assistant prose is definitely already finished.
        if (!isLastToolOfLastMsg || textAfterCount >= m.tools.length) {
          t.status = 'completed';
        }
      }
    }
  }

  async _loadViaAcp(sessionId, cwd, { force = false } = {}) {
    const buf = [];
    this._replayBuffers.set(sessionId, buf);
    try {
      const mcpServers = this._phoneMcpServers();
      let res;
      let mcpAttached = false;
      try {
        res = await this.rpc.request(
          'session/load',
          { sessionId, cwd: cwd || this.defaultCwd, mcpServers },
          { timeoutMs: 15_000 },
        );
        mcpAttached = mcpServers.length > 0;
      } catch (err) {
        if (mcpServers.length === 0) throw err;
        this.log(`session/load ${sessionId} with phone MCP rejected (${err.message}); retrying without mcpServers`);
        buf.length = 0;
        res = await this.rpc.request(
          'session/load',
          { sessionId, cwd: cwd || this.defaultCwd, mcpServers: [] },
          { timeoutMs: 15_000 },
        );
        mcpAttached = false;
      }
      this._loadedSessions.add(sessionId);
      this._phoneMcpAttached.set(sessionId, mcpAttached);
      if (mcpAttached) this.log(`session/load ${sessionId}: phone MCP attached`);
      const sessionModels = sessionModelsFromResult(res);
      if (sessionModels && sessionModels.models.length > 0) {
        this.models = sessionModels.models;
        this.store.emit('engine', this.info());
      }
      if (buf.length > 0) {
        this._settleReplayTools(buf);
        const cleaned = [];
        for (const m of buf) {
          if (m.role === 'user' && m.text) {
            if (hasPhoneContextBlock(m.text)) {
              this._phonePromptInjected.add(sessionId);
              m.text = stripPhoneContextBlock(m.text);
            }
            if (!m.text && (!m.attachments || m.attachments.length === 0)) continue;
          }
          cleaned.push(m);
        }
        this.store.hydrateMessages(
          this.id,
          sessionId,
          cleaned,
          { model: sessionModels?.currentModelId || undefined },
          { force: true },
        );
        this._lastLoadedAt.set(sessionId, Date.now());
      } else if (force && this.id === 'opencode' && !process.env.AGENT_BRIDGE_OPENCODE_CMD) {
        await this._loadViaCliExport(sessionId, { force: true }).catch(() => {});
      }
    } catch (err) {
      this.log(`session/load ${sessionId} skipped: ${err.message}`);
      if (this.id === 'opencode' && !process.env.AGENT_BRIDGE_OPENCODE_CMD) {
        await this._loadViaCliExport(sessionId, { force: true }).catch(() => {});
      }
    } finally {
      this._replayBuffers.delete(sessionId);
    }
  }

  async _loadViaCliExport(sessionId, { force = true } = {}) {
    if (this.id !== 'opencode' || process.env.AGENT_BRIDGE_OPENCODE_CMD) return false;
    try {
      const { stdout } = await execFileAsync('opencode', ['export', sessionId], {
        cwd: this.defaultCwd,
        timeout: 6000,
        maxBuffer: 8 * 1024 * 1024,
      });
      const data = JSON.parse(stdout.trim() || '{}');
      const rawMsgs = Array.isArray(data.messages) ? data.messages : [];
      const msgs = [];
      for (let mi = 0; mi < rawMsgs.length; mi++) {
        const m = rawMsgs[mi];
        const info = m.info || m;
        const role = info.role === 'user' ? 'user' : 'assistant';
        const parts = Array.isArray(m.parts) ? m.parts : [];
        let text = '';
        let thinking = '';
        const tools = [];
        for (const p of parts) {
          if (p.type === 'text' && p.text) text += (text ? '\n\n' : '') + p.text;
          else if (p.type === 'reasoning' && p.text) thinking += p.text;
          else if (p.type === 'tool') {
            const rawStatus = p.state?.status;
            const title =
              p.state?.title ||
              p.state?.input?.command ||
              p.state?.input?.description ||
              p.state?.input?.filePath ||
              p.state?.input?.path ||
              p.tool ||
              'Tool';
            tools.push({
              callId: p.callID || p.id || `tc_${tools.length}`,
              name: p.tool || 'tool',
              title,
              input: p.state?.input ? JSON.stringify(p.state.input, null, 2) : '',
              output: typeof p.state?.output === 'string' ? p.state.output : '',
              diff: null,
              status:
                rawStatus === 'error' || rawStatus === 'failed'
                  ? 'error'
                  : (rawStatus === 'running' || rawStatus === 'pending' || rawStatus === 'in_progress') &&
                      mi === rawMsgs.length - 1
                    ? 'in_progress'
                    : 'completed',
            });
          }
        }
        if (role === 'user' && hasPhoneContextBlock(text)) {
          this._phonePromptInjected.add(sessionId);
          text = stripPhoneContextBlock(text);
        }
        if (text || thinking || tools.length) {
          msgs.push({
            id: info.id || `oc_h_${msgs.length}`,
            role,
            text,
            thinking,
            tools,
            attachments: [],
            status: 'done',
            createdAt: parseTimestamp(info.time?.created),
          });
        }
      }
      if (msgs.length > 0) {
        this.store.hydrateMessages(
          this.id,
          sessionId,
          msgs,
          {
            title: data.info?.title || undefined,
            cwd: data.info?.directory || undefined,
          },
          { force },
        );
        this._lastLoadedAt.set(sessionId, Date.now());
        return true;
      }
    } catch {}
    return false;
  }

  async setModel(sessionId, model) {
    await this.ensureRunning();
    let activeModel = model;
    try {
      const res = await this.rpc.request('session/set_config_option', { sessionId, configId: 'model', value: model });
      const sessionModels = parseConfigOptions(res?.configOptions);
      if (sessionModels && sessionModels.models.length > 0) {
        this.models = sessionModels.models;
        this.store.emit('engine', this.info());
      }
      if (sessionModels?.currentModelId) activeModel = sessionModels.currentModelId;
    } catch {
      try {
        await this.rpc.request('session/set_model', { sessionId, modelId: model });
      } catch {}
    }
    const rec = this.store.upsertSession(this.id, sessionId, { model: activeModel });
    return this.store.summaryOf(rec);
  }

  async renameSession(sessionId, title) {
    const rec = this.store.upsertSession(this.id, sessionId, { title });
    this.store.emitEvent(this.id, sessionId, 'session.title', { title });
    return this.store.summaryOf(rec);
  }

  async deleteSession(sessionId) {
    this._loadedSessions.delete(sessionId);
    this._lastLoadedAt.delete(sessionId);
    this._phoneMcpAttached.delete(sessionId);
    this._phonePromptInjected.delete(sessionId);
    this.store.delete(this.id, sessionId);
    return { deleted: true };
  }

  async forkSession(sessionId) {
    await this.ensureRunning();
    const orig = this.store.get(this.id, sessionId);
    const mcpServers = this._phoneMcpServers();
    try {
      let res;
      let mcpAttached = this._phoneMcpAttached.get(sessionId) ?? false;
      try {
        res = await this.rpc.request('session/fork', {
          sessionId,
          cwd: orig?.cwd || this.defaultCwd,
          ...(mcpServers.length > 0 ? { mcpServers } : {}),
        });
        if (mcpServers.length > 0) mcpAttached = true;
      } catch {
        res = await this.rpc.request('session/fork', { sessionId, cwd: orig?.cwd || this.defaultCwd });
      }
      const newId = res?.sessionId || `oc_${crypto.randomUUID()}`;
      this._loadedSessions.add(newId);
      this._lastLoadedAt.set(newId, Date.now());
      this._phoneMcpAttached.set(newId, mcpAttached);
      if (this._phonePromptInjected.has(sessionId)) {
        this._phonePromptInjected.add(newId);
      }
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
    if (!this._loadedSessions.has(sessionId)) {
      const existing = this.store.get(this.id, sessionId);
      await this._loadViaAcp(sessionId, existing?.cwd || this.defaultCwd);
    }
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

    const isSlash = typeof text === 'string' && text.trim().startsWith('/');
    let injectedPhoneContext = false;
    if (isPhonePromptEnabled() && !isSlash && !this._phonePromptInjected.has(sessionId)) {
      const mode = this._phoneMcpAttached.get(sessionId) === false ? 'cli' : 'mcp';
      promptBlocks.push({ type: 'text', text: wrapPhoneContextBlock({ mode }) });
      this._phonePromptInjected.add(sessionId);
      injectedPhoneContext = true;
    }

    this.rpc
      .request('session/prompt', { sessionId, prompt: promptBlocks }, { timeoutMs: 0 })
      .then((res) => {
        this._lastLoadedAt.set(sessionId, Date.now());
        const stopReason = res?.stopReason || 'end_turn';
        this.store.emitEvent(this.id, sessionId, 'turn.end', {
          turnId,
          status: stopReason === 'cancelled' ? 'cancelled' : 'done',
          stopReason,
          usage: res?.usage || null,
        });
      })
      .catch((err) => {
        if (injectedPhoneContext) this._phonePromptInjected.delete(sessionId);
        this._lastLoadedAt.set(sessionId, Date.now());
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

  _appendReplay(buf, role, patch) {
    if (!this._replayTextAfterToolCount) this._replayTextAfterToolCount = new WeakMap();
    const last = buf[buf.length - 1];
    if (last && last.role === role) {
      if (patch.text) {
        if (this._replayNeedsBreak.has(last)) {
          this._replayNeedsBreak.delete(last);
          if (last.text && !last.text.endsWith('\n') && !patch.text.startsWith('\n')) {
            last.text += '\n\n';
          }
        }
        last.text += patch.text;
        if (last.tools.length > 0) {
          this._replayTextAfterToolCount.set(last, last.tools.length);
        }
      }
      if (patch.thinking) last.thinking += patch.thinking;
      if (patch.tool) {
        if (last.text && last.text.length > 0) this._replayNeedsBreak.add(last);
        const idx = last.tools.findIndex((t) => t.callId === patch.tool.callId);
        if (idx >= 0) {
          const cur = last.tools[idx];
          if (patch.tool.name) cur.name = patch.tool.name;
          if (patch.tool.title && (patch.tool.title !== 'Tool' || !cur.title)) cur.title = patch.tool.title;
          if (patch.tool.input) cur.input = patch.tool.input;
          if (patch.tool.output) cur.output = patch.tool.output;
          if (patch.tool.diff) cur.diff = patch.tool.diff;
          if (patch.tool.status) cur.status = patch.tool.status;
        } else {
          last.tools.push({
            callId: patch.tool.callId || `tc_${Date.now()}`,
            name: patch.tool.name || 'tool',
            title: patch.tool.title || patch.tool.name || 'Tool',
            input: patch.tool.input || '',
            output: patch.tool.output || '',
            diff: patch.tool.diff ?? null,
            status: patch.tool.status || 'completed',
          });
        }
      }
      return;
    }
    const created = {
      id: `oc_r_${buf.length}_${Date.now()}`,
      role,
      text: patch.text || '',
      thinking: patch.thinking || '',
      tools: patch.tool
        ? [
            {
              callId: patch.tool.callId || `tc_${Date.now()}`,
              name: patch.tool.name || 'tool',
              title: patch.tool.title || patch.tool.name || 'Tool',
              input: patch.tool.input || '',
              output: patch.tool.output || '',
              diff: patch.tool.diff ?? null,
              status: patch.tool.status || 'completed',
            },
          ]
        : [],
      attachments: [],
      status: 'done',
      createdAt: Date.now(),
    };
    buf.push(created);
  }

  _onNotification(method, params) {
    if (method !== 'session/update') return;
    const sessionId = params.sessionId;
    const update = params.update;
    if (!sessionId || !update) return;

    const replayBuf = this._replayBuffers.get(sessionId);
    if (replayBuf) {
      switch (update.sessionUpdate) {
        case 'user_message_chunk': {
          const text = extractText(update.content);
          if (text) this._appendReplay(replayBuf, 'user', { text });
          return;
        }
        case 'agent_message_chunk': {
          const text = extractText(update.content);
          if (text) this._appendReplay(replayBuf, 'assistant', { text });
          return;
        }
        case 'agent_thought_chunk': {
          const text = extractText(update.content);
          if (text) this._appendReplay(replayBuf, 'assistant', { thinking: text });
          return;
        }
        case 'tool_call': {
          this._appendReplay(replayBuf, 'assistant', {
            tool: {
              callId: update.toolCallId || `tc_${Date.now()}`,
              name: update.kind || update.title || 'tool',
              title: deriveToolTitle(update),
              input: update.rawInput ? JSON.stringify(update.rawInput, null, 2) : '',
              output: extractText(update.content) || extractRawOutput(update.rawOutput),
              diff: extractDiff(update),
              status: update.status || 'completed',
            },
          });
          return;
        }
        case 'tool_call_update': {
          const toolPatch = {
            callId: update.toolCallId || `tc_${Date.now()}`,
            status: update.status || 'completed',
          };
          if (update.kind) toolPatch.name = update.kind;
          const derivedTitle = typeof update.title === 'string' && update.title.trim() ? update.title.trim() : null;
          if (derivedTitle) toolPatch.title = derivedTitle;
          if (update.rawInput) toolPatch.input = JSON.stringify(update.rawInput, null, 2);
          const out = extractText(update.content) || extractRawOutput(update.rawOutput);
          if (out) toolPatch.output = out;
          const diff = extractDiff(update);
          if (diff) toolPatch.diff = diff;
          this._appendReplay(replayBuf, 'assistant', { tool: toolPatch });
          return;
        }
        default:
          break;
      }
    }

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
          title: deriveToolTitle(update),
          input: update.rawInput ? JSON.stringify(update.rawInput, null, 2) : '',
          output: extractText(update.content) || extractRawOutput(update.rawOutput),
          diff,
          status: update.status || 'running',
        });
        if (diff) this.store.emitEvent(this.id, sessionId, 'diff.update', { diff });
        break;
      }
      case 'tool_call_update': {
        const callId = update.toolCallId;
        const diff = extractDiff(update);
        const out = extractText(update.content) || extractRawOutput(update.rawOutput);
        this.store.emitEvent(this.id, sessionId, 'tool.update', {
          callId,
          title: typeof update.title === 'string' && update.title.trim() ? update.title.trim() : undefined,
          input: update.rawInput ? JSON.stringify(update.rawInput, null, 2) : undefined,
          output: out || undefined,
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
      case 'config_option_update': {
        const sessionModels = parseConfigOptions(update.configOptions);
        if (!sessionModels) break;
        if (sessionModels.models.length > 0) {
          this.models = sessionModels.models;
          this.store.emit('engine', this.info());
        }
        if (sessionModels.currentModelId) {
          this.store.upsertSession(this.id, sessionId, { model: sessionModels.currentModelId });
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
