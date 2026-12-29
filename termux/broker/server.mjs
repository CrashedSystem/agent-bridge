#!/usr/bin/env node
// agent-broker: single-token loopback HTTP + WebSocket bridge for Termux.
// Supports OpenCode ACP, Codex app-server, DSH web/mux, Custom ACP agents,
// workspace file explorer & @mention search, attachments, and in-app Termux terminal.
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { acceptWebSocket } from './ws.mjs';
import { SessionStore } from './store.mjs';
import { EngineManager } from './engine-manager.mjs';
import { AttachmentStore } from './attachments.mjs';
import { listDirectory, readWorkspaceFile, searchWorkspaceFiles } from './workspace.mjs';
import { runShellCommand } from './terminal.mjs';
import { FIXED_PHONE_TOOLS, PHONE_AGENT_PROMPT } from './phone-mcp.mjs';

export const VERSION = '0.5.0';
const DEFAULT_PORT = Number(process.env.AGENT_BRIDGE_PORT || 18791);
const DEFAULT_RUNDIR = process.env.AGENT_BRIDGE_RUNDIR || path.join(os.homedir(), '.agent-bridge');

function ensureDir(dir) {
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
}

function loadOrCreateToken(rundir) {
  ensureDir(rundir);
  const tokPath = path.join(rundir, 'token');
  try {
    const existing = fs.readFileSync(tokPath, 'utf8').trim();
    if (existing.length >= 32) return existing;
  } catch {}
  const token = crypto.randomBytes(32).toString('hex');
  const tmp = `${tokPath}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, token + '\n', { mode: 0o600 });
  fs.renameSync(tmp, tokPath);
  return token;
}

function saveState(rundir, state) {
  ensureDir(rundir);
  const p = path.join(rundir, 'broker.json');
  const tmp = `${p}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(state) + '\n', { mode: 0o600 });
  fs.renameSync(tmp, p);
}

function readState(rundir) {
  try {
    return JSON.parse(fs.readFileSync(path.join(rundir, 'broker.json'), 'utf8'));
  } catch {
    return null;
  }
}

function safeEqual(a, b) {
  const ba = Buffer.from(a || '', 'utf8');
  const bb = Buffer.from(b || '', 'utf8');
  return ba.length === bb.length && crypto.timingSafeEqual(ba, bb);
}

function isLoopbackHostHeader(hostHeader) {
  if (!hostHeader) return true;
  const h = hostHeader.trim().toLowerCase();
  return /^127\.0\.0\.1(:\d+)?$/.test(h) || /^localhost(:\d+)?$/.test(h) || /^\[::1\](:\d+)?$/.test(h);
}

async function readJsonBody(req, maxBytes = 22 * 1024 * 1024) {
  const chunks = [];
  let total = 0;
  for await (const chunk of req) {
    total += chunk.length;
    if (total > maxBytes) {
      throw Object.assign(new Error('request body too large'), { status: 413 });
    }
    chunks.push(chunk);
  }
  const text = Buffer.concat(chunks).toString('utf8').trim();
  if (!text) return {};
  try {
    return JSON.parse(text);
  } catch {
    throw Object.assign(new Error('invalid JSON body'), { status: 400 });
  }
}

function sendJson(res, status, data) {
  const body = Buffer.from(JSON.stringify(data), 'utf8');
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': body.length,
    'cache-control': 'no-store',
    'referrer-policy': 'no-referrer',
  });
  res.end(body);
}

export async function startBroker({
  host = '127.0.0.1',
  port = DEFAULT_PORT,
  rundir = DEFAULT_RUNDIR,
  token: explicitToken = null,
  persistState = true,
} = {}) {
  let token = explicitToken || loadOrCreateToken(rundir);
  let boundPort = port;
  const store = new SessionStore();
  const engines = new EngineManager(store, rundir);
  const attachments = new AttachmentStore(rundir);
  const wsClients = new Set();
  const phonePending = new Map(); // callId -> { resolve, timer, client }
  const startedAt = Date.now();
  const instanceId = crypto.randomUUID();

  const invokePhoneTool = (name, args) => {
    const activeClient = Array.from(wsClients)
      .reverse()
      .find((c) => !c.closed && !c.socket.destroyed);
    if (!activeClient) {
      return Promise.resolve({
        ok: false,
        error: 'client_disconnected',
        text: 'Android Agent Bridge 앱이 연결되어 있지 않아 백그라운드 기기 제어 도구를 실행할 수 없습니다.',
        handoffRequired: true,
      });
    }
    const callId = `ph_${crypto.randomUUID()}`;
    const timeoutMs = name === 'run' || name === 'collect' ? 120_000 : 60_000;
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        phonePending.delete(callId);
        resolve({
          ok: false,
          error: 'timeout',
          text: '기기 제어 응답 시간이 초과되었습니다. 자동 재시도하지 말고 screen()으로 상태를 확인하세요.',
        });
      }, timeoutMs);
      timer.unref?.();
      phonePending.set(callId, { resolve, timer, client: activeClient });
      activeClient.sendJson({ type: 'phone.invoke', callId, name, args: args || {} });
    });
  };

  const checkAuth = (req) => {
    const auth = req.headers.authorization || '';
    const m = auth.match(/^Bearer\s+(.+)$/i);
    if (!m) return false;
    return safeEqual(m[1].trim(), token);
  };

  store.on('event', (envelope) => {
    for (const c of wsClients) {
      if (c.closed) continue;
      if (c.subs.size === 0 || c.subs.has('*') || c.subs.has(`${envelope.engine}:${envelope.sessionId}`)) {
        c.sendJson({ type: 'event', event: envelope });
      }
    }
  });

  store.on('engine', (engineInfo) => {
    for (const c of wsClients) {
      if (c.closed) continue;
      c.sendJson({ type: 'engine.status', engine: engineInfo });
    }
  });

  const server = http.createServer(async (req, res) => {
    try {
      if (req.headers.origin !== undefined) {
        return sendJson(res, 403, { error: { code: 'forbidden-origin', message: 'Origin header not allowed' } });
      }
      if (!isLoopbackHostHeader(req.headers.host)) {
        return sendJson(res, 403, { error: { code: 'forbidden-host', message: 'Loopback Host required' } });
      }
      if (!checkAuth(req)) {
        return sendJson(res, 401, { error: { code: 'unauthorized', message: 'Valid Bearer token required' } });
      }

      const url = new URL(req.url, 'http://127.0.0.1');
      const pathname = url.pathname;
      const method = req.method || 'GET';

      if (method === 'GET' && pathname === '/v1/ping') {
        return sendJson(res, 200, {
          ok: true,
          version: VERSION,
          instanceId,
          pid: process.pid,
          startedAt,
          uptimeMs: Date.now() - startedAt,
          cwd: process.env.AGENT_BRIDGE_CWD || os.homedir(),
        });
      }

      if (method === 'POST' && pathname === '/v1/token/rotate') {
        token = crypto.randomBytes(32).toString('hex');
        engines.setBrokerAuth({ port: boundPort, token, rundir });
        if (persistState) {
          ensureDir(rundir);
          const tokPath = path.join(rundir, 'token');
          const tmp = `${tokPath}.${process.pid}.tmp`;
          fs.writeFileSync(tmp, token + '\n', { mode: 0o600 });
          fs.renameSync(tmp, tokPath);
        }
        return sendJson(res, 200, { ok: true, token });
      }

      // Workspace FS routes
      if (method === 'GET' && pathname === '/v1/fs/list') {
        const root = url.searchParams.get('root') || process.env.AGENT_BRIDGE_CWD || os.homedir();
        const rel = url.searchParams.get('path') || '.';
        return sendJson(res, 200, await listDirectory(root, rel));
      }
      if (method === 'GET' && pathname === '/v1/fs/read') {
        const root = url.searchParams.get('root') || process.env.AGENT_BRIDGE_CWD || os.homedir();
        const rel = url.searchParams.get('path') || '';
        return sendJson(res, 200, await readWorkspaceFile(root, rel));
      }
      if (method === 'GET' && pathname === '/v1/fs/search') {
        const root = url.searchParams.get('root') || process.env.AGENT_BRIDGE_CWD || os.homedir();
        const q = url.searchParams.get('q') || '';
        const limit = Number(url.searchParams.get('limit') || 40);
        return sendJson(res, 200, await searchWorkspaceFiles(root, q, limit));
      }

      // Attachments upload
      if (method === 'POST' && pathname === '/v1/attachments') {
        const body = await readJsonBody(req);
        const meta = await attachments.save(body);
        return sendJson(res, 201, { attachment: meta });
      }

      // In-app Termux shell command runner
      if (method === 'POST' && pathname === '/v1/terminal/exec') {
        const body = await readJsonBody(req);
        const result = await runShellCommand(body);
        return sendJson(res, 200, result);
      }

      // Android background virtual display AI tool bridge (Shizuku + VirtualDisplay)
      if (method === 'GET' && pathname === '/v1/phone/tools') {
        return sendJson(res, 200, {
          tools: FIXED_PHONE_TOOLS,
          systemPrompt: PHONE_AGENT_PROMPT,
          clientConnected: Array.from(wsClients).some((c) => !c.closed),
        });
      }
      if (method === 'POST' && pathname === '/v1/phone/invoke') {
        const body = await readJsonBody(req);
        const name = String(body.name || '').trim();
        if (!name) {
          return sendJson(res, 400, { error: { code: 'bad-request', message: 'tool name required' } });
        }
        const result = await invokePhoneTool(name, body.args || {});
        return sendJson(res, 200, result);
      }

      // Engines & Custom ACP
      if (method === 'GET' && pathname === '/v1/engines') {
        return sendJson(res, 200, { engines: engines.listEngines() });
      }
      if (method === 'POST' && pathname === '/v1/engines/custom-acp') {
        const body = await readJsonBody(req);
        const engine = engines.addCustomAcp(body);
        return sendJson(res, 201, { engine, engines: engines.listEngines() });
      }
      const delCustomMatch = pathname.match(/^\/v1\/engines\/custom-acp\/([a-z0-9_-]+)$/);
      if (delCustomMatch && method === 'DELETE') {
        const resDel = await engines.removeCustomAcp(delCustomMatch[1]);
        return sendJson(res, 200, { ...resDel, engines: engines.listEngines() });
      }

      const engMatch = pathname.match(/^\/v1\/engines\/([a-z0-9_-]+)\/(start|stop|restart|logs)$/);
      if (engMatch) {
        const [, engineId, action] = engMatch;
        if (action === 'logs' && method === 'GET') {
          const tail = Number(url.searchParams.get('tail') || 200);
          return sendJson(res, 200, { engine: engineId, lines: engines.getLogs(engineId, tail) });
        }
        if (method !== 'POST') {
          return sendJson(res, 405, { error: { code: 'method-not-allowed', message: 'POST required' } });
        }
        const body = await readJsonBody(req);
        const adapter = engines.get(engineId);
        if (action === 'start') return sendJson(res, 200, { engine: await adapter.start(body) });
        if (action === 'stop') return sendJson(res, 200, { engine: await adapter.stop() });
        if (action === 'restart') {
          await adapter.stop();
          return sendJson(res, 200, { engine: await adapter.start(body) });
        }
      }

      // Sessions
      if (method === 'GET' && pathname === '/v1/sessions') {
        const engineFilter = url.searchParams.get('engine');
        if (engineFilter) {
          return sendJson(res, 200, { sessions: await engines.get(engineFilter).listSessions() });
        }
        await Promise.all(
          Array.from(engines.adapters.values()).map((a) => a.listSessions().catch(() => {})),
        );
        return sendJson(res, 200, { sessions: store.list() });
      }

      if (method === 'POST' && pathname === '/v1/sessions') {
        const body = await readJsonBody(req);
        const engineId = body.engine || 'opencode';
        const session = await engines.get(engineId).createSession(body);
        return sendJson(res, 201, { session });
      }

      const sessMatch = pathname.match(
        /^\/v1\/sessions\/([a-z0-9_-]+)\/([^/]+)(?:\/(messages|prompt|cancel|approve|fork|compact|model|mode))?$/,
      );
      if (sessMatch) {
        const [, engineId, rawSid, sub] = sessMatch;
        const sessionId = decodeURIComponent(rawSid);
        const adapter = engines.get(engineId);

        if (!sub && method === 'GET') {
          const rec = store.get(engineId, sessionId);
          if (!rec) return sendJson(res, 404, { error: { code: 'not-found', message: 'session not found' } });
          return sendJson(res, 200, store.snapshotOf(rec));
        }
        if (!sub && method === 'PATCH') {
          const body = await readJsonBody(req);
          if (!body.title || !String(body.title).trim()) {
            return sendJson(res, 400, { error: { code: 'bad-request', message: 'title is required' } });
          }
          const session = await adapter.renameSession(sessionId, String(body.title).trim());
          return sendJson(res, 200, { session });
        }
        if (!sub && method === 'DELETE') {
          return sendJson(res, 200, await adapter.deleteSession(sessionId));
        }
        if (sub === 'messages' && method === 'GET') {
          const force = url.searchParams.get('refresh') === '1' || url.searchParams.get('force') === '1';
          if (typeof adapter.loadSession === 'function') {
            await adapter.loadSession(sessionId, { force }).catch(() => {});
          }
          const rec = store.upsertSession(engineId, sessionId);
          return sendJson(res, 200, store.snapshotOf(rec));
        }
        if (sub === 'prompt' && method === 'POST') {
          const body = await readJsonBody(req);
          const attachmentIds = Array.isArray(body.attachmentIds) ? body.attachmentIds : [];
          const resolvedAttachments = await attachments.resolveMany(attachmentIds);
          if ((!body.text || !String(body.text).trim()) && resolvedAttachments.length === 0) {
            return sendJson(res, 400, { error: { code: 'bad-request', message: 'text or attachment required' } });
          }
          return sendJson(res, 200, await adapter.prompt(sessionId, { ...body, resolvedAttachments }));
        }
        if (sub === 'cancel' && method === 'POST') {
          return sendJson(res, 200, await adapter.cancel(sessionId));
        }
        if (sub === 'approve' && method === 'POST') {
          const body = await readJsonBody(req);
          return sendJson(res, 200, await adapter.approve(sessionId, body));
        }
        if (sub === 'fork' && method === 'POST') {
          return sendJson(res, 201, { session: await adapter.forkSession(sessionId) });
        }
        if (sub === 'compact' && method === 'POST') {
          return sendJson(res, 200, await adapter.compactSession(sessionId));
        }
        if (sub === 'model' && method === 'POST') {
          const body = await readJsonBody(req);
          if (!body.model) return sendJson(res, 400, { error: { code: 'bad-request', message: 'model required' } });
          return sendJson(res, 200, { session: await adapter.setModel(sessionId, String(body.model)) });
        }
        if (sub === 'mode' && method === 'POST') {
          const body = await readJsonBody(req);
          if (typeof adapter.setMode === 'function') {
            return sendJson(res, 200, { session: await adapter.setMode(sessionId, String(body.mode || 'auto')) });
          }
          const rec = store.upsertSession(engineId, sessionId, { mode: String(body.mode || 'auto') });
          return sendJson(res, 200, { session: store.summaryOf(rec) });
        }
      }

      return sendJson(res, 404, { error: { code: 'not-found', message: `unknown route: ${pathname}` } });
    } catch (err) {
      const status = err.status || 500;
      if (!res.headersSent) {
        sendJson(res, status, { error: { code: err.code || 'internal', message: err.message } });
      }
    }
  });

  server.on('upgrade', (req, socket, head) => {
    const reject = (statusLine) => socket.end(`HTTP/1.1 ${statusLine}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
    if (req.headers.origin !== undefined) return reject('403 Forbidden');
    if (!isLoopbackHostHeader(req.headers.host)) return reject('403 Forbidden');
    if (!checkAuth(req)) return reject('401 Unauthorized');

    let url;
    try {
      url = new URL(req.url, 'http://127.0.0.1');
    } catch {
      return reject('400 Bad Request');
    }
    if (url.pathname !== '/v1/stream') return reject('404 Not Found');

    const client = acceptWebSocket(req, socket, head);
    if (!client) return;
    client.subs = new Set(['*']);
    wsClients.add(client);

    client.sendJson({
      type: 'ready',
      version: VERSION,
      instanceId,
      engines: engines.listEngines(),
    });

    client.on('message', (text) => {
      let msg;
      try {
        msg = JSON.parse(text);
      } catch {
        return;
      }
      if (msg.type === 'ping') {
        client.sendJson({ type: 'pong', ts: Date.now() });
      } else if (msg.type === 'subscribe') {
        const key = msg.engine && msg.sessionId ? `${msg.engine}:${msg.sessionId}` : '*';
        if (msg.exclusive) client.subs.clear();
        client.subs.add(key);
        if (msg.engine && msg.sessionId && typeof msg.afterSeq === 'number') {
          const missed = store.replayAfter(msg.engine, msg.sessionId, msg.afterSeq);
          for (const ev of missed) {
            client.sendJson({ type: 'event', event: ev });
          }
        }
      } else if (msg.type === 'phone.result' && msg.callId) {
        const entry = phonePending.get(msg.callId);
        if (entry) {
          phonePending.delete(msg.callId);
          clearTimeout(entry.timer);
          entry.resolve(msg.result || { ok: false, text: 'Empty phone tool result' });
        }
      }
    });

    client.on('close', () => {
      wsClients.delete(client);
      for (const [cid, entry] of phonePending.entries()) {
        if (entry.client === client) {
          phonePending.delete(cid);
          clearTimeout(entry.timer);
          entry.resolve({
            ok: false,
            error: 'client_disconnected',
            text: 'Android 앱 연결이 끊겼습니다. 자동 재시도하지 말고 연결 복구 후 screen()으로 상태를 확인하세요.',
            handoffRequired: true,
          });
        }
      }
    });
  });

  const bind = (p) =>
    new Promise((resolve, reject) => {
      const onErr = (err) => {
        server.off('listening', onOk);
        reject(err);
      };
      const onOk = () => {
        server.off('error', onErr);
        resolve(server.address().port);
      };
      server.once('error', onErr);
      server.once('listening', onOk);
      server.listen(p, host);
    });

  let actualPort;
  try {
    actualPort = await bind(port);
  } catch (err) {
    if (port !== 0 && err.code === 'EADDRINUSE') {
      actualPort = await bind(0);
    } else {
      throw err;
    }
  }
  boundPort = actualPort;
  engines.setBrokerAuth({ port: actualPort, token, rundir });

  if (persistState) {
    saveState(rundir, {
      v: 1,
      host: '127.0.0.1',
      port: actualPort,
      pid: process.pid,
      instanceId,
      startedAt,
      version: VERSION,
    });
  }

  const close = async () => {
    for (const c of wsClients) c.close(1001, 'shutdown');
    wsClients.clear();
    await engines.stopAll();
    const closed = new Promise((resolve) => server.close(() => resolve()));
    server.closeAllConnections?.();
    await closed;
    if (persistState) {
      try {
        const cur = readState(rundir);
        if (cur && cur.pid === process.pid) {
          fs.unlinkSync(path.join(rundir, 'broker.json'));
        }
      } catch {}
    }
  };

  return {
    host: '127.0.0.1',
    port: actualPort,
    get token() {
      return token;
    },
    instanceId,
    server,
    store,
    engines,
    close,
  };
}

async function pingLive(state, token) {
  if (!state?.port || !token) return false;
  return new Promise((resolve) => {
    const req = http.request(
      {
        hostname: '127.0.0.1',
        port: state.port,
        path: '/v1/ping',
        method: 'GET',
        headers: { Authorization: `Bearer ${token}` },
        timeout: 1500,
      },
      (res) => {
        res.resume();
        resolve(res.statusCode === 200);
      },
    );
    req.on('timeout', () => {
      req.destroy();
      resolve(false);
    });
    req.on('error', () => resolve(false));
    req.end();
  });
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const cmd = process.argv[2] || 'start';
  const rundir = DEFAULT_RUNDIR;

  if (cmd === 'token') {
    const token = loadOrCreateToken(rundir);
    const state = readState(rundir);
    process.stdout.write(
      JSON.stringify({
        v: 1,
        host: '127.0.0.1',
        port: state?.port || DEFAULT_PORT,
        token,
        ts: Math.floor(Date.now() / 1000),
      }) + '\n',
    );
    process.exit(0);
  }

  if (cmd === 'status') {
    const state = readState(rundir);
    const token = loadOrCreateToken(rundir);
    const reachable = await pingLive(state, token);
    process.stdout.write(JSON.stringify({ reachable, ...(state || {}) }) + '\n');
    process.exit(reachable ? 0 : 1);
  }

  if (cmd === 'stop') {
    const state = readState(rundir);
    if (state?.pid) {
      try {
        process.kill(state.pid, 'SIGTERM');
      } catch {}
    }
    process.exit(0);
  }

  if (cmd === 'start') {
    const existing = readState(rundir);
    const tok = loadOrCreateToken(rundir);
    if (existing && (await pingLive(existing, tok))) {
      console.log(`agent-broker already running on 127.0.0.1:${existing.port} (pid ${existing.pid})`);
      process.exit(0);
    }

    const broker = await startBroker({ rundir });
    console.log(`agent-broker v${VERSION} listening on http://127.0.0.1:${broker.port} (pid ${process.pid})`);

    const shutdown = async () => {
      await broker.close();
      process.exit(0);
    };
    process.on('SIGTERM', shutdown);
    process.on('SIGINT', shutdown);
  }
}
