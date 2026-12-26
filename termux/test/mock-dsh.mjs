#!/usr/bin/env node
// Mock DSH web server (`dsh web`) implementing cookie login, /api/* RPC, and /api/remote.mux WS.
import crypto from 'node:crypto';
import http from 'node:http';
import { acceptWebSocket } from '../broker/ws.mjs';

const launchToken = crypto.randomBytes(16).toString('hex');
const cookieName = 'dsh-auth-mock';
const cookieVal = 'v1.mock.sig';
const sessions = new Map();
const followStreams = new Map(); // sessionId -> { ws, streamId }
let eventsClient = null;

const server = http.createServer(async (req, res) => {
  const u = new URL(req.url, 'http://127.0.0.1');
  if (req.method === 'GET' && u.pathname === '/' && u.searchParams.get('token') === launchToken) {
    res.writeHead(303, {
      location: './',
      'set-cookie': `${cookieName}=${cookieVal}; Path=/; HttpOnly; SameSite=Strict`,
    });
    res.end();
    return;
  }

  const cookie = req.headers.cookie || '';
  if (!cookie.includes(`${cookieName}=${cookieVal}`)) {
    res.writeHead(401);
    res.end('unauthorized');
    return;
  }

  if (req.method === 'POST' && u.pathname.startsWith('/api/')) {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    const ep = u.pathname.slice(5);
    const args = body.payload?.args || {};

    if (ep === 'session/create') {
      const id = `dsh_s_${sessions.size + 1}`;
      sessions.set(id, { sessionId: id, projections: { values: { title: 'DSH Chat' } }, updatedAt: Date.now() });
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ result: { ok: true, value: { sessionId: id } } }));
      return;
    }
    if (ep === 'session/list') {
      const items = [
        {
          sessionId: 'dsh_existing_1',
          cwd: '/tmp',
          updatedAt: Date.now() - 45000,
          projections: { kind: 'sequenced', asOfSeq: 4, values: { title: 'Existing DSH Chat' } },
        },
        ...Array.from(sessions.values()),
      ];
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ result: { ok: true, value: { items } } }));
      return;
    }
    if (ep === 'session/projections') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ result: { ok: true, value: { asOfSeq: 4, values: { title: 'Existing DSH Chat' } } } }));
      return;
    }
    if (ep === 'session/page') {
      const sid = args.request?.address?.sessionId || args.request?.sessionId;
      const records =
        sid === 'dsh_existing_1'
          ? [
              { event: { seq: 1, time: Date.now() - 46000, type: 'user/message', data: { id: 'du1', content: [{ type: 'text', text: 'Previous DSH question' }] } } },
              { event: { seq: 2, time: Date.now() - 45000, type: 'assistant/message', data: { message: { id: 'da1', content: [{ type: 'text', text: 'Previous DSH answer' }] } } } },
            ]
          : [];
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ result: { ok: true, value: { records, hasMore: false } } }));
      return;
    }
    if (ep === 'session/prompt') {
      const sid = args.request.sessionId;
      const text = args.request.content?.[0]?.text || '';
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ result: { ok: true, value: { accepted: true } } }));

      const sub = followStreams.get(sid);
      if (sub) {
        sub.ws.sendJson({ type: 'item', streamId: sub.streamId, value: { type: 'turn/start', turnId: 'dsh_t1' } });
        sub.ws.sendJson({ type: 'item', streamId: sub.streamId, value: { type: 'chunk', part: { kind: 'reasoning', delta: 'DSH thinking...' } } });
        sub.ws.sendJson({ type: 'item', streamId: sub.streamId, value: { type: 'chunk', part: { kind: 'text', delta: `DSH answer: ${text}` } } });
        sub.ws.sendJson({ type: 'item', streamId: sub.streamId, value: { type: 'turn/end', reason: 'stop' } });
      }
      return;
    }
    if (ep === 'session/cancel' || ep === '$events/result') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ result: { ok: true, value: { accepted: true } } }));
      return;
    }
  }

  res.writeHead(200);
  res.end('ok');
});

server.on('upgrade', (req, socket, head) => {
  const cookie = req.headers.cookie || '';
  if (!cookie.includes(`${cookieName}=${cookieVal}`)) {
    socket.end('HTTP/1.1 401 Unauthorized\r\n\r\n');
    return;
  }
  const ws = acceptWebSocket(req, socket, head);
  ws.on('message', (txt) => {
    const f = JSON.parse(txt);
    if (f.type === 'open' && f.endpoint === '$events') {
      eventsClient = { ws, streamId: f.streamId };
      ws.sendJson({ type: 'item', streamId: f.streamId, value: { type: 'ready', clientId: 'mock_client_1', host: { home: '/tmp' } } });
    } else if (f.type === 'open' && f.endpoint === 'session/follow') {
      const sid = f.payload?.args?.request?.sessionId;
      if (sid) followStreams.set(sid, { ws, streamId: f.streamId });
    }
  });
});

server.listen(0, '127.0.0.1', () => {
  const port = server.address().port;
  console.log(`dsh web: http://127.0.0.1:${port}/?token=${launchToken}`);
});
