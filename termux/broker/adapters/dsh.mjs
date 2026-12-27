// Priority 3 Adapter: DeepSeek Harness (`dsh web`) via Termux glibc-runner (`grun`) + dns.mjs.
// Handles launch-token -> dsh-auth-* cookie exchange, /api/* unary RPC, /api/remote.mux WS,
// image attachments, model listing, session rename/delete/compact, and $events/result approvals.
import { spawn, spawnSync } from 'node:child_process';
import crypto from 'node:crypto';
import { EventEmitter } from 'node:events';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';
import {
  buildPhoneEnvVars,
  hasPhoneContextBlock,
  isPhonePromptEnabled,
  stripPhoneContextBlock,
  wrapPhoneContextBlock,
} from '../phone-mcp.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DNS_PRELOAD = path.resolve(__dirname, '../../dns.mjs');
const LAUNCH_RE = /https?:\/\/(?:127\.0\.0\.1|localhost):\d+\S*[?&]token=[^\s&]+/;

function hasCommand(bin) {
  try {
    return spawnSync('which', [bin], { stdio: 'ignore' }).status === 0;
  } catch {
    return false;
  }
}

function whichPath(bin) {
  try {
    const r = spawnSync('which', [bin], { encoding: 'utf8' });
    return r.status === 0 ? r.stdout.trim().split(/\r?\n/)[0] || null : null;
  } catch {
    return null;
  }
}

function isElfBinary(file) {
  try {
    const fd = fs.openSync(file, 'r');
    const buf = Buffer.alloc(4);
    fs.readSync(fd, buf, 0, 4, 0);
    fs.closeSync(fd);
    return buf.equals(Buffer.from([0x7f, 0x45, 0x4c, 0x46]));
  } catch {
    return false;
  }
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

export class DshAdapter {
  constructor({ store, log }) {
    this.id = 'dsh';
    this.name = 'DSH';
    this.priority = 3;
    this.store = store;
    this.log = log;
    this.status = 'stopped';
    this.error = null;
    this.pid = null;
    this.startedAt = null;
    this.child = null;
    this.baseUrl = null;
    this.authority = null;
    this.cookieHeader = null;
    this.ws = null;
    this.clientId = null;
    this.models = [];
    this._defaultModel = null;
    this.defaultCwd = process.env.AGENT_BRIDGE_CWD || process.env.HOME || '/';
    this._followed = new Map();
    this._approvals = new Map();
    this._loadedSessions = new Set();
    this._sawStreamDelta = new Set();
    this._phonePromptInjected = new Set();
    this._sessionFiles = new Map(); // sessionId -> file path on disk
    this._lastDiskScanAt = 0;
  }

  info() {
    return {
      id: this.id,
      name: this.name,
      priority: this.priority,
      protocol: 'dsh-web-mux',
      status: this.status,
      pid: this.pid,
      startedAt: this.startedAt,
      error: this.error,
      cwd: this.defaultCwd,
      baseUrl: this.baseUrl,
      models: this.models,
      phoneControl: {
        mcp: false,
        cli: true,
        instructions: isPhonePromptEnabled(),
      },
    };
  }

  _commandSpec() {
    if (process.env.AGENT_BRIDGE_DSH_CMD) {
      const parts = process.env.AGENT_BRIDGE_DSH_CMD.split(/\s+/).filter(Boolean);
      return { cmd: parts[0], args: parts.slice(1), useGrun: false };
    }
    // glibc-runner (2.0+) rejects bare command names — it only accepts an existing path —
    // and cannot launch a wrapper script such as dsh-termux's bash launcher. Route `dsh`
    // through grun only when it resolves to a real ELF binary; otherwise exec it directly.
    const dshPath = whichPath('dsh');
    const useGrun = Boolean(dshPath) && isElfBinary(dshPath) && hasCommand('grun');
    if (useGrun) {
      return {
        cmd: 'grun',
        args: [dshPath, 'web', '--host', '127.0.0.1', '--port', '0', '--no-open'],
        useGrun: true,
      };
    }
    return {
      cmd: dshPath || 'dsh',
      args: ['web', '--host', '127.0.0.1', '--port', '0', '--no-open'],
      useGrun: false,
    };
  }

  _parseModelCatalog(catalog) {
    const out = [];
    if (Array.isArray(catalog?.groups)) {
      for (const group of catalog.groups) {
        const provider = group?.id || group?.provider || '';
        for (const m of Array.isArray(group?.models) ? group.models : []) {
          const model = m?.id || m?.model;
          if (!model) continue;
          const id = provider ? `${provider}/${model}` : String(model);
          out.push({
            id,
            name: m.name || m.label || id,
            provider: provider || null,
            model: String(model),
          });
        }
      }
    } else {
      const list = Array.isArray(catalog) ? catalog : catalog?.models || [];
      for (const m of list) {
        const provider = m?.provider || null;
        const rawId = m?.id || m?.model || m?.name || String(m);
        const model =
          m?.model ||
          (provider && rawId.startsWith(`${provider}/`) ? rawId.slice(provider.length + 1) : rawId);
        const id = provider && !rawId.includes('/') ? `${provider}/${model}` : rawId;
        out.push({
          id,
          name: m?.name || m?.label || id,
          provider,
          model,
        });
      }
    }
    return out;
  }

  async _discoverModels() {
    let catalog = null;
    try {
      catalog = await this._rpcCall('models/catalog', {});
    } catch {
      try {
        catalog = await this._rpcCall('session/modelCatalog', {});
      } catch {
        return;
      }
    }
    const parsed = this._parseModelCatalog(catalog);
    if (parsed.length > 0) this.models = parsed;
    const def = catalog?.default;
    if (def?.provider && def?.model) {
      this._defaultModel = `${def.provider}/${def.model}`;
    } else if (this.models.length > 0) {
      this._defaultModel = this.models[0].id;
    }
  }

  async start({ cwd } = {}) {
    if (this.status === 'running' && this.child && !this.child.killed && this.cookieHeader) {
      return this.info();
    }
    if (cwd) this.defaultCwd = cwd;
    this.status = 'starting';
    this.error = null;

    const { cmd, args, useGrun } = this._commandSpec();
    const env = { ...process.env, ...buildPhoneEnvVars(this.brokerAuth) };
    if (useGrun) {
      delete env.LD_PRELOAD;
      if (fs.existsSync(DNS_PRELOAD)) {
        env.NODE_OPTIONS = [env.NODE_OPTIONS, `--import=${DNS_PRELOAD}`].filter(Boolean).join(' ');
      }
    }

    this.log(`starting: ${cmd} ${args.join(' ')}`);
    const child = spawn(cmd, args, {
      cwd: this.defaultCwd,
      env,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    this.child = child;
    this.pid = child.pid || null;

    let resolvedUrl = null;
    const launchPromise = new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('timed out waiting for dsh web launch URL')), 30_000);
      timer.unref?.();

      const scan = (chunk) => {
        for (const line of chunk.split(/\r?\n/)) {
          if (!line.trim()) continue;
          this.log(line.replace(/token=[^\s&]+/g, 'token=<redacted>'));
          if (!resolvedUrl) {
            const m = line.match(LAUNCH_RE);
            if (m) {
              resolvedUrl = m[0];
              clearTimeout(timer);
              resolve(resolvedUrl);
            }
          }
        }
      };

      child.stdout.setEncoding('utf8');
      child.stderr.setEncoding('utf8');
      child.stdout.on('data', scan);
      child.stderr.on('data', scan);
      child.once('exit', (code, sig) => {
        clearTimeout(timer);
        if (!resolvedUrl) reject(new Error(`dsh web exited early (code=${code}, signal=${sig})`));
      });
      child.once('error', (err) => {
        clearTimeout(timer);
        reject(err);
      });
    });

    child.on('exit', () => {
      if (this.child === child) {
        this.status = 'stopped';
        this.pid = null;
        this.child = null;
        this.cookieHeader = null;
        this._closeWs();
        this._loadedSessions.clear();
        this._approvals.clear();
        this._followed.clear();
        this._sawStreamDelta.clear();
        this._phonePromptInjected.clear();
        this.store.emit('engine', this.info());
      }
    });

    try {
      const launchUrl = new URL(await launchPromise);
      const token = launchUrl.searchParams.get('token');
      this.baseUrl = `${launchUrl.protocol}//${launchUrl.host}`;
      this.authority = launchUrl.host;
      await this._exchangeCookie(token);
      await this._connectMux();

      // Best-effort DSH model discovery via models/catalog (fallback session/modelCatalog)
      await this._discoverModels();

      this.status = 'running';
      this.startedAt = Date.now();
      this.log(`connected to dsh web at ${this.baseUrl}`);
      this.store.emit('engine', this.info());
      return this.info();
    } catch (err) {
      this.error = err.message;
      this.status = 'error';
      this.log(`start failed: ${err.message}`);
      await this.stop();
      throw err;
    }
  }

  async stop() {
    this._closeWs();
    this._loadedSessions.clear();
    this._approvals.clear();
    this._followed.clear();
    this._sawStreamDelta.clear();
    this._phonePromptInjected.clear();
    if (this.child) {
      const c = this.child;
      this.child = null;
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
    this.status = 'stopped';
    this.cookieHeader = null;
    this.baseUrl = null;
    this.store.emit('engine', this.info());
    return this.info();
  }

  async ensureRunning() {
    if (this.status !== 'running' || !this.cookieHeader) {
      await this.start();
    }
  }

  _exchangeCookie(token) {
    return new Promise((resolve, reject) => {
      const u = new URL(`/?token=${encodeURIComponent(token)}`, this.baseUrl);
      const req = http.request(
        {
          hostname: u.hostname,
          port: u.port,
          path: u.pathname + u.search,
          method: 'GET',
          headers: { Host: this.authority },
        },
        (res) => {
          res.resume();
          if (res.statusCode !== 303 && res.statusCode !== 302) {
            return reject(new Error(`dsh login failed (HTTP ${res.statusCode})`));
          }
          const rawCookies = res.headers['set-cookie'] || [];
          const authCookie = rawCookies
            .map((c) => c.split(';')[0].trim())
            .find((c) => c.startsWith('dsh-auth-'));
          if (!authCookie) {
            return reject(new Error('dsh login response missing dsh-auth cookie'));
          }
          this.cookieHeader = authCookie;
          resolve(authCookie);
        },
      );
      req.on('error', reject);
      req.end();
    });
  }

  _rpcCall(endpoint, args = {}) {
    return new Promise((resolve, reject) => {
      const u = new URL(`/api/${endpoint}`, this.baseUrl);
      const body = Buffer.from(
        JSON.stringify({
          type: 'client-request',
          rpcId: crypto.randomUUID(),
          method: endpoint,
          payload: { args },
        }),
      );
      const req = http.request(
        {
          hostname: u.hostname,
          port: u.port,
          path: u.pathname,
          method: 'POST',
          headers: {
            Host: this.authority,
            Cookie: this.cookieHeader,
            'Content-Type': 'application/json',
            'Content-Length': body.length,
          },
        },
        (res) => {
          const chunks = [];
          res.on('data', (c) => chunks.push(c));
          res.on('end', () => {
            const text = Buffer.concat(chunks).toString('utf8');
            if (res.statusCode >= 400) {
              return reject(new Error(`dsh RPC ${endpoint} HTTP ${res.statusCode}: ${text}`));
            }
            try {
              const parsed = JSON.parse(text);
              const result = parsed.result ?? parsed;
              if (result && result.ok === false) {
                return reject(new Error(result.error?.message || `dsh RPC ${endpoint} failed`));
              }
              resolve(result?.value ?? result?.data ?? result);
            } catch (e) {
              reject(e);
            }
          });
        },
      );
      req.on('error', reject);
      req.end(body);
    });
  }

  async _connectMux() {
    this._closeWs();
    const wsUrl = this.baseUrl.replace(/^http/, 'ws') + '/api/remote.mux';
    await new Promise((resolve, reject) => {
      const u = new URL(wsUrl);
      const key = crypto.randomBytes(16).toString('base64');
      const req = http.request({
        hostname: u.hostname,
        port: u.port,
        path: u.pathname,
        headers: {
          Host: this.authority,
          Cookie: this.cookieHeader,
          Connection: 'Upgrade',
          Upgrade: 'websocket',
          'Sec-WebSocket-Version': '13',
          'Sec-WebSocket-Key': key,
        },
      });
      req.on('upgrade', (_res, socket, head) => {
        const mux = new RawWsClient(socket, head);
        this.ws = mux;
        const eventsStreamId = crypto.randomUUID();
        let readyResolved = false;

        mux.on('message', (text) => {
          let frame;
          try {
            frame = JSON.parse(text);
          } catch {
            return;
          }
          if (frame.streamId === eventsStreamId && frame.type === 'item') {
            const val = frame.value || {};
            if (val.type === 'ready') {
              this.clientId = val.clientId || null;
              if (!readyResolved) {
                readyResolved = true;
                resolve();
              }
            } else if (val.type === 'waterfall') {
              this._onWaterfall(val);
            } else if (val.type === 'cancel' && val.eventId) {
              const approvalId = `dsh_apr_${val.eventId}`;
              const pending = this._approvals.get(approvalId);
              if (pending) {
                this._approvals.delete(approvalId);
                this.store.emitEvent(this.id, pending.sessionId, 'approval.resolved', {
                  approvalId,
                  decision: 'cancelled',
                });
              }
            }
            return;
          }
          this._onMuxFrame(frame);
        });

        mux.on('close', () => {
          if (!readyResolved) reject(new Error('dsh mux closed before ready'));
        });

        mux.sendJson({
          type: 'open',
          streamId: eventsStreamId,
          endpoint: '$events',
          payload: { args: {} },
        });
      });
      req.on('response', (res) => {
        res.resume();
        reject(new Error(`dsh mux upgrade rejected (HTTP ${res.statusCode})`));
      });
      req.on('error', reject);
      req.end();
    });
  }

  _closeWs() {
    this._followed.clear();
    if (this.ws) {
      try {
        this.ws.close();
      } catch {}
      this.ws = null;
    }
  }

  _ensureFollow(sessionId) {
    if (!this.ws || this._followed.has(sessionId)) return;
    const streamId = crypto.randomUUID();
    this._followed.set(sessionId, streamId);
    this.ws.sendJson({
      type: 'open',
      streamId,
      endpoint: 'session/follow',
      payload: {
        args: {
          request: {
            address: { kind: 'session', sessionId },
            assistantStream: true,
            maxMessages: 200,
            turnWindow: { minMessages: 50, minTurns: 2 },
          },
        },
      },
    });
  }

  _handleFollowEvent(sessionId, ev) {
    if (!ev || typeof ev !== 'object') return;
    const kind = ev.type || ev.kind;
    const d = ev.data && typeof ev.data === 'object' ? ev.data : ev;
    if (kind === 'turn/start') {
      this._sawStreamDelta.delete(sessionId);
      const turnId = ev.turnId || (d.turn != null ? String(d.turn) : String(ev.seq ?? ''));
      this.store.emitEvent(this.id, sessionId, 'turn.start', { turnId });
    } else if (kind === 'turn/end') {
      this._sawStreamDelta.delete(sessionId);
      const rawReason = d.reason ?? ev.reason;
      const reasonKind = typeof rawReason === 'string' ? rawReason : rawReason?.kind || 'completed';
      const status = reasonKind === 'aborted' ? 'cancelled' : reasonKind === 'error' ? 'error' : 'done';
      const error = rawReason?.error?.message || d.error?.message || ev.error?.message || null;
      this.store.emitEvent(this.id, sessionId, 'turn.end', {
        status,
        error,
        usage: d.usage || ev.usage || null,
      });
    } else if (kind === 'tool-call' || kind === 'tool/call') {
      const rawInput = d.arguments ?? d.input ?? ev.input;
      this.store.emitEvent(this.id, sessionId, 'tool.call', {
        callId: d.callId || d.id || ev.callId || ev.id || `dsh_tc_${Date.now()}`,
        name: d.name || d.toolName || ev.toolName || ev.name || 'tool',
        title: d.title || d.name || d.toolName || ev.title || ev.toolName || 'Tool',
        input:
          rawInput != null
            ? typeof rawInput === 'string'
              ? rawInput
              : JSON.stringify(rawInput, null, 2)
            : '',
        status: 'running',
      });
    } else if (kind === 'tool/result') {
      const msg = d.message;
      const callId = msg?.toolCallId || d.callId || ev.callId || ev.id;
      let output = '';
      if (msg && Array.isArray(msg.content)) {
        output = msg.content
          .filter((b) => b && b.type === 'text')
          .map((b) => b.text || '')
          .join('');
      } else if (typeof d.output === 'string') {
        output = d.output;
      } else if (d.output !== undefined) {
        output = JSON.stringify(d.output);
      } else if (typeof ev.output === 'string') {
        output = ev.output;
      } else if (ev.output !== undefined) {
        output = JSON.stringify(ev.output);
      }
      const isError = Boolean(msg?.isError || d.error || d.ok === false || ev.ok === false);
      this.store.emitEvent(this.id, sessionId, 'tool.update', {
        callId,
        output,
        status: isError ? 'error' : 'completed',
      });
    } else if (kind === 'assistant/message') {
      if (d.usage) {
        this.store.emitEvent(this.id, sessionId, 'usage.update', {
          inputTokens: d.usage.inputTokens,
          outputTokens: d.usage.outputTokens,
          totalTokens: d.usage.totalTokens,
        });
      }
      if (!this._sawStreamDelta.has(sessionId)) {
        const blocks = Array.isArray(d.message?.content)
          ? d.message.content
          : Array.isArray(d.content)
            ? d.content
            : [];
        for (const b of blocks) {
          if (b?.type === 'reasoning' && b.text) {
            this.store.emitEvent(this.id, sessionId, 'thinking.delta', { text: b.text });
          } else if (b?.type === 'text' && b.text) {
            this.store.emitEvent(this.id, sessionId, 'text.delta', { text: b.text });
          }
        }
      }
      this._sawStreamDelta.delete(sessionId);
    } else if (kind === 'todo/write') {
      const todos = Array.isArray(d.todos) ? d.todos : [];
      const items = todos.map((t) => ({
        content: String(t?.content || ''),
        status: t?.status === 'completed' || t?.status === 'in_progress' ? t.status : 'pending',
      }));
      this.store.emitEvent(this.id, sessionId, 'plan.update', { items });
    } else if (kind === 'session/title') {
      if (typeof d.title === 'string' && d.title) {
        this.store.emitEvent(this.id, sessionId, 'session.title', { title: d.title });
      }
    } else if (kind === 'model/selection') {
      if (d.provider && d.model) {
        this.store.upsertSession(this.id, sessionId, { model: `${d.provider}/${d.model}` });
      }
    } else if (kind === 'chunk' || kind === 'text-chunks' || kind === 'reasoning-chunks') {
      const part = ev.part || ev;
      if (part.kind === 'reasoning' || kind === 'reasoning-chunks') {
        const text = part.delta ?? part.text ?? '';
        if (text) {
          this._sawStreamDelta.add(sessionId);
          this.store.emitEvent(this.id, sessionId, 'thinking.delta', { text });
        }
      } else if (part.kind === 'text' || kind === 'text-chunks' || part.delta || part.text) {
        const text = part.delta ?? part.text ?? '';
        if (text) {
          this._sawStreamDelta.add(sessionId);
          this.store.emitEvent(this.id, sessionId, 'text.delta', { text });
        }
      }
    }
  }

  _onMuxFrame(frame) {
    if ((frame.type === 'end' || frame.type === 'error') && frame.streamId) {
      for (const [sid, stid] of this._followed.entries()) {
        if (stid === frame.streamId) {
          this._followed.delete(sid);
          break;
        }
      }
      return;
    }
    if (frame.type !== 'item' || !frame.value) return;
    let sessionId = null;
    for (const [sid, stid] of this._followed.entries()) {
      if (stid === frame.streamId) {
        sessionId = sid;
        break;
      }
    }
    if (!sessionId) return;

    const val = frame.value;
    if (val.type === 'snapshot') {
      const existing = this.store.get(this.id, sessionId);
      const projTitle = val.projections?.values?.title;
      if (!existing || existing.messages.length === 0) {
        const records = Array.isArray(val.records) ? val.records : [];
        const events = records.map((r) => r?.event || r).filter(Boolean);
        const msgs = this._parseDshEvents(events);
        if (msgs.length > 0) {
          this._loadedSessions.add(sessionId);
          this.store.hydrateMessages(this.id, sessionId, msgs, {
            title: projTitle || undefined,
          });
        } else if (projTitle) {
          this.store.upsertSession(this.id, sessionId, { title: projTitle });
        }
      }
      return;
    }

    if (val.type === 'event') {
      this._handleFollowEvent(sessionId, val.event);
      return;
    }

    if (val.type === 'assistant-stream') {
      const sf = val.frame || {};
      if (sf.type === 'chunk' && sf.chunk) {
        const chunk = sf.chunk;
        if (chunk.type === 'text-delta') {
          const text = chunk.text ?? chunk.delta ?? '';
          if (text) {
            this._sawStreamDelta.add(sessionId);
            this.store.emitEvent(this.id, sessionId, 'text.delta', { text });
          }
        } else if (chunk.type === 'reasoning-delta') {
          const text = chunk.text ?? chunk.delta ?? '';
          if (text) {
            this._sawStreamDelta.add(sessionId);
            this.store.emitEvent(this.id, sessionId, 'thinking.delta', { text });
          }
        } else if (chunk.type === 'usage' && chunk.usage) {
          this.store.emitEvent(this.id, sessionId, 'usage.update', {
            inputTokens: chunk.usage.inputTokens,
            outputTokens: chunk.usage.outputTokens,
            totalTokens: chunk.usage.totalTokens,
          });
        }
      }
      return;
    }

    // Graceful fallback for flat event frames
    this._handleFollowEvent(sessionId, val);
  }

  _onWaterfall(val) {
    if (val.event && val.event !== 'approval/request') return;
    const req = val.request || val.payload || {};
    const sessionId = val.agentId || val.sessionId || req.sessionId || 'default';
    const eventId = val.eventId;
    if (!eventId) return;
    const approvalId = `dsh_apr_${eventId}`;
    this._approvals.set(approvalId, { eventId, sessionId });
    const toolName = req.toolName || val.name || 'dsh-tool';
    const displayReason =
      req.displayReason && typeof req.displayReason === 'object'
        ? req.displayReason.en || Object.values(req.displayReason).find((v) => typeof v === 'string')
        : null;
    const description = displayReason || req.reason || req.command || req.message || JSON.stringify(req, null, 2);
    this.store.emitEvent(this.id, sessionId, 'approval.request', {
      approvalId,
      toolName,
      title: req.title || `Allow ${toolName}?`,
      command: description,
      options: [
        { id: 'allow_once', label: 'Approve' },
        { id: 'deny', label: 'Deny' },
      ],
    });
  }

  async createSession({ cwd, model } = {}) {
    await this.ensureRunning();
    const res = await this._rpcCall('session/create', { request: cwd ? { cwd } : {} });
    const sessionId = res?.sessionId || res?.id || res?.session?.id || `dsh_${crypto.randomUUID()}`;
    this._loadedSessions.add(sessionId);
    const rec = this.store.upsertSession(this.id, sessionId, {
      cwd: cwd || this.defaultCwd,
      model: model || this._defaultModel || this.models[0]?.id || null,
      commands: [{ name: 'compact', description: 'Compact DSH conversation' }],
    });
    this._ensureFollow(sessionId);
    return this.store.summaryOf(rec);
  }

  async listSessions() {
    if (this.status === 'running' && this.cookieHeader) {
      try {
        const res = await this._rpcCall('session/list', { _request: {} });
        const rows = Array.isArray(res) ? res : res?.items || res?.sessions || [];
        for (const row of rows) {
          const id = row?.sessionId || row?.id;
          if (!id || row.archived || row.origin === 'subagent') continue;
          const projTitle = row.projections?.values?.title || row.projections?.title;
          this.store.upsertSession(this.id, id, {
            title: row.title || projTitle || 'DSH Session',
            cwd: row.cwd || this.defaultCwd,
            updatedAt: parseTimestamp(row.updatedAt || row.createdAt),
          });
        }
      } catch {}
    }

    if (!process.env.AGENT_BRIDGE_DSH_CMD && Date.now() - this._lastDiskScanAt > 4000) {
      this._lastDiskScanAt = Date.now();
      this._scanDshDiskSessions();
    }

    return this.store.list(this.id);
  }

  _scanDshDiskSessions() {
    const dshHome = process.env.DSH_HOME || path.join(os.homedir(), '.dsh');
    const root = path.join(dshHome, 'sessions');
    if (!fs.existsSync(root)) return;
    try {
      for (const proj of fs.readdirSync(root, { withFileTypes: true })) {
        if (!proj.isDirectory()) continue;
        const projDir = path.join(root, proj.name);
        for (const sess of fs.readdirSync(projDir, { withFileTypes: true })) {
          if (!sess.isDirectory()) continue;
          const sessDir = path.join(projDir, sess.name);
          const files = fs.readdirSync(sessDir);
          const logName = files.find((n) => /^session\.v4\.jsonl(?:\.zstd)?$/.test(n));
          if (!logName) continue;
          const fullPath = path.join(sessDir, logName);
          this._sessionFiles.set(sess.name, fullPath);
          const stat = fs.statSync(fullPath);
          const meta = this._peekDshFileMeta(fullPath);
          if (meta?.origin === 'subagent') continue;
          this.store.upsertSession(this.id, sess.name, {
            title: meta?.title || meta?.firstPrompt || 'DSH Session',
            cwd: meta?.cwd || this.defaultCwd,
            updatedAt: stat.mtimeMs,
          });
        }
      }
    } catch {}
  }

  _readDshLogLines(filePath) {
    try {
      const rawBuf = fs.readFileSync(filePath);
      let text;
      if (filePath.endsWith('.zstd')) {
        if (typeof zlib.zstdDecompressSync === 'function') {
          text = zlib.zstdDecompressSync(rawBuf).toString('utf8');
        } else {
          return [];
        }
      } else {
        text = rawBuf.toString('utf8');
      }
      return text.split(/\r?\n/).filter(Boolean);
    } catch {
      return [];
    }
  }

  _peekDshFileMeta(filePath) {
    const lines = this._readDshLogLines(filePath);
    if (lines.length === 0) return null;
    let header = null;
    let title = null;
    let firstPrompt = null;
    for (const line of lines) {
      try {
        const obj = JSON.parse(line);
        if (!header) {
          header = obj;
          continue;
        }
        if (obj.type === 'session/title' && obj.data?.title) title = obj.data.title;
        if (!firstPrompt && obj.type === 'user/message') {
          const blocks = Array.isArray(obj.data?.content) ? obj.data.content : [];
          const txt = blocks.filter((b) => b.type === 'text').map((b) => b.text).join('').trim();
          if (txt) firstPrompt = txt.split('\n')[0].slice(0, 48);
        }
      } catch {}
    }
    return { origin: header?.origin, cwd: header?.cwd, title, firstPrompt };
  }

  _parseDshEvents(events, sessionId = null) {
    const msgs = [];
    let currentAsst = null;
    const ensureAsst = () => {
      if (!currentAsst) {
        currentAsst = {
          id: `dsh_a_${msgs.length}`,
          role: 'assistant',
          text: '',
          thinking: '',
          tools: [],
          attachments: [],
          status: 'done',
          createdAt: Date.now(),
        };
        msgs.push(currentAsst);
      }
      return currentAsst;
    };
    const textOf = (content) =>
      Array.isArray(content)
        ? content.filter((b) => b && b.type === 'text').map((b) => b.text || '').join('')
        : typeof content === 'string'
          ? content
          : '';

    for (const ev of events) {
      if (!ev) continue;
      const type = ev.type || ev.kind;
      const d = ev.data || ev;
      if (type === 'user/message') {
        if (d.source?.kind && d.source.kind !== 'user') continue;
        let text = textOf(d.content);
        if (hasPhoneContextBlock(text)) {
          if (sessionId) this._phonePromptInjected.add(sessionId);
          text = stripPhoneContextBlock(text);
        }
        if (text.trim()) {
          currentAsst = null;
          msgs.push({
            id: d.id || `dsh_u_${msgs.length}`,
            role: 'user',
            text,
            thinking: '',
            tools: [],
            attachments: [],
            status: 'done',
            createdAt: parseTimestamp(ev.time),
          });
        }
      } else if (type === 'assistant/message') {
        const a = ensureAsst();
        const blocks = Array.isArray(d.message?.content) ? d.message.content : Array.isArray(d.content) ? d.content : [];
        for (const b of blocks) {
          if (b.type === 'reasoning' && b.text) a.thinking += b.text;
          else if (b.type === 'text' && b.text) a.text += (a.text ? '\n' : '') + b.text;
        }
      } else if (type === 'tool/call') {
        const a = ensureAsst();
        a.tools.push({
          callId: d.callId || d.id || `dsh_tc_${a.tools.length}`,
          name: d.name || d.toolName || 'tool',
          title: d.title || d.name || 'Tool',
          input: typeof d.arguments === 'string' ? d.arguments : JSON.stringify(d.arguments ?? d.input ?? {}, null, 2),
          output: '',
          diff: null,
          status: 'completed',
        });
      } else if (type === 'tool/result') {
        const a = ensureAsst();
        const cid = d.message?.toolCallId || d.callId;
        const t = a.tools.find((x) => x.callId === cid);
        const out = d.message ? textOf(d.message.content) : typeof d.output === 'string' ? d.output : JSON.stringify(d.output ?? '');
        if (t) {
          t.output = out;
          t.status = d.message?.isError || d.ok === false ? 'error' : 'completed';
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
    if (!force && this._loadedSessions.has(sessionId) && existing && existing.messages.length > 0 && Date.now() - lastLoaded < 1500) {
      return;
    }

    // 1) Try live RPC session/projections + session/page if running
    if (this.status === 'running' && this.cookieHeader) {
      this._ensureFollow(sessionId);
      try {
        const proj = await this._rpcCall('session/projections', { request: { sessionId } }).catch(() => null);
        const throughSeq = Number(proj?.asOfSeq || proj?.logSeq || 0);
        const page = await this._rpcCall('session/page', {
          request: {
            address: { kind: 'session', sessionId },
            ...(throughSeq > 0 ? { throughSeq } : {}),
            maxMessages: 200,
          },
        });
        const records = Array.isArray(page?.records) ? page.records : [];
        const events = records.map((r) => r?.event || r).filter(Boolean);
        const msgs = this._parseDshEvents(events, sessionId);
        if (msgs.length > 0) {
          this._loadedSessions.add(sessionId);
          this._lastLoadedAt.set(sessionId, Date.now());
          this.store.hydrateMessages(
            this.id,
            sessionId,
            msgs,
            { title: proj?.values?.title || undefined },
            { force: true },
          );
          return;
        }
      } catch {}
    }

    // 2) Disk fallback (~/.dsh/sessions/*/*/session.v4.jsonl)
    if (!this._sessionFiles.has(sessionId) && !process.env.AGENT_BRIDGE_DSH_CMD) {
      this._scanDshDiskSessions();
    }
    const filePath = this._sessionFiles.get(sessionId);
    if (filePath) {
      const lines = this._readDshLogLines(filePath);
      const events = [];
      let title = null;
      for (let i = 1; i < lines.length; i++) {
        try {
          const obj = JSON.parse(lines[i]);
          if (obj.type === 'session/title' && obj.data?.title) title = obj.data.title;
          else events.push(obj);
        } catch {}
      }
      const msgs = this._parseDshEvents(events, sessionId);
      if (msgs.length > 0) {
        this._loadedSessions.add(sessionId);
        this._lastLoadedAt.set(sessionId, Date.now());
        this.store.hydrateMessages(this.id, sessionId, msgs, { title: title || undefined }, { force: true });
      }
    }
  }

  async setModel(sessionId, model) {
    await this.ensureRunning();
    const raw = String(model || '').trim();
    const match = this.models.find((m) => m.id === raw || m.model === raw);
    let provider = match?.provider || '';
    let modelName = match?.model || raw;
    if (!provider && raw.includes('/')) {
      const idx = raw.indexOf('/');
      provider = raw.slice(0, idx);
      modelName = raw.slice(idx + 1);
    } else if (!provider && this.models[0]?.provider) {
      provider = this.models[0].provider;
    }
    const canonicalId = match?.id || (provider && !raw.includes('/') ? `${provider}/${modelName}` : raw);

    let selected = false;
    if (provider && modelName) {
      try {
        await this._rpcCall('session/selectModel', {
          request: { sessionId, provider, model: modelName },
        });
        selected = true;
      } catch {}
    }
    if (!selected) {
      try {
        await this._rpcCall('session/setModel', { request: { sessionId, model: raw } });
      } catch {}
    }
    const rec = this.store.upsertSession(this.id, sessionId, { model: canonicalId });
    return this.store.summaryOf(rec);
  }

  async renameSession(sessionId, title) {
    await this.ensureRunning();
    try {
      await this._rpcCall('session/rename', { request: { sessionId, title } });
    } catch {}
    const rec = this.store.upsertSession(this.id, sessionId, { title });
    this.store.emitEvent(this.id, sessionId, 'session.title', { title });
    return this.store.summaryOf(rec);
  }

  async deleteSession(sessionId) {
    this._loadedSessions.delete(sessionId);
    this._followed.delete(sessionId);
    this._sawStreamDelta.delete(sessionId);
    this._phonePromptInjected.delete(sessionId);
    if (this.status === 'running' && this.cookieHeader) {
      try {
        await this._rpcCall('workspace/archiveSession', {
          request: { sessionId, stopActivity: true },
        });
      } catch {
        try {
          await this._rpcCall('session/archive', { request: { sessionId } });
        } catch {}
      }
    }
    this.store.delete(this.id, sessionId);
    return { deleted: true };
  }

  async forkSession(sessionId) {
    await this.ensureRunning();
    const orig = this.store.get(this.id, sessionId);
    try {
      const res = await this._rpcCall('session/fork', { request: { sessionId } });
      const newId = res?.sessionId || res?.id;
      if (newId) {
        this._loadedSessions.add(newId);
        if (this._phonePromptInjected.has(sessionId)) {
          this._phonePromptInjected.add(newId);
        }
        const rec = this.store.upsertSession(this.id, newId, {
          title: `${orig?.title || 'DSH Session'} (fork)`,
          cwd: orig?.cwd || this.defaultCwd,
          model: orig?.model || this._defaultModel || this.models[0]?.id || null,
          commands: [{ name: 'compact', description: 'Compact DSH conversation' }],
        });
        this._ensureFollow(newId);
        return this.store.summaryOf(rec);
      }
    } catch {}
    return this.createSession({ cwd: orig?.cwd || this.defaultCwd, model: orig?.model });
  }

  async compactSession(sessionId) {
    return this.prompt(sessionId, { text: '/compact' });
  }

  async prompt(sessionId, { text, requestId, resolvedAttachments = [] } = {}) {
    await this.ensureRunning();
    this._ensureFollow(sessionId);
    this.store.appendUserMessage(this.id, sessionId, { requestId, text, attachments: resolvedAttachments });
    const id = requestId || crypto.randomUUID();
    const content = [];
    if (text) content.push({ type: 'text', text });
    for (const att of resolvedAttachments) {
      if (att.mimeType.startsWith('image/') && att.base64) {
        content.push({ type: 'image', mediaType: att.mimeType, data: att.base64 });
      } else {
        content.push({ type: 'text', text: `[Attached file: ${att.path}]` });
      }
    }
    const isSlash = typeof text === 'string' && text.trim().startsWith('/');
    let injectedPhoneContext = false;
    if (isPhonePromptEnabled() && !isSlash && !this._phonePromptInjected.has(sessionId)) {
      content.push({ type: 'text', text: wrapPhoneContextBlock({ mode: 'cli' }) });
      this._phonePromptInjected.add(sessionId);
      injectedPhoneContext = true;
    }
    try {
      await this._rpcCall('session/prompt', {
        request: { requestId: id, sessionId, mode: 'queue', content },
      });
    } catch (err) {
      if (injectedPhoneContext) this._phonePromptInjected.delete(sessionId);
      throw err;
    }
    return { accepted: true, requestId: id };
  }

  async cancel(sessionId) {
    if (!this.cookieHeader) return { accepted: false };
    await this._rpcCall('session/cancel', { request: { sessionId } });
    return { accepted: true };
  }

  async approve(sessionId, { approvalId, decision }) {
    const entry = this._approvals.get(approvalId);
    if (!entry) throw Object.assign(new Error('approval not found'), { status: 404 });
    this._approvals.delete(approvalId);
    const outcome =
      decision === 'pass'
        ? { kind: 'next' }
        : {
            kind: 'result',
            value:
              decision === 'deny' || decision === 'reject' || decision === 'cancelled'
                ? 'rejected'
                : 'allowed-once',
          };
    await this._rpcCall('$events/result', {
      clientId: this.clientId,
      eventId: entry.eventId,
      outcome,
    });
    this.store.emitEvent(this.id, sessionId, 'approval.resolved', { approvalId, decision });
    return { ok: true };
  }
}

const MAX_WS_FRAME = 8 * 1024 * 1024; // 8 MiB inbound frame/message cap

class RawWsClient extends EventEmitter {
  constructor(socket, head) {
    super();
    this.socket = socket;
    this._buf = Buffer.alloc(0);
    this._fragOpcode = 0;
    this._fragParts = [];
    this._fragLen = 0;
    this.closed = false;
    socket.on('data', (c) => this._onData(c));
    socket.on('close', () => this._markClosed());
    socket.on('error', () => this._markClosed());
    if (head && head.length) this._onData(head);
  }

  sendJson(obj) {
    this._send(0x1, Buffer.from(JSON.stringify(obj), 'utf8'));
  }

  close() {
    if (this.closed) return;
    this._send(0x8, Buffer.alloc(0));
    this._markClosed();
    try {
      this.socket.end();
    } catch {}
  }

  _send(opcode, payload) {
    if (this.closed || this.socket.destroyed) return;
    const mask = crypto.randomBytes(4);
    const len = payload.length;
    let header;
    if (len < 126) {
      header = Buffer.alloc(2);
      header[0] = 0x80 | opcode;
      header[1] = 0x80 | len;
    } else if (len < 65536) {
      header = Buffer.alloc(4);
      header[0] = 0x80 | opcode;
      header[1] = 0x80 | 126;
      header.writeUInt16BE(len, 2);
    } else {
      header = Buffer.alloc(10);
      header[0] = 0x80 | opcode;
      header[1] = 0x80 | 127;
      header.writeBigUInt64BE(BigInt(len), 2);
    }
    const masked = Buffer.alloc(len);
    for (let i = 0; i < len; i++) masked[i] = payload[i] ^ mask[i & 3];
    try {
      this.socket.write(Buffer.concat([header, mask, masked]));
    } catch {
      this._markClosed();
    }
  }

  _onData(chunk) {
    if (this.closed) return;
    this._buf = this._buf.length ? Buffer.concat([this._buf, chunk]) : chunk;
    while (this._buf.length >= 2) {
      const b0 = this._buf[0];
      const b1 = this._buf[1];
      const fin = (b0 & 0x80) !== 0;
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let len = b1 & 0x7f;
      let off = 2;
      if (len === 126) {
        if (this._buf.length < 4) return;
        len = this._buf.readUInt16BE(2);
        off = 4;
      } else if (len === 127) {
        if (this._buf.length < 10) return;
        const big = this._buf.readBigUInt64BE(2);
        if (big > BigInt(MAX_WS_FRAME)) {
          this.close();
          return;
        }
        len = Number(big);
        off = 10;
      }
      if (len > MAX_WS_FRAME) {
        this.close();
        return;
      }
      const maskLen = masked ? 4 : 0;
      if (this._buf.length < off + maskLen + len) return;
      const payload = Buffer.from(this._buf.subarray(off + maskLen, off + maskLen + len));
      if (masked) {
        const maskKey = this._buf.subarray(off, off + 4);
        for (let i = 0; i < payload.length; i++) payload[i] ^= maskKey[i & 3];
      }
      this._buf = this._buf.subarray(off + maskLen + len);

      if (opcode === 0x8) {
        this.close();
        return;
      }
      if (opcode === 0x9) {
        this._send(0xa, payload);
        continue;
      }
      if (opcode === 0xa) {
        this.emit('pong', payload);
        continue;
      }

      if (opcode === 0x0) {
        if (!this._fragOpcode) {
          this.close();
          return;
        }
        this._fragLen += payload.length;
        if (this._fragLen > MAX_WS_FRAME) {
          this.close();
          return;
        }
        this._fragParts.push(payload);
        if (fin) {
          const full = Buffer.concat(this._fragParts);
          const op = this._fragOpcode;
          this._fragOpcode = 0;
          this._fragParts = [];
          this._fragLen = 0;
          if (op === 0x1) this.emit('message', full.toString('utf8'));
        }
      } else if (opcode === 0x1 || opcode === 0x2) {
        if (this._fragOpcode) {
          this.close();
          return;
        }
        if (fin) {
          if (opcode === 0x1) this.emit('message', payload.toString('utf8'));
        } else {
          this._fragOpcode = opcode;
          this._fragParts = [payload];
          this._fragLen = payload.length;
        }
      }
    }
  }

  _markClosed() {
    if (this.closed) return;
    this.closed = true;
    this._fragOpcode = 0;
    this._fragParts = [];
    this._fragLen = 0;
    this.emit('close');
  }
}
