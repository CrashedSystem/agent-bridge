#!/usr/bin/env node
// Mock DSH web server (`dsh web`) implementing cookie login, /api/* RPC,
// /api/remote.mux WS with real wrapped session/follow frames, fragmented WS frames,
// models/catalog, session/selectModel, workspace/archiveSession, session/fork,
// and real $events waterfall approval/request + $events/result.
import crypto from 'node:crypto';
import http from 'node:http';
import { acceptWebSocket } from '../broker/ws.mjs';

const launchToken = crypto.randomBytes(16).toString('hex');
const cookieName = 'dsh-auth-mock';
const cookieVal = 'v1.mock.sig';
const sessions = new Map();
const archivedSessionIds = new Set();
const followStreams = new Map(); // sessionId -> { ws, streamId, assistantStream }
let eventsClient = null;
let pendingApproval = null;
let seqCounter = 10;
let forkCounter = 0;

function sendFragmentedJson(ws, obj, parts = 3) {
  const payload = Buffer.from(JSON.stringify(obj), 'utf8');
  const step = Math.max(1, Math.ceil(payload.length / parts));
  const chunks = [];
  for (let off = 0; off < payload.length; off += step) {
    chunks.push(payload.subarray(off, Math.min(off + step, payload.length)));
  }
  for (let i = 0; i < chunks.length; i++) {
    const fin = i === chunks.length - 1 ? 0x80 : 0x00;
    const opcode = i === 0 ? 0x1 : 0x0;
    const part = chunks[i];
    let hdr;
    if (part.length < 126) {
      hdr = Buffer.from([fin | opcode, part.length]);
    } else {
      hdr = Buffer.alloc(4);
      hdr[0] = fin | opcode;
      hdr[1] = 126;
      hdr.writeUInt16BE(part.length, 2);
    }
    ws.socket.write(Buffer.concat([hdr, part]));
    // Interleave a WS ping control frame between fragments to exercise RFC 6455 §5.4
    if (i === 0 && chunks.length > 1) {
      ws.socket.write(Buffer.from([0x89, 0x02, 0x68, 0x69]));
    }
  }
}

function rpcOk(res, value) {
  res.writeHead(200, { 'content-type': 'application/json' });
  res.end(JSON.stringify({ result: { ok: true, value } }));
}

function rpcErr(res, code, message) {
  res.writeHead(200, { 'content-type': 'application/json' });
  res.end(JSON.stringify({ result: { ok: false, error: { code, message } } }));
}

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

    if (ep === 'models/catalog' || ep === 'session/modelCatalog') {
      return rpcOk(res, {
        default: { provider: 'deepseek-official', model: 'deepseek-chat' },
        routableProviders: ['deepseek-official'],
        groups: [
          {
            id: 'deepseek-official',
            name: 'DeepSeek',
            models: [
              { id: 'deepseek-chat', name: 'DeepSeek Chat' },
              { id: 'deepseek-reasoner', name: 'DeepSeek Reasoner' },
            ],
          },
        ],
        failures: [],
      });
    }

    if (ep === 'session/selectModel') {
      const r = args.request || {};
      if (!r.sessionId || !r.provider || !r.model) {
        return rpcErr(res, 'gateway/arguments-invalid', 'sessionId, provider, and model are required');
      }
      const existing = sessions.get(r.sessionId);
      if (existing) existing.model = { provider: r.provider, model: r.model };
      return rpcOk(res, {
        selected: { provider: r.provider, model: r.model },
        defaultSave: { status: 'saved' },
      });
    }

    if (ep === 'session/create') {
      const id = `dsh_s_${crypto.randomBytes(4).toString('hex')}`;
      sessions.set(id, {
        sessionId: id,
        cwd: args.request?.cwd || '/tmp',
        projections: { values: { title: 'DSH Chat' } },
        updatedAt: Date.now(),
      });
      return rpcOk(res, { sessionId: id });
    }

    if (ep === 'session/fork') {
      const origId = args.request?.sessionId;
      if (!origId) return rpcErr(res, 'gateway/arguments-invalid', 'sessionId required');
      const id = `dsh_fork_${++forkCounter}`;
      sessions.set(id, {
        sessionId: id,
        cwd: sessions.get(origId)?.cwd || '/tmp',
        projections: { values: { title: 'Forked DSH Chat' } },
        updatedAt: Date.now(),
      });
      return rpcOk(res, { sessionId: id });
    }

    if (ep === 'workspace/archiveSession') {
      const r = args.request || {};
      if (!r.sessionId || r.stopActivity !== true) {
        return rpcErr(res, 'gateway/arguments-invalid', 'sessionId and stopActivity:true required');
      }
      archivedSessionIds.add(r.sessionId);
      sessions.delete(r.sessionId);
      return rpcOk(res, { archivedSessionIds: Array.from(archivedSessionIds) });
    }

    if (ep === 'session/rename') {
      const r = args.request || {};
      if (r.sessionId && sessions.has(r.sessionId)) {
        sessions.get(r.sessionId).projections.values.title = r.title;
      }
      return rpcOk(res, { title: r.title });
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
      return rpcOk(res, { items });
    }

    if (ep === 'session/projections') {
      return rpcOk(res, { asOfSeq: 4, values: { title: 'Existing DSH Chat' } });
    }

    if (ep === 'session/page') {
      const sid = args.request?.address?.sessionId || args.request?.sessionId;
      const records =
        sid === 'dsh_existing_1'
          ? [
              {
                event: {
                  seq: 1,
                  time: Date.now() - 46000,
                  type: 'user/message',
                  data: { id: 'du1', source: { kind: 'user' }, content: [{ type: 'text', text: 'Previous DSH question' }] },
                },
              },
              {
                event: {
                  seq: 2,
                  time: Date.now() - 45000,
                  type: 'assistant/message',
                  data: { message: { id: 'da1', role: 'assistant', content: [{ type: 'text', text: 'Previous DSH answer' }] } },
                },
              },
            ]
          : sid === 'dsh_ctx_replay'
            ? [
                {
                  event: {
                    seq: 1,
                    time: Date.now() - 10000,
                    type: 'user/message',
                    data: {
                      id: 'du_ctx',
                      source: { kind: 'user' },
                      content: [
                        { type: 'text', text: 'DSH visible question' },
                        { type: 'text', text: '<agent-bridge-system-context>\n## Android 백그라운드 기기 제어 규칙\n</agent-bridge-system-context>' },
                      ],
                    },
                  },
                },
                {
                  event: {
                    seq: 2,
                    time: Date.now() - 9000,
                    type: 'assistant/message',
                    data: { message: { id: 'da_ctx', role: 'assistant', content: [{ type: 'text', text: 'DSH clean reply' }] } },
                  },
                },
              ]
            : [];
      return rpcOk(res, { records, hasMore: false });
    }

    if (ep === 'session/prompt') {
      const sid = args.request.sessionId;
      const content = Array.isArray(args.request.content) ? args.request.content : [];
      const text = content[0]?.text || '';
      const joined = content.map((b) => b?.text || '').join('\n');
      rpcOk(res, { accepted: true });

      const sub = followStreams.get(sid);
      if (sub) {
        const turnStartSeq = ++seqCounter;
        sub.ws.sendJson({
          type: 'item',
          streamId: sub.streamId,
          value: { type: 'event', event: { seq: turnStartSeq, time: Date.now(), type: 'turn/start', data: { turn: 1 } } },
        });
        if (sub.assistantStream) {
          sub.ws.sendJson({
            type: 'item',
            streamId: sub.streamId,
            value: {
              type: 'assistant-stream',
              frame: { type: 'start', attemptId: 'att_1', revision: 1, turn: 1, step: 1, startedAfterSeq: turnStartSeq },
            },
          });
          sub.ws.sendJson({
            type: 'item',
            streamId: sub.streamId,
            value: {
              type: 'assistant-stream',
              frame: {
                type: 'chunk',
                attemptId: 'att_1',
                revision: 2,
                index: 0,
                time: Date.now(),
                chunk: { type: 'reasoning-delta', index: 0, text: 'DSH thinking...' },
              },
            },
          });
        }

        if (text.includes('NEED_APPROVAL') && eventsClient) {
          sub.ws.sendJson({
            type: 'item',
            streamId: sub.streamId,
            value: {
              type: 'event',
              event: {
                seq: ++seqCounter,
                time: Date.now(),
                type: 'tool/call',
                data: { turn: 1, step: 1, callId: 'dsh_tc_1', name: 'bash', arguments: '{"command":"echo hi"}' },
              },
            },
          });
          pendingApproval = { eventId: 'evt_apr_1', sid, text };
          eventsClient.ws.sendJson({
            type: 'item',
            streamId: eventsClient.streamId,
            value: {
              type: 'waterfall',
              event: 'approval/request',
              eventId: 'evt_apr_1',
              agentId: sid,
              request: {
                toolName: 'bash',
                callId: 'dsh_tc_1',
                reason: 'Run echo hi',
                displayReason: { en: 'Allow bash to run echo hi?' },
              },
            },
          });
          return;
        }

        const answer = text.includes('INSPECT_PHONE_WIRING')
          ? JSON.stringify({
              hasEnvPort: Boolean(process.env.AGENT_BRIDGE_PORT),
              hasEnvCli: Boolean(process.env.AGENT_BRIDGE_PHONE_CLI),
              contentBlockCount: content.length,
              hasPhoneRules: joined.includes('SafetyGate') && joined.includes('<agent-bridge-system-context>'),
              hasCliUsage: joined.includes('Termux shell CLI'),
            })
          : `DSH answer: ${text}`;
        if (sub.assistantStream) {
          // Deliver the live text-delta frame as multi-fragment RFC 6455 WS frames
          sendFragmentedJson(sub.ws, {
            type: 'item',
            streamId: sub.streamId,
            value: {
              type: 'assistant-stream',
              frame: {
                type: 'chunk',
                attemptId: 'att_1',
                revision: 3,
                index: 1,
                time: Date.now(),
                chunk: { type: 'text-delta', index: 1, text: answer },
              },
            },
          });
          sub.ws.sendJson({
            type: 'item',
            streamId: sub.streamId,
            value: {
              type: 'assistant-stream',
              frame: {
                type: 'end',
                attemptId: 'att_1',
                revision: 4,
                index: 2,
                outcome: { kind: 'committed', eventType: 'assistant/message', seq: seqCounter + 1 },
              },
            },
          });
        }
        sub.ws.sendJson({
          type: 'item',
          streamId: sub.streamId,
          value: {
            type: 'event',
            event: {
              seq: ++seqCounter,
              time: Date.now(),
              type: 'assistant/message',
              data: {
                turn: 1,
                step: 1,
                message: {
                  id: 'da_live',
                  role: 'assistant',
                  content: [
                    { type: 'reasoning', text: 'DSH thinking...' },
                    { type: 'text', text: answer },
                  ],
                },
                usage: { inputTokens: 15, outputTokens: 9, totalTokens: 24 },
              },
            },
          },
        });
        sub.ws.sendJson({
          type: 'item',
          streamId: sub.streamId,
          value: {
            type: 'event',
            event: {
              seq: ++seqCounter,
              time: Date.now(),
              type: 'todo/write',
              data: { todos: [{ content: 'Verify wrapped DSH frames', status: 'completed' }] },
            },
          },
        });
        sub.ws.sendJson({
          type: 'item',
          streamId: sub.streamId,
          value: {
            type: 'event',
            event: { seq: ++seqCounter, time: Date.now(), type: 'turn/end', data: { turn: 1, reason: { kind: 'completed' } } },
          },
        });
      }
      return;
    }

    if (ep === '$events/result') {
      const outcome = args.outcome;
      const validOutcome =
        outcome &&
        ((outcome.kind === 'result' && (outcome.value === 'allowed-once' || outcome.value === 'rejected')) ||
          outcome.kind === 'next');
      if (args.clientId !== 'mock_client_1' || !args.eventId || !validOutcome) {
        return rpcErr(res, 'gateway/arguments-invalid', 'invalid $events/result payload');
      }
      rpcOk(res, { accepted: true });

      if (pendingApproval && pendingApproval.eventId === args.eventId) {
        const p = pendingApproval;
        pendingApproval = null;
        const approved = outcome.kind === 'result' && outcome.value === 'allowed-once';
        const sub = followStreams.get(p.sid);
        if (sub) {
          sub.ws.sendJson({
            type: 'item',
            streamId: sub.streamId,
            value: {
              type: 'event',
              event: {
                seq: ++seqCounter,
                time: Date.now(),
                type: 'tool/result',
                data: {
                  turn: 1,
                  step: 1,
                  message: {
                    id: 'tm_1',
                    role: 'tool',
                    toolCallId: 'dsh_tc_1',
                    isError: !approved,
                    content: [{ type: 'text', text: approved ? 'hi\n' : 'rejected by user' }],
                  },
                },
              },
            },
          });
          const finalText = approved ? `DSH approved: ${p.text}` : `DSH rejected: ${p.text}`;
          if (sub.assistantStream) {
            sendFragmentedJson(sub.ws, {
              type: 'item',
              streamId: sub.streamId,
              value: {
                type: 'assistant-stream',
                frame: {
                  type: 'chunk',
                  attemptId: 'att_2',
                  revision: 5,
                  index: 0,
                  time: Date.now(),
                  chunk: { type: 'text-delta', index: 0, text: finalText },
                },
              },
            });
          }
          sub.ws.sendJson({
            type: 'item',
            streamId: sub.streamId,
            value: {
              type: 'event',
              event: {
                seq: ++seqCounter,
                time: Date.now(),
                type: 'assistant/message',
                data: {
                  turn: 1,
                  step: 2,
                  message: { id: 'da_apr', role: 'assistant', content: [{ type: 'text', text: finalText }] },
                },
              },
            },
          });
          sub.ws.sendJson({
            type: 'item',
            streamId: sub.streamId,
            value: {
              type: 'event',
              event: { seq: ++seqCounter, time: Date.now(), type: 'turn/end', data: { turn: 1, reason: { kind: 'completed' } } },
            },
          });
        }
      }
      return;
    }

    if (ep === 'session/cancel') {
      return rpcOk(res, { accepted: true });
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
      ws.sendJson({
        type: 'item',
        streamId: f.streamId,
        value: { type: 'ready', clientId: 'mock_client_1', host: { home: '/tmp' } },
      });
    } else if (f.type === 'open' && f.endpoint === 'session/follow') {
      const reqObj = f.payload?.args?.request || {};
      const sid = reqObj.address?.sessionId || reqObj.sessionId;
      if (sid) {
        followStreams.set(sid, { ws, streamId: f.streamId, assistantStream: reqObj.assistantStream === true });
        ws.sendJson({
          type: 'item',
          streamId: f.streamId,
          value: {
            type: 'snapshot',
            cursor: sid === 'dsh_existing_1' ? 2 : -1,
            header: { id: sid, version: 4, createdAt: Date.now(), isSeeded: false },
            records: [],
            hasMore: false,
            projections: { asOfSeq: -1, values: { title: sessions.get(sid)?.projections?.values?.title || 'DSH Chat' } },
            assistantStream: { revision: 0 },
          },
        });
      }
    }
  });
});

server.listen(0, '127.0.0.1', () => {
  const port = server.address().port;
  console.log(`dsh web: http://127.0.0.1:${port}/?token=${launchToken}`);
});
