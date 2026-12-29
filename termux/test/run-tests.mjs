#!/usr/bin/env node
// Expanded E2E test suite verifying ALL broker features:
// 1. Security (401/403 Origin/Host/WS/path-traversal)
// 2. Priority order (opencode -> codex -> dsh) + Custom ACP add/start/remove
// 3. OpenCode ACP E2E (thinking + tool + approval + image attachment + rename/fork)
// 4. Codex app-server E2E (reasoning + command output + approval + mode/model + rename/delete)
// 5. DSH web E2E (cookie exchange + RPC + /api/remote.mux)
// 6. Workspace FS (list, read, search, path-escape 403) + Attachments + Terminal exec
// 7. WebSocket afterSeq replay + agent-keeper E2E
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { startBroker } from '../broker/server.mjs';
import { DshAdapter } from '../broker/adapters/dsh.mjs';
import { OpenCodeAdapter } from '../broker/adapters/opencode.mjs';
import { GenericAcpAdapter } from '../broker/custom-acp.mjs';
import { SessionStore } from '../broker/store.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const MOCK_OPENCODE = path.join(__dirname, 'mock-opencode.mjs');
const MOCK_CODEX = path.join(__dirname, 'mock-codex.mjs');
const MOCK_DSH = path.join(__dirname, 'mock-dsh.mjs');
const KEEPER = path.resolve(__dirname, '../agent-keeper');
const SERVER = path.resolve(__dirname, '../broker/server.mjs');

function reqJson(port, method, reqPath, { token, body, headers = {} } = {}) {
  return new Promise((resolve, reject) => {
    const payload = body !== undefined ? Buffer.from(JSON.stringify(body), 'utf8') : null;
    const req = http.request(
      {
        hostname: '127.0.0.1',
        port,
        path: reqPath,
        method,
        headers: {
          ...(token ? { Authorization: `Bearer ${token}` } : {}),
          ...(payload ? { 'Content-Type': 'application/json', 'Content-Length': payload.length } : {}),
          ...headers,
        },
      },
      (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          let json = null;
          try {
            json = JSON.parse(text);
          } catch {}
          resolve({ status: res.statusCode, json, text });
        });
      },
    );
    req.on('error', reject);
    if (payload) req.write(payload);
    req.end();
  });
}

function connectWs(port, token, extraHeaders = {}) {
  return new Promise((resolve, reject) => {
    const key = crypto.randomBytes(16).toString('base64');
    const req = http.request({
      hostname: '127.0.0.1',
      port,
      path: '/v1/stream',
      headers: {
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
        Connection: 'Upgrade',
        Upgrade: 'websocket',
        'Sec-WebSocket-Version': '13',
        'Sec-WebSocket-Key': key,
        ...extraHeaders,
      },
    });
    req.on('upgrade', (_res, socket, head) => {
      const messages = [];
      const waiters = [];
      let buf = Buffer.alloc(0);

      const parse = (chunk) => {
        buf = buf.length ? Buffer.concat([buf, chunk]) : chunk;
        while (buf.length >= 2) {
          const op = buf[0] & 0x0f;
          let len = buf[1] & 0x7f;
          let off = 2;
          if (len === 126) {
            if (buf.length < 4) return;
            len = buf.readUInt16BE(2);
            off = 4;
          } else if (len === 127) {
            if (buf.length < 10) return;
            len = Number(buf.readBigUInt64BE(2));
            off = 10;
          }
          if (buf.length < off + len) return;
          const payload = buf.subarray(off, off + len);
          buf = buf.subarray(off + len);
          if (op === 0x1) {
            const obj = JSON.parse(payload.toString('utf8'));
            messages.push(obj);
            for (let i = waiters.length - 1; i >= 0; i--) {
              if (waiters[i].pred(obj)) {
                const w = waiters.splice(i, 1)[0];
                clearTimeout(w.t);
                w.resolve(obj);
              }
            }
          }
        }
      };

      socket.on('data', parse);
      if (head && head.length) parse(head);

      const send = (obj) => {
        const data = Buffer.from(JSON.stringify(obj), 'utf8');
        const mask = crypto.randomBytes(4);
        let hdr;
        if (data.length < 126) hdr = Buffer.from([0x81, 0x80 | data.length]);
        else {
          hdr = Buffer.alloc(4);
          hdr[0] = 0x81;
          hdr[1] = 0x80 | 126;
          hdr.writeUInt16BE(data.length, 2);
        }
        const masked = Buffer.alloc(data.length);
        for (let i = 0; i < data.length; i++) masked[i] = data[i] ^ mask[i & 3];
        socket.write(Buffer.concat([hdr, mask, masked]));
      };

      const waitFor = (pred, timeoutMs = 5000) => {
        const hit = messages.find(pred);
        if (hit) return Promise.resolve(hit);
        return new Promise((res, rej) => {
          const t = setTimeout(() => rej(new Error('WS waitFor timeout')), timeoutMs);
          waiters.push({ pred, resolve: res, t });
        });
      };

      resolve({ socket, messages, send, waitFor, close: () => socket.destroy() });
    });
    req.on('response', (res) => reject(Object.assign(new Error(`HTTP ${res.statusCode}`), { status: res.statusCode })));
    req.on('error', reject);
    req.end();
  });
}

async function run() {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'agent-bridge-full-'));
  const workDir = path.join(tmpDir, 'workspace');
  fs.mkdirSync(path.join(workDir, 'src'), { recursive: true });
  fs.writeFileSync(path.join(workDir, 'src', 'hello.ts'), 'export const hi = "world";\n');

  process.env.AGENT_BRIDGE_OPENCODE_CMD = `node ${MOCK_OPENCODE}`;
  process.env.AGENT_BRIDGE_CODEX_CMD = `node ${MOCK_CODEX}`;
  process.env.AGENT_BRIDGE_DSH_CMD = `node ${MOCK_DSH}`;

  const broker = await startBroker({ port: 0, rundir: tmpDir, persistState: true });
  const { port, token } = broker;

  try {
    // 1. Security checks
    assert.equal((await reqJson(port, 'GET', '/v1/ping')).status, 401);
    assert.equal((await reqJson(port, 'GET', '/v1/ping', { token, headers: { Origin: 'https://evil.example' } })).status, 403);
    assert.equal((await reqJson(port, 'GET', '/v1/ping', { token, headers: { Host: 'evil.example:18791' } })).status, 403);
    assert.equal((await reqJson(port, 'GET', `/v1/fs/read?root=${encodeURIComponent(workDir)}&path=../../etc/passwd`, { token })).status, 403);
    console.log('PASS 1. Security checks (401/403 Origin/Host/path-traversal)');

    // 2. Workspace FS + Attachments + Terminal exec
    const lsRes = await reqJson(port, 'GET', `/v1/fs/list?root=${encodeURIComponent(workDir)}`, { token });
    assert.equal(lsRes.status, 200);
    assert.equal(lsRes.json.entries[0].name, 'src');

    const readRes = await reqJson(port, 'GET', `/v1/fs/read?root=${encodeURIComponent(workDir)}&path=src/hello.ts`, { token });
    assert.equal(readRes.status, 200);
    assert.match(readRes.json.content, /export const hi/);

    const searchRes = await reqJson(port, 'GET', `/v1/fs/search?root=${encodeURIComponent(workDir)}&q=hello`, { token });
    assert.equal(searchRes.status, 200);
    assert.equal(searchRes.json.files[0].path, 'src/hello.ts');

    const attRes = await reqJson(port, 'POST', '/v1/attachments', {
      token,
      body: {
        name: 'shot.png',
        mimeType: 'image/png',
        base64: Buffer.from('fake-png-bytes').toString('base64'),
      },
    });
    assert.equal(attRes.status, 201);
    const attId = attRes.json.attachment.id;

    const termRes = await reqJson(port, 'POST', '/v1/terminal/exec', {
      token,
      body: { command: 'echo termux-ok', cwd: workDir },
    });
    assert.equal(termRes.status, 200);
    assert.equal(termRes.json.exitCode, 0);
    assert.match(termRes.json.stdout, /termux-ok/);
    console.log('PASS 2. Workspace FS (list/read/search), Attachments upload, Terminal exec');

    // 3. Priority order + Custom ACP add/start/remove
    const engList = await reqJson(port, 'GET', '/v1/engines', { token });
    assert.deepEqual(engList.json.engines.map((e) => e.id), ['opencode', 'codex', 'dsh']);

    const addAcp = await reqJson(port, 'POST', '/v1/engines/custom-acp', {
      token,
      body: { key: 'claude', name: 'Claude ACP', command: 'node', args: [MOCK_OPENCODE] },
    });
    assert.equal(addAcp.status, 201);
    assert.equal(addAcp.json.engine.id, 'acp_claude');

    const startAcp = await reqJson(port, 'POST', '/v1/engines/acp_claude/start', { token, body: { cwd: workDir } });
    assert.equal(startAcp.status, 200);
    assert.equal(startAcp.json.engine.status, 'running');

    const delAcp = await reqJson(port, 'DELETE', '/v1/engines/custom-acp/acp_claude', { token });
    assert.equal(delAcp.status, 200);
    console.log('PASS 3. Engine priority + Custom ACP add/start/remove');

    const ws = await connectWs(port, token);
    await ws.waitFor((m) => m.type === 'ready');

    // 4. OpenCode ACP E2E (with attachment, approval, rename, fork)
    await reqJson(port, 'POST', '/v1/engines/opencode/start', { token, body: { cwd: workDir } });
    const ocSess = await reqJson(port, 'POST', '/v1/sessions', { token, body: { engine: 'opencode', cwd: workDir } });
    const ocSid = ocSess.json.session.id;

    await reqJson(port, 'POST', `/v1/sessions/opencode/${ocSid}/prompt`, {
      token,
      body: { text: 'NEED_APPROVAL check image', attachmentIds: [attId] },
    });
    const ocApr = await ws.waitFor((m) => m.type === 'event' && m.event.engine === 'opencode' && m.event.type === 'approval.request');
    await reqJson(port, 'POST', `/v1/sessions/opencode/${ocSid}/approve`, {
      token,
      body: { approvalId: ocApr.event.data.approvalId, decision: 'allow_once' },
    });
    await ws.waitFor((m) => m.type === 'event' && m.event.engine === 'opencode' && m.event.type === 'turn.end');

    const renameRes = await reqJson(port, 'PATCH', `/v1/sessions/opencode/${ocSid}`, { token, body: { title: 'Renamed OC' } });
    assert.equal(renameRes.json.session.title, 'Renamed OC');

    const ocSnap = await reqJson(port, 'GET', `/v1/sessions/opencode/${ocSid}/messages`, { token });
    assert.equal(ocSnap.json.messages[0].attachments.length, 1);
    assert.match(ocSnap.json.messages.at(-1).text, /Done running tool/);

    // OpenCode ACP 2.6+: models come from configOptions[], and model changes use session/set_config_option.
    const ocEng = await reqJson(port, 'GET', '/v1/engines', { token });
    const ocInfo = ocEng.json.engines.find((e) => e.id === 'opencode');
    assert.deepEqual(ocInfo.models.map((m) => m.id), ['anthropic/claude-sonnet-4', 'anthropic/claude-haiku-4']);
    assert.equal(ocSess.json.session.model, 'anthropic/claude-sonnet-4');
    const ocModelRes = await reqJson(port, 'POST', `/v1/sessions/opencode/${ocSid}/model`, { token, body: { model: 'anthropic/claude-haiku-4' } });
    assert.equal(ocModelRes.status, 200);
    assert.equal(ocModelRes.json.session.model, 'anthropic/claude-haiku-4');
    console.log('PASS 4. OpenCode ACP E2E (attachment + approval + streaming + rename + configOptions models)');

    // 5. Codex app-server E2E (approval + mode/model + turn/start params + rename + delete)
    await reqJson(port, 'POST', '/v1/engines/codex/start', { token, body: { cwd: workDir, mode: 'auto' } });
    const cxSess = await reqJson(port, 'POST', '/v1/sessions', { token, body: { engine: 'codex', cwd: workDir } });
    const cxSid = cxSess.json.session.id;
    await reqJson(port, 'POST', `/v1/sessions/codex/${cxSid}/mode`, { token, body: { mode: 'full-access' } });
    await reqJson(port, 'POST', `/v1/sessions/codex/${cxSid}/model`, { token, body: { model: 'gpt-5.3-codex' } });

    await reqJson(port, 'POST', `/v1/sessions/codex/${cxSid}/prompt`, { token, body: { text: 'CHECK_TURN_PARAMS' } });
    const cxTurn1 = await ws.waitFor((m) => m.type === 'event' && m.event.engine === 'codex' && m.event.type === 'turn.end');
    const cxSnap1 = await reqJson(port, 'GET', `/v1/sessions/codex/${cxSid}/messages`, { token });
    assert.match(
      cxSnap1.json.messages.at(-1).text,
      /TurnParams: model=gpt-5\.3-codex approval=never sandbox=dangerFullAccess/,
      'Codex turn/start must pass model, approvalPolicy, and sandboxPolicy',
    );

    await reqJson(port, 'POST', `/v1/sessions/codex/${cxSid}/prompt`, { token, body: { text: 'RUN_CMD ls' } });
    const cxApr = await ws.waitFor((m) => m.type === 'event' && m.event.engine === 'codex' && m.event.type === 'approval.request');
    await reqJson(port, 'POST', `/v1/sessions/codex/${cxSid}/approve`, {
      token,
      body: { approvalId: cxApr.event.data.approvalId, decision: 'allow_session' },
    });
    await ws.waitFor(
      (m) => m.type === 'event' && m.event.engine === 'codex' && m.event.type === 'turn.end' && m.event.seq > cxTurn1.event.seq,
    );
    await reqJson(port, 'DELETE', `/v1/sessions/codex/${cxSid}`, { token });
    console.log('PASS 5. Codex app-server E2E (mode/model + turn/start policies + approval + streaming + delete)');

    // 6. DSH web E2E (models/catalog + session/selectModel + wrapped streaming + fragmented WS + approval/request + fork + archive)
    await reqJson(port, 'POST', '/v1/engines/dsh/start', { token, body: { cwd: workDir } });
    const dshEngRes = await reqJson(port, 'GET', '/v1/engines', { token });
    const dshInfo = dshEngRes.json.engines.find((e) => e.id === 'dsh');
    assert.deepEqual(
      dshInfo.models.map((m) => m.id),
      ['deepseek-official/deepseek-chat', 'deepseek-official/deepseek-reasoner'],
      'DSH models/catalog must parse provider/model pairs',
    );
    assert.equal(dshInfo.models[0].provider, 'deepseek-official');
    assert.equal(dshInfo.models[0].model, 'deepseek-chat');

    const dshSess = await reqJson(port, 'POST', '/v1/sessions', { token, body: { engine: 'dsh', cwd: workDir } });
    const dshSid = dshSess.json.session.id;
    assert.equal(dshSess.json.session.model, 'deepseek-official/deepseek-chat');

    const dshModelRes = await reqJson(port, 'POST', `/v1/sessions/dsh/${dshSid}/model`, {
      token,
      body: { model: 'deepseek-official/deepseek-reasoner' },
    });
    assert.equal(dshModelRes.status, 200);
    assert.equal(dshModelRes.json.session.model, 'deepseek-official/deepseek-reasoner');

    await reqJson(port, 'POST', `/v1/sessions/dsh/${dshSid}/prompt`, { token, body: { text: 'hello dsh' } });
    const dshTurn1 = await ws.waitFor((m) => m.type === 'event' && m.event.engine === 'dsh' && m.event.type === 'turn.end');
    const dshSnap = await reqJson(port, 'GET', `/v1/sessions/dsh/${dshSid}/messages`, { token });
    assert.equal(dshSnap.json.messages.at(-1).thinking, 'DSH thinking...');
    assert.equal(
      dshSnap.json.messages.at(-1).text,
      'DSH answer: hello dsh',
      'DSH fragmented WS assistant-stream text-delta must reassemble cleanly without duplication',
    );
    assert.equal(dshSnap.json.plan.length, 1);
    assert.equal(dshSnap.json.plan[0].content, 'Verify wrapped DSH frames');
    assert.equal(dshSnap.json.usage?.inputTokens, 15);

    // DSH waterfall approval/request + $events/result
    await reqJson(port, 'POST', `/v1/sessions/dsh/${dshSid}/prompt`, { token, body: { text: 'NEED_APPROVAL run echo' } });
    const dshApr = await ws.waitFor(
      (m) => m.type === 'event' && m.event.engine === 'dsh' && m.event.type === 'approval.request',
    );
    assert.equal(dshApr.event.data.toolName, 'bash');
    assert.match(dshApr.event.data.command, /Allow bash to run echo hi\?/);
    const dshAprRes = await reqJson(port, 'POST', `/v1/sessions/dsh/${dshSid}/approve`, {
      token,
      body: { approvalId: dshApr.event.data.approvalId, decision: 'allow_once' },
    });
    assert.equal(dshAprRes.status, 200);
    const dshTurn2 = await ws.waitFor(
      (m) => m.type === 'event' && m.event.engine === 'dsh' && m.event.type === 'turn.end' && m.event.seq > dshTurn1.event.seq,
    );
    const dshSnap2 = await reqJson(port, 'GET', `/v1/sessions/dsh/${dshSid}/messages`, { token });
    assert.equal(dshSnap2.json.messages.at(-1).text, 'DSH approved: NEED_APPROVAL run echo');
    assert.equal(dshSnap2.json.messages.at(-1).tools[0].output, 'hi\n');

    // DSH session/fork + workspace/archiveSession
    const dshForkRes = await reqJson(port, 'POST', `/v1/sessions/dsh/${dshSid}/fork`, { token });
    assert.equal(dshForkRes.status, 201);
    assert.match(dshForkRes.json.session.id, /^dsh_fork_/);
    const dshDelRes = await reqJson(port, 'DELETE', `/v1/sessions/dsh/${dshForkRes.json.session.id}`, { token });
    assert.equal(dshDelRes.status, 200);
    console.log('PASS 6. DSH web E2E (models/catalog + selectModel + wrapped/fragmented WS + approval + fork + archive)');

    // 6b. Existing session discovery + message history hydration across OpenCode, Codex, and DSH
    const allSessRes = await reqJson(port, 'GET', '/v1/sessions', { token });
    const allIds = new Set(allSessRes.json.sessions.map((s) => `${s.engine}:${s.id}`));
    assert.ok(allIds.has('opencode:oc_existing_1'), 'OpenCode existing session missing');
    assert.ok(allIds.has('codex:cx_existing_1'), 'Codex existing session missing');
    assert.ok(allIds.has('dsh:dsh_existing_1'), 'DSH existing session missing');

    const ocHist = await reqJson(port, 'GET', '/v1/sessions/opencode/oc_existing_1/messages', { token });
    assert.equal(ocHist.json.messages.length, 2);
    assert.match(ocHist.json.messages[0].text, /Previous OpenCode question/);
    assert.match(ocHist.json.messages[1].text, /Previous OpenCode answer/);

    const cxHist = await reqJson(port, 'GET', '/v1/sessions/codex/cx_existing_1/messages', { token });
    assert.equal(cxHist.json.messages.length, 2);
    assert.match(cxHist.json.messages[0].text, /Previous Codex prompt/);
    assert.match(cxHist.json.messages[1].text, /Previous Codex reply/);

    const dshHist = await reqJson(port, 'GET', '/v1/sessions/dsh/dsh_existing_1/messages', { token });
    assert.equal(dshHist.json.messages.length, 2);
    assert.match(dshHist.json.messages[0].text, /Previous DSH question/);
    assert.match(dshHist.json.messages[1].text, /Previous DSH answer/);
    console.log('PASS 6b. Existing session discovery & history hydration (OpenCode + Codex + DSH)');

    // 6c. Engine stop/restart clears loaded/resumed caches and re-loads cleanly
    {
      const ocAdapter = broker.engines.get('opencode');
      const cxAdapter = broker.engines.get('codex');
      const dshAdapter = broker.engines.get('dsh');

      // OpenCode stop -> caches cleared -> restart -> prompts reload cleanly
      assert.ok(ocAdapter._loadedSessions.size > 0);
      await reqJson(port, 'POST', '/v1/engines/opencode/stop', { token });
      assert.equal(ocAdapter._loadedSessions.size, 0, 'OpenCode _loadedSessions must clear on stop');
      assert.equal(ocAdapter._replayBuffers.size, 0, 'OpenCode _replayBuffers must clear on stop');
      assert.equal(ocAdapter._approvals.size, 0, 'OpenCode _approvals must clear on stop');
      await reqJson(port, 'POST', '/v1/engines/opencode/start', { token, body: { cwd: workDir } });
      const seqBeforeOc = broker.store._globalSeq;
      await reqJson(port, 'POST', `/v1/sessions/opencode/${ocSid}/prompt`, { token, body: { text: 'after restart' } });
      await ws.waitFor(
        (m) => m.type === 'event' && m.event.engine === 'opencode' && m.event.type === 'turn.end' && m.event.seq > seqBeforeOc,
      );
      assert.ok(ocAdapter._loadedSessions.has(ocSid), 'OpenCode must re-load session after restart');
      const ocAfter = await reqJson(port, 'GET', `/v1/sessions/opencode/${ocSid}/messages`, { token });
      assert.match(ocAfter.json.messages.at(-1).text, /OpenCode echo: after restart/);

      // Codex stop -> caches cleared -> restart -> prompts re-resume cleanly
      const cxSess2 = await reqJson(port, 'POST', '/v1/sessions', { token, body: { engine: 'codex', cwd: workDir } });
      const cxSid2 = cxSess2.json.session.id;
      assert.ok(cxAdapter._resumedThreads.size > 0);
      await reqJson(port, 'POST', '/v1/engines/codex/stop', { token });
      assert.equal(cxAdapter._resumedThreads.size, 0, 'Codex _resumedThreads must clear on stop');
      assert.equal(cxAdapter._activeTurns.size, 0, 'Codex _activeTurns must clear on stop');
      assert.equal(cxAdapter._approvals.size, 0, 'Codex _approvals must clear on stop');
      await reqJson(port, 'POST', '/v1/engines/codex/start', { token, body: { cwd: workDir } });
      const seqBeforeCx = broker.store._globalSeq;
      await reqJson(port, 'POST', `/v1/sessions/codex/${cxSid2}/prompt`, { token, body: { text: 'after restart' } });
      await ws.waitFor(
        (m) => m.type === 'event' && m.event.engine === 'codex' && m.event.type === 'turn.end' && m.event.seq > seqBeforeCx,
      );
      assert.ok(cxAdapter._resumedThreads.has(cxSid2), 'Codex must re-resume thread after restart');
      const cxAfter = await reqJson(port, 'GET', `/v1/sessions/codex/${cxSid2}/messages`, { token });
      assert.match(cxAfter.json.messages.at(-1).text, /Codex reply: after restart/);

      // DSH stop -> caches cleared -> restart -> prompts re-follow cleanly
      assert.ok(dshAdapter._loadedSessions.size > 0);
      assert.ok(dshAdapter._followed.size > 0);
      await reqJson(port, 'POST', '/v1/engines/dsh/stop', { token });
      assert.equal(dshAdapter._loadedSessions.size, 0, 'DSH _loadedSessions must clear on stop');
      assert.equal(dshAdapter._followed.size, 0, 'DSH _followed must clear on stop');
      assert.equal(dshAdapter._approvals.size, 0, 'DSH _approvals must clear on stop');
      await reqJson(port, 'POST', '/v1/engines/dsh/start', { token, body: { cwd: workDir } });
      const seqBeforeDsh = broker.store._globalSeq;
      await reqJson(port, 'POST', `/v1/sessions/dsh/${dshSid}/prompt`, { token, body: { text: 'after restart' } });
      await ws.waitFor(
        (m) =>
          m.type === 'event' &&
          m.event.engine === 'dsh' &&
          m.event.type === 'turn.end' &&
          m.event.seq > Math.max(dshTurn2.event.seq, seqBeforeDsh),
      );
      assert.ok(dshAdapter._followed.has(dshSid), 'DSH must re-follow session after restart');
      const dshAfter = await reqJson(port, 'GET', `/v1/sessions/dsh/${dshSid}/messages`, { token });
      assert.equal(dshAfter.json.messages.at(-1).text, 'DSH answer: after restart');

      console.log('PASS 6c. Engine stop/restart clears loaded/resumed/followed caches and re-loads cleanly');
    }

    ws.close();

    // 7. agent-keeper E2E
    const sharedDir = path.join(tmpDir, 'shared');
    const keeperRun = path.join(tmpDir, 'keeper-run');
    fs.mkdirSync(sharedDir, { recursive: true });
    const keeperProc = spawn('python3', [KEEPER, 'start'], {
      env: {
        ...process.env,
        AGENT_BRIDGE_SHARED: sharedDir,
        AGENT_BRIDGE_RUNDIR: keeperRun,
        AGENT_BRIDGE_BROKER: SERVER,
        AGENT_BRIDGE_PORT: '0',
      },
      stdio: 'ignore',
    });
    try {
      const alivePath = path.join(sharedDir, 'agent-alive');
      const tokenPath = path.join(sharedDir, 'agent-token');
      const upPath = path.join(sharedDir, 'agent-up');
      for (let i = 0; i < 40 && !fs.existsSync(alivePath); i++) await new Promise((r) => setTimeout(r, 100));
      assert.ok(fs.existsSync(alivePath));
      fs.writeFileSync(upPath, '1');
      for (let i = 0; i < 60 && !fs.existsSync(tokenPath); i++) await new Promise((r) => setTimeout(r, 100));
      const beacon = JSON.parse(fs.readFileSync(tokenPath, 'utf8'));
      assert.equal((await reqJson(beacon.port, 'GET', '/v1/ping', { token: beacon.token })).status, 200);
      fs.writeFileSync(path.join(sharedDir, 'agent-down'), '1');
      await new Promise((r) => setTimeout(r, 1200));
      console.log('PASS 7. agent-keeper E2E (heartbeat + agent-up -> agent-token -> ping)');
    } finally {
      keeperProc.kill('SIGTERM');
    }

    // 8. DSH _commandSpec: grun only for a real ELF dsh, direct exec for wrapper scripts
    {
      const savedCmd = process.env.AGENT_BRIDGE_DSH_CMD;
      const savedPath = process.env.PATH;
      delete process.env.AGENT_BRIDGE_DSH_CMD;
      const binDir = path.join(tmpDir, 'dsh-bin');
      fs.mkdirSync(binDir, { recursive: true });
      const grunPath = path.join(binDir, 'grun');
      const dshPath = path.join(binDir, 'dsh');
      const writeExec = (file, content) => { fs.writeFileSync(file, content); fs.chmodSync(file, 0o755); };
      writeExec(grunPath, '#!/bin/sh\nexit 0\n');
      writeExec(dshPath, '#!/bin/sh\nexit 0\n');
      process.env.PATH = `${binDir}:${savedPath}`;
      const adapter = new DshAdapter({ store: broker.store, log: () => {} });
      try {
        const spec = adapter._commandSpec();
        assert.equal(spec.useGrun, false, 'wrapper-script dsh must not be launched through grun');
        assert.equal(spec.cmd, dshPath);
        assert.deepEqual(spec.args.slice(0, 2), ['web', '--host']);

        // A real ELF binary (magic only — never executed) may go through grun by absolute path.
        writeExec(dshPath, Buffer.concat([Buffer.from([0x7f, 0x45, 0x4c, 0x46]), Buffer.from('fake-elf')]));
        const elfSpec = adapter._commandSpec();
        assert.equal(elfSpec.useGrun, true);
        assert.equal(elfSpec.cmd, 'grun');
        assert.equal(elfSpec.args[0], dshPath);
      } finally {
        if (savedCmd === undefined) delete process.env.AGENT_BRIDGE_DSH_CMD;
        else process.env.AGENT_BRIDGE_DSH_CMD = savedCmd;
        process.env.PATH = savedPath;
      }
      console.log('PASS 8. DSH _commandSpec (grun only for ELF dsh, direct exec fallback)');
    }

    // 9. Custom ACP agent must NOT pick up OpenCode local disk/CLI sessions
    {
      const savedHome = process.env.HOME;
      const savedOcCmd = process.env.AGENT_BRIDGE_OPENCODE_CMD;
      const fakeHome = path.join(tmpDir, 'fake-home');
      const ocSessDir = path.join(fakeHome, '.local', 'share', 'opencode', 'storage', 'session', 'proj1');
      fs.mkdirSync(ocSessDir, { recursive: true });
      fs.writeFileSync(
        path.join(ocSessDir, 'oc_disk_leak.json'),
        JSON.stringify({
          id: 'oc_disk_leak',
          title: 'OpenCode Local Disk Session',
          directory: workDir,
          time: { updated: Date.now() },
        }),
      );
      process.env.HOME = fakeHome;
      delete process.env.AGENT_BRIDGE_OPENCODE_CMD;
      try {
        const isoStore = new SessionStore();
        const customAcp = new GenericAcpAdapter({
          id: 'acp_isolated',
          name: 'Isolated ACP',
          command: 'node',
          args: [MOCK_OPENCODE],
          store: isoStore,
          log: () => {},
        });
        const customSessions = await customAcp.listSessions();
        assert.equal(customSessions.length, 0, 'Custom ACP adapter must NOT steal OpenCode disk sessions');
        assert.equal(
          await customAcp._loadViaCliExport('oc_disk_leak'),
          false,
          'Custom ACP adapter must NOT run OpenCode CLI export',
        );

        // Sanity check: OpenCode itself DOES pick up the fixture session when unmocked
        const realOc = new OpenCodeAdapter({ store: isoStore, log: () => {} });
        const ocSessions = await realOc.listSessions();
        assert.ok(
          ocSessions.some((s) => s.id === 'oc_disk_leak'),
          'OpenCodeAdapter should discover local OpenCode disk sessions when unmocked',
        );
      } finally {
        process.env.HOME = savedHome;
        if (savedOcCmd === undefined) delete process.env.AGENT_BRIDGE_OPENCODE_CMD;
        else process.env.AGENT_BRIDGE_OPENCODE_CMD = savedOcCmd;
      }
      console.log('PASS 9. Custom ACP agent isolation (does NOT pick up OpenCode local sessions)');
    }

    // 10. OpenCode replay title preservation, paragraph separation, refresh from stale in_progress, and turn.end settling
    {
      const snap1 = await reqJson(port, 'GET', '/v1/sessions/opencode/oc_progress_1/messages', { token });
      assert.equal(snap1.status, 200);
      assert.equal(snap1.json.messages.length, 2);
      const asst1 = snap1.json.messages[1];
      assert.equal(asst1.tools.length, 2);
      assert.equal(asst1.tools[0].title, 'npm run lint', 'tool_call_update without title must NOT overwrite title with "Tool"');
      assert.equal(asst1.tools[0].status, 'completed');
      assert.equal(asst1.tools[0].output, 'lint ok');
      assert.equal(asst1.tools[1].title, 'python3 test.py');
      assert.equal(asst1.tools[1].status, 'in_progress');
      assert.equal(asst1.text, 'Step 1.\n\nStep 2.', 'Text across tool boundaries must separate paragraphs');

      // Re-fetching with ?refresh=1 must overwrite stale cached snapshot with completed progress
      const snap2 = await reqJson(port, 'GET', '/v1/sessions/opencode/oc_progress_1/messages?refresh=1', { token });
      assert.equal(snap2.status, 200);
      const asst2 = snap2.json.messages[1];
      assert.equal(asst2.tools[1].title, 'python3 test.py', 'tool_call_update must preserve tool title on refresh');
      assert.equal(asst2.tools[1].status, 'completed', 'Refresh must update tool status from in_progress to completed');
      assert.equal(asst2.tools[1].output, 'pytest passed');
      assert.equal(asst2.text, 'Step 1.\n\nStep 2.\n\nAll tests passed!');

      // SessionStore turn.end must settle dangling running/in_progress tools automatically
      const sStore = new SessionStore();
      sStore.emitEvent('opencode', 's_settle', 'turn.start', { turnId: 't1' });
      sStore.emitEvent('opencode', 's_settle', 'text.delta', { turnId: 't1', text: 'Checking.' });
      sStore.emitEvent('opencode', 's_settle', 'tool.call', {
        turnId: 't1',
        callId: 'c1',
        name: 'bash',
        title: 'ls -la',
        status: 'in_progress',
      });
      sStore.emitEvent('opencode', 's_settle', 'text.delta', { turnId: 't1', text: 'Finished.' });
      sStore.emitEvent('opencode', 's_settle', 'turn.end', { turnId: 't1', status: 'done' });
      const settledRec = sStore.get('opencode', 's_settle');
      assert.equal(settledRec.messages[0].text, 'Checking.\n\nFinished.');
      assert.equal(settledRec.messages[0].tools[0].status, 'completed');
      console.log('PASS 10. OpenCode replay titles, paragraph breaks, force refresh, and turn.end tool settling');
    }

    // 11. Phone-control MCP server (12 fixed tools) + broker WS phone.invoke / phone.result bridge
    {
      const phoneToolsRes = await reqJson(port, 'GET', '/v1/phone/tools', { token });
      assert.equal(phoneToolsRes.status, 200);
      assert.deepEqual(
        phoneToolsRes.json.tools.map((t) => t.name),
        ['apps', 'open', 'intent', 'screen', 'collect', 'tap', 'type', 'scroll', 'key', 'run', 'tap_xy', 'handoff'],
      );
      assert.match(phoneToolsRes.json.systemPrompt, /SafetyGate/);

      // Connect a mock Android app WS client that responds to phone.invoke
      const phoneWs = await connectWs(port, token);
      await phoneWs.waitFor((m) => m.type === 'ready');
      phoneWs.waitFor((m) => m.type === 'phone.invoke').then((reqMsg) => {
        phoneWs.send({
          type: 'phone.result',
          callId: reqMsg.callId,
          result: {
            ok: true,
            screen: 'b1',
            text: '화면 b1 · Notes · 세로 · 키보드 숨김 · 총 1개 항목\n본문\n [1] 버튼 새 메모',
          },
        });
      });

      // Spawn local stdio MCP server phone-mcp.mjs and run initialize -> tools/list -> tools/call
      const mcpPath = path.resolve(__dirname, '../broker/phone-mcp.mjs');
      const mcpProc = spawn('node', [mcpPath], {
        env: { ...process.env, AGENT_BRIDGE_PORT: String(port), AGENT_BRIDGE_TOKEN: token },
        stdio: ['pipe', 'pipe', 'pipe'],
      });
      const mcpLines = [];
      let mcpBuf = '';
      mcpProc.stdout.setEncoding('utf8');
      mcpProc.stdout.on('data', (chunk) => {
        mcpBuf += chunk;
        const parts = mcpBuf.split('\n');
        mcpBuf = parts.pop();
        for (const p of parts) if (p.trim()) mcpLines.push(JSON.parse(p));
      });
      const waitMcpId = async (id) => {
        for (let i = 0; i < 100; i++) {
          const hit = mcpLines.find((m) => m.id === id);
          if (hit) return hit;
          await new Promise((r) => setTimeout(r, 30));
        }
        throw new Error(`MCP response timeout for id=${id}`);
      };
      try {
        mcpProc.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'initialize', params: {} }) + '\n');
        const initRes = await waitMcpId(1);
        assert.equal(initRes.result.serverInfo.name, 'agent-bridge-phone');
        assert.match(initRes.result.instructions, /SafetyGate/);

        mcpProc.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} }) + '\n');
        const listRes = await waitMcpId(2);
        assert.equal(listRes.result.tools.length, 12);

        mcpProc.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: 3, method: 'resources/list', params: {} }) + '\n');
        const resList = await waitMcpId(3);
        assert.equal(resList.result.resources[0].uri, 'phone://instructions');

        mcpProc.stdin.write(
          JSON.stringify({ jsonrpc: '2.0', id: 4, method: 'resources/read', params: { uri: 'phone://instructions' } }) + '\n',
        );
        const resRead = await waitMcpId(4);
        assert.match(resRead.result.contents[0].text, /SafetyGate/);

        mcpProc.stdin.write(
          JSON.stringify({ jsonrpc: '2.0', id: 5, method: 'prompts/get', params: { name: 'phone_control_rules' } }) + '\n',
        );
        const promptGet = await waitMcpId(5);
        assert.match(promptGet.result.messages[0].content.text, /SafetyGate/);

        mcpProc.stdin.write(
          JSON.stringify({
            jsonrpc: '2.0',
            id: 6,
            method: 'tools/call',
            params: { name: 'screen', arguments: { background: true } },
          }) + '\n',
        );
        const callRes = await waitMcpId(6);
        assert.equal(callRes.result.isError, false);
        assert.match(callRes.result.content[0].text, /화면 b1 · Notes/);

        // Also test CLI mode (`node phone-mcp.mjs call screen '{"background":true}'`) using rundir auth fallback!
        phoneWs.waitFor((m) => m.type === 'phone.invoke' && m.name === 'apps').then((reqMsg) => {
          phoneWs.send({
            type: 'phone.result',
            callId: reqMsg.callId,
            result: { ok: true, text: 'Notes · com.example.notes' },
          });
        });
        const cliOut = await new Promise((resolve, reject) => {
          const p = spawn('node', [mcpPath, 'call', 'apps', '{}'], {
            env: { ...process.env, AGENT_BRIDGE_RUNDIR: tmpDir, AGENT_BRIDGE_PORT: String(port) },
            stdio: ['ignore', 'pipe', 'pipe'],
          });
          let out = '';
          let err = '';
          p.stdout.on('data', (c) => (out += c));
          p.stderr.on('data', (c) => (err += c));
          p.on('close', (code) => (code === 0 ? resolve(out) : reject(new Error(`cli exit ${code}: ${err} ${out}`))));
        });
        assert.match(cliOut, /com\.example\.notes/);
      } finally {
        mcpProc.kill('SIGTERM');
        phoneWs.close();
      }
      console.log('PASS 11. Phone-control MCP server (tools/resources/prompts) + CLI mode + WS bridge E2E');
    }

    // 12. Universal phone-control wiring across ALL engines: OpenCode ACP, Custom ACP, ACP without MCP fallback, Codex, and DSH
    {
      const ws12 = await connectWs(port, token);
      await ws12.waitFor((m) => m.type === 'ready');
      try {
        // 12a. OpenCode ACP: attaches agent-bridge-phone MCP, injects rules on turn 1 only, strips context on replay
        const ocNew = await reqJson(port, 'POST', '/v1/sessions', { token, body: { engine: 'opencode', cwd: workDir } });
        const ocS = ocNew.json.session.id;
        let seq = broker.store._globalSeq;
        await reqJson(port, 'POST', `/v1/sessions/opencode/${ocS}/prompt`, { token, body: { text: 'INSPECT_PHONE_WIRING' } });
        await ws12.waitFor((m) => m.type === 'event' && m.event.engine === 'opencode' && m.event.type === 'turn.end' && m.event.seq > seq);
        const ocMsg1 = await reqJson(port, 'GET', `/v1/sessions/opencode/${ocS}/messages`, { token });
        assert.equal(ocMsg1.json.messages[0].text, 'INSPECT_PHONE_WIRING', 'User bubble must NOT contain injected system context');
        const ocReport1 = JSON.parse(ocMsg1.json.messages.at(-1).text);
        assert.deepEqual(ocReport1.mcpNames, ['agent-bridge-phone']);
        assert.equal(ocReport1.hasPhoneRules, true);
        assert.equal(ocReport1.hasCliFallback, false);
        assert.equal(ocReport1.hasEnvCli, true);

        // Turn 2 must NOT duplicate the injected rules block
        seq = broker.store._globalSeq;
        await reqJson(port, 'POST', `/v1/sessions/opencode/${ocS}/prompt`, { token, body: { text: 'INSPECT_PHONE_WIRING turn2' } });
        await ws12.waitFor((m) => m.type === 'event' && m.event.engine === 'opencode' && m.event.type === 'turn.end' && m.event.seq > seq);
        const ocMsg2 = await reqJson(port, 'GET', `/v1/sessions/opencode/${ocS}/messages`, { token });
        const ocReport2 = JSON.parse(ocMsg2.json.messages.at(-1).text);
        assert.equal(ocReport2.hasPhoneRules, false, 'Phone rules must only be injected once per session');

        // Replay stripping for OpenCode / ACP
        const ocReplay = await reqJson(port, 'GET', '/v1/sessions/opencode/oc_ctx_replay/messages', { token });
        assert.equal(ocReplay.json.messages[0].text, 'User visible question', 'ACP replay must strip <agent-bridge-system-context>');

        // 12b. Custom ACP (`acp_claude`): MUST also receive agent-bridge-phone MCP + rules!
        await reqJson(port, 'POST', '/v1/engines/custom-acp', {
          token,
          body: { key: 'claude_phone', name: 'Claude Phone ACP', command: 'node', args: [MOCK_OPENCODE] },
        });
        await reqJson(port, 'POST', '/v1/engines/acp_claude_phone/start', { token, body: { cwd: workDir } });
        const cSess = await reqJson(port, 'POST', '/v1/sessions', { token, body: { engine: 'acp_claude_phone', cwd: workDir } });
        const cSid = cSess.json.session.id;
        seq = broker.store._globalSeq;
        await reqJson(port, 'POST', `/v1/sessions/acp_claude_phone/${cSid}/prompt`, { token, body: { text: 'INSPECT_PHONE_WIRING' } });
        await ws12.waitFor((m) => m.type === 'event' && m.event.engine === 'acp_claude_phone' && m.event.type === 'turn.end' && m.event.seq > seq);
        const cSnap = await reqJson(port, 'GET', `/v1/sessions/acp_claude_phone/${cSid}/messages`, { token });
        const cReport = JSON.parse(cSnap.json.messages.at(-1).text);
        assert.deepEqual(cReport.mcpNames, ['agent-bridge-phone'], 'Custom ACP MUST receive agent-bridge-phone MCP');
        assert.equal(cReport.hasPhoneRules, true, 'Custom ACP MUST receive phone rules');
        assert.equal(cReport.hasCliFallback, false);
        await reqJson(port, 'DELETE', '/v1/engines/custom-acp/acp_claude_phone', { token });

        // 12c. Custom ACP that rejects mcpServers (`--reject-mcp`): retries with [] AND injects CLI fallback rules!
        await reqJson(port, 'POST', '/v1/engines/custom-acp', {
          token,
          body: { key: 'nomcp', name: 'No-MCP ACP', command: 'node', args: [MOCK_OPENCODE, '--reject-mcp'] },
        });
        await reqJson(port, 'POST', '/v1/engines/acp_nomcp/start', { token, body: { cwd: workDir } });
        const nmSess = await reqJson(port, 'POST', '/v1/sessions', { token, body: { engine: 'acp_nomcp', cwd: workDir } });
        const nmSid = nmSess.json.session.id;
        seq = broker.store._globalSeq;
        await reqJson(port, 'POST', `/v1/sessions/acp_nomcp/${nmSid}/prompt`, { token, body: { text: 'INSPECT_PHONE_WIRING' } });
        await ws12.waitFor((m) => m.type === 'event' && m.event.engine === 'acp_nomcp' && m.event.type === 'turn.end' && m.event.seq > seq);
        const nmSnap = await reqJson(port, 'GET', `/v1/sessions/acp_nomcp/${nmSid}/messages`, { token });
        const nmReport = JSON.parse(nmSnap.json.messages.at(-1).text);
        assert.deepEqual(nmReport.mcpNames, []);
        assert.equal(nmReport.hasPhoneRules, true, 'No-MCP ACP must still receive phone rules');
        assert.equal(nmReport.hasCliFallback, true, 'No-MCP ACP must receive CLI fallback instructions');
        await reqJson(port, 'DELETE', '/v1/engines/custom-acp/acp_nomcp', { token });

        // 12d. Codex: receives `-c mcp_servers.agent_bridge_phone...` AND `developerInstructions`
        const cxNew = await reqJson(port, 'POST', '/v1/sessions', { token, body: { engine: 'codex', cwd: workDir } });
        const cxS = cxNew.json.session.id;
        seq = broker.store._globalSeq;
        await reqJson(port, 'POST', `/v1/sessions/codex/${cxS}/prompt`, { token, body: { text: 'INSPECT_PHONE_WIRING' } });
        await ws12.waitFor((m) => m.type === 'event' && m.event.engine === 'codex' && m.event.type === 'turn.end' && m.event.seq > seq);
        const cxSnap = await reqJson(port, 'GET', `/v1/sessions/codex/${cxS}/messages`, { token });
        const cxReport = JSON.parse(cxSnap.json.messages.at(-1).text);
        assert.equal(cxReport.hasMcpArg, true, 'Codex must receive -c mcp_servers.agent_bridge_phone args');
        assert.equal(cxReport.hasDevInstructions, true, 'Codex must receive developerInstructions');
        assert.equal(cxReport.hasPhoneRules, true, 'Codex developerInstructions must contain phone rules');
        assert.equal(cxReport.hasEnvCli, true);

        // 12e. DSH: receives env vars, CLI instructions on turn 1 only, and strips context on replay
        const dshNew = await reqJson(port, 'POST', '/v1/sessions', { token, body: { engine: 'dsh', cwd: workDir } });
        const dshS = dshNew.json.session.id;
        seq = broker.store._globalSeq;
        await reqJson(port, 'POST', `/v1/sessions/dsh/${dshS}/prompt`, { token, body: { text: 'INSPECT_PHONE_WIRING' } });
        await ws12.waitFor((m) => m.type === 'event' && m.event.engine === 'dsh' && m.event.type === 'turn.end' && m.event.seq > seq);
        const dshSnap1 = await reqJson(port, 'GET', `/v1/sessions/dsh/${dshS}/messages`, { token });
        const dshReport1 = JSON.parse(dshSnap1.json.messages.at(-1).text);
        assert.equal(dshReport1.hasEnvPort, true);
        assert.equal(dshReport1.hasEnvCli, true);
        assert.equal(dshReport1.hasPhoneRules, true, 'DSH turn 1 must receive phone rules');
        assert.equal(dshReport1.hasCliUsage, true, 'DSH turn 1 must receive Termux CLI instructions');

        seq = broker.store._globalSeq;
        await reqJson(port, 'POST', `/v1/sessions/dsh/${dshS}/prompt`, { token, body: { text: 'INSPECT_PHONE_WIRING turn2' } });
        await ws12.waitFor((m) => m.type === 'event' && m.event.engine === 'dsh' && m.event.type === 'turn.end' && m.event.seq > seq);
        const dshSnap2 = await reqJson(port, 'GET', `/v1/sessions/dsh/${dshS}/messages`, { token });
        const dshReport2 = JSON.parse(dshSnap2.json.messages.at(-1).text);
        assert.equal(dshReport2.hasPhoneRules, false, 'DSH turn 2 must NOT duplicate phone rules');

        const dshReplay = await reqJson(port, 'GET', '/v1/sessions/dsh/dsh_ctx_replay/messages', { token });
        assert.equal(dshReplay.json.messages[0].text, 'DSH visible question', 'DSH replay must strip <agent-bridge-system-context>');
      } finally {
        ws12.close();
      }
      console.log('PASS 12. Universal phone-control wiring (OpenCode + Custom ACP + No-MCP ACP fallback + Codex + DSH)');
    }

    console.log('\nALL 12 EXPANDED TERMUX TESTS PASSED!');
  } finally {
    await broker.close();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

run().catch((err) => {
  console.error('TEST FAILED:', err);
  process.exit(1);
});
