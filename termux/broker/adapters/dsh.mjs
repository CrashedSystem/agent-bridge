// Priority 3 Adapter: DeepSeek Harness (`dsh web`) via Termux glibc-runner (`grun`) + dns.mjs.
// Handles launch-token -> dsh-auth-* cookie exchange, /api/* unary RPC, /api/remote.mux WS,
// image attachments, model listing, session rename/delete/compact, and $events/result approvals.
import { spawn, spawnSync } from 'node:child_process';
import crypto from 'node:crypto';
import { EventEmitter } from 'node:events';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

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
    this.defaultCwd = process.env.AGENT_BRIDGE_CWD || process.env.HOME || '/';
    this._followed = new Map();
    this._approvals = new Map();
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
    };
  }

  _commandSpec() {
    if (process.env.AGENT_BRIDGE_DSH_CMD) {
      const parts = process.env.AGENT_BRIDGE_DSH_CMD.split(/\s+/).filter(Boolean);
      return { cmd: parts[0], args: parts.slice(1), useGrun: false };
    }
    const useGrun = hasCommand('grun');
    if (useGrun) {
      return {
        cmd: 'grun',
        args: ['dsh', 'web', '--host', '127.0.0.1', '--port', '0', '--no-open'],
        useGrun: true,
      };
    }
    return {
      cmd: 'dsh',
      args: ['web', '--host', '127.0.0.1', '--port', '0', '--no-open'],
      useGrun: false,
    };
  }

  async start({ cwd } = {}) {
    if (this.status === 'running' && this.child && !this.child.killed && this.cookieHeader) {
      return this.info();
    }
    if (cwd) this.defaultCwd = cwd;
    this.status = 'starting';
    this.error = null;

    const { cmd, args, useGrun } = this._commandSpec();
    const env = { ...process.env };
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

      // Best-effort DSH model discovery
      try {
        const mRes = await this._rpcCall('model/list', { _request: {} });
        const list = Array.isArray(mRes) ? mRes : mRes?.models || [];
        this.models = list.map((m) => ({
          id: m.id || m.name || String(m),
          name: m.label || m.name || m.id || String(m),
        }));
      } catch {}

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
    if (this.child) {
      const c = this.child;
      this.child = null;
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
      payload: { args: { request: { sessionId } } },
    });
  }

  _onMuxFrame(frame) {
    if (frame.type !== 'item' || !frame.value) return;
    let sessionId = null;
    for (const [sid, stid] of this._followed.entries()) {
      if (stid === frame.streamId) {
        sessionId = sid;
        break;
      }
    }
    if (!sessionId) return;

    const ev = frame.value;
    const kind = ev.type || ev.kind;
    if (kind === 'turn/start') {
      this.store.emitEvent(this.id, sessionId, 'turn.start', { turnId: ev.turnId || String(ev.seq || '') });
    } else if (kind === 'turn/end') {
      this.store.emitEvent(this.id, sessionId, 'turn.end', {
        status: ev.reason === 'aborted' ? 'cancelled' : ev.reason === 'error' ? 'error' : 'done',
        error: ev.error?.message || null,
        usage: ev.usage || null,
      });
    } else if (kind === 'chunk' || kind === 'text-chunks' || kind === 'reasoning-chunks') {
      const part = ev.part || ev;
      if (part.kind === 'reasoning' || kind === 'reasoning-chunks') {
        const text = part.delta || part.text || '';
        if (text) this.store.emitEvent(this.id, sessionId, 'thinking.delta', { text });
      } else if (part.kind === 'text' || kind === 'text-chunks' || part.delta || part.text) {
        const text = part.delta || part.text || '';
        if (text) this.store.emitEvent(this.id, sessionId, 'text.delta', { text });
      }
    } else if (kind === 'tool-call' || kind === 'tool/call') {
      this.store.emitEvent(this.id, sessionId, 'tool.call', {
        callId: ev.callId || ev.id || `dsh_tc_${Date.now()}`,
        name: ev.toolName || ev.name || 'tool',
        title: ev.title || ev.toolName || 'Tool',
        input: ev.input ? (typeof ev.input === 'string' ? ev.input : JSON.stringify(ev.input, null, 2)) : '',
        status: 'running',
      });
    } else if (kind === 'tool/result') {
      this.store.emitEvent(this.id, sessionId, 'tool.update', {
        callId: ev.callId || ev.id,
        output: typeof ev.output === 'string' ? ev.output : JSON.stringify(ev.output ?? ''),
        status: ev.ok === false ? 'error' : 'completed',
      });
    }
  }

  _onWaterfall(val) {
    const sessionId = val.sessionId || val.payload?.sessionId || 'default';
    const eventId = val.eventId;
    if (!eventId) return;
    const approvalId = `dsh_apr_${eventId}`;
    this._approvals.set(approvalId, { eventId, sessionId });
    this.store.emitEvent(this.id, sessionId, 'approval.request', {
      approvalId,
      toolName: val.payload?.toolName || val.name || 'dsh-tool',
      title: val.payload?.title || 'DSH Approval Required',
      command: val.payload?.command || val.payload?.message || JSON.stringify(val.payload || {}, null, 2),
      options: [
        { id: 'allow_once', label: 'Approve' },
        { id: 'allow_session', label: 'Approve Always' },
        { id: 'deny', label: 'Deny' },
      ],
    });
  }

  async createSession({ cwd, model } = {}) {
    await this.ensureRunning();
    const res = await this._rpcCall('session/create', { request: {} });
    const sessionId = res?.sessionId || res?.id || res?.session?.id || `dsh_${crypto.randomUUID()}`;
    const rec = this.store.upsertSession(this.id, sessionId, {
      cwd: cwd || this.defaultCwd,
      model: model || this.models[0]?.id || null,
      commands: [{ name: 'compact', description: 'Compact DSH conversation' }],
    });
    this._ensureFollow(sessionId);
    return this.store.summaryOf(rec);
  }

  async listSessions() {
    if (this.status === 'running' && this.cookieHeader) {
      try {
        const res = await this._rpcCall('session/list', { _request: {} });
        const rows = Array.isArray(res) ? res : res?.sessions || [];
        for (const row of rows) {
          const id = row?.id || row?.sessionId;
          if (!id || row.archived) continue;
          this.store.upsertSession(this.id, id, {
            title: row.title || 'DSH Session',
            updatedAt: row.updatedAt ? Date.parse(row.updatedAt) || Date.now() : Date.now(),
          });
        }
      } catch {}
    }
    return this.store.list(this.id);
  }

  async setModel(sessionId, model) {
    await this.ensureRunning();
    try {
      await this._rpcCall('session/setModel', { request: { sessionId, model } });
    } catch {}
    const rec = this.store.upsertSession(this.id, sessionId, { model });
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
    if (this.status === 'running' && this.cookieHeader) {
      try {
        await this._rpcCall('session/archive', { request: { sessionId } });
      } catch {}
    }
    this.store.delete(this.id, sessionId);
    return { deleted: true };
  }

  async forkSession(sessionId) {
    const orig = this.store.get(this.id, sessionId);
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
    await this._rpcCall('session/prompt', {
      request: { requestId: id, sessionId, mode: 'queue', content },
    });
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
    await this._rpcCall('$events/result', {
      clientId: this.clientId,
      eventId: entry.eventId,
      value: {
        approved: decision !== 'deny' && decision !== 'reject',
        remember: decision === 'allow_session',
      },
    });
    this.store.emitEvent(this.id, sessionId, 'approval.resolved', { approvalId, decision });
    return { ok: true };
  }
}

class RawWsClient extends EventEmitter {
  constructor(socket, head) {
    super();
    this.socket = socket;
    this._buf = Buffer.alloc(0);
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
    if (this.closed) return;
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
    this.socket.write(Buffer.concat([header, mask, masked]));
  }

  _onData(chunk) {
    this._buf = this._buf.length ? Buffer.concat([this._buf, chunk]) : chunk;
    while (this._buf.length >= 2) {
      const b0 = this._buf[0];
      const b1 = this._buf[1];
      const opcode = b0 & 0x0f;
      let len = b1 & 0x7f;
      let off = 2;
      if (len === 126) {
        if (this._buf.length < 4) return;
        len = this._buf.readUInt16BE(2);
        off = 4;
      } else if (len === 127) {
        if (this._buf.length < 10) return;
        len = Number(this._buf.readBigUInt64BE(2));
        off = 10;
      }
      if (this._buf.length < off + len) return;
      const payload = this._buf.subarray(off, off + len);
      this._buf = this._buf.subarray(off + len);
      if (opcode === 0x1) this.emit('message', payload.toString('utf8'));
      else if (opcode === 0x9) this._send(0xa, payload);
      else if (opcode === 0x8) this.close();
    }
  }

  _markClosed() {
    if (this.closed) return;
    this.closed = true;
    this.emit('close');
  }
}
