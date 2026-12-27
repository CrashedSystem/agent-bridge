#!/usr/bin/env node
// Mock Codex app-server (`codex app-server`) for automated E2E tests.
import crypto from 'node:crypto';
import readline from 'node:readline';

const rl = readline.createInterface({ input: process.stdin });
const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\n');

let pendingApproval = null;
let lastDevInstructions = '';
const joinedArgv = process.argv.join(' ');

rl.on('line', (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);

  if (msg.id && !msg.method && pendingApproval && msg.id === pendingApproval.rpcId) {
    const p = pendingApproval;
    pendingApproval = null;
    const ok = msg.result?.decision === 'accept' || msg.result?.decision === 'acceptForSession';
    send({
      method: 'item/commandExecution/outputDelta',
      params: { threadId: p.threadId, turnId: p.turnId, itemId: 'cmd_1', delta: ok ? 'codex-out\n' : 'declined\n' },
    });
    send({
      method: 'item/completed',
      params: {
        threadId: p.threadId,
        turnId: p.turnId,
        item: { id: 'cmd_1', type: 'commandExecution', status: ok ? 'completed' : 'failed', aggregatedOutput: ok ? 'codex-out\n' : 'declined\n' },
      },
    });
    send({
      method: 'item/agentMessage/delta',
      params: { threadId: p.threadId, turnId: p.turnId, delta: ok ? 'Codex finished.' : 'Codex skipped.' },
    });
    send({
      method: 'turn/completed',
      params: { threadId: p.threadId, turn: { id: p.turnId, status: 'completed' } },
    });
    return;
  }

  if (msg.method === 'initialize') {
    send({ id: msg.id, result: { userAgent: 'codex-mock/0.1' } });
  } else if (msg.method === 'model/list') {
    send({ id: msg.id, result: { data: [{ id: 'gpt-5.3-codex', displayName: 'GPT-5.3 Codex' }] } });
  } else if (msg.method === 'thread/start') {
    lastDevInstructions = String(msg.params?.developerInstructions || '');
    send({ id: msg.id, result: { thread: { id: `cx_thread_${crypto.randomBytes(4).toString('hex')}` }, model: 'gpt-5.3-codex' } });
  } else if (msg.method === 'thread/list') {
    send({
      id: msg.id,
      result: {
        data: [
          { id: 'cx_existing_1', name: 'Existing Codex Thread', cwd: '/tmp', updatedAt: Math.floor(Date.now() / 1000) - 30 },
        ],
      },
    });
  } else if (msg.method === 'thread/resume' || msg.method === 'thread/read') {
    if (msg.method === 'thread/resume' && msg.params?.developerInstructions) {
      lastDevInstructions = String(msg.params.developerInstructions);
    }
    const tid = msg.params.threadId;
    send({
      id: msg.id,
      result: {
        thread: {
          id: tid,
          name: tid === 'cx_existing_1' ? 'Existing Codex Thread' : 'Codex Thread',
          cwd: '/tmp',
          model: 'gpt-5.3-codex',
          turns:
            tid === 'cx_existing_1'
              ? [
                  {
                    id: 'turn_old_1',
                    items: [
                      { id: 'u1', type: 'userMessage', content: [{ type: 'text', text: 'Previous Codex prompt' }] },
                      { id: 'a1', type: 'agentMessage', text: 'Previous Codex reply' },
                    ],
                  },
                ]
              : [],
        },
      },
    });
  } else if (msg.method === 'turn/start') {
    const threadId = msg.params.threadId;
    const text = msg.params.input?.[0]?.text || '';
    const turnId = 'cx_turn_1';
    send({ id: msg.id, result: { turn: { id: turnId } } });
    send({ method: 'turn/started', params: { threadId, turn: { id: turnId } } });
    send({ method: 'item/reasoning/summaryTextDelta', params: { threadId, turnId, delta: 'Analyzing repo...' } });
    if (text.includes('INSPECT_PHONE_WIRING')) {
      const report = {
        hasMcpArg: joinedArgv.includes('mcp_servers.agent_bridge_phone.command=') && joinedArgv.includes('phone-mcp.mjs'),
        hasDevInstructions: lastDevInstructions.length > 0,
        hasPhoneRules: lastDevInstructions.includes('SafetyGate') && lastDevInstructions.includes('agent-bridge-phone'),
        hasEnvCli: Boolean(process.env.AGENT_BRIDGE_PHONE_CLI),
      };
      send({ method: 'item/agentMessage/delta', params: { threadId, turnId, delta: JSON.stringify(report) } });
      send({ method: 'turn/completed', params: { threadId, turn: { id: turnId, status: 'completed' } } });
    } else if (text.includes('RUN_CMD')) {
      send({
        method: 'item/started',
        params: { threadId, turnId, item: { id: 'cmd_1', type: 'commandExecution', command: 'ls -la' } },
      });
      pendingApproval = { rpcId: 8001, threadId, turnId };
      send({
        id: 8001,
        method: 'item/commandExecution/requestApproval',
        params: { threadId, turnId, itemId: 'cmd_1', command: 'ls -la' },
      });
    } else if (text.includes('CHECK_TURN_PARAMS')) {
      const summary = `model=${msg.params.model || ''} approval=${msg.params.approvalPolicy || ''} sandbox=${msg.params.sandboxPolicy?.type || ''}`;
      send({ method: 'item/agentMessage/delta', params: { threadId, turnId, delta: `TurnParams: ${summary}` } });
      send({ method: 'turn/completed', params: { threadId, turn: { id: turnId, status: 'completed' } } });
    } else {
      send({ method: 'item/agentMessage/delta', params: { threadId, turnId, delta: `Codex reply: ${text}` } });
      send({ method: 'turn/completed', params: { threadId, turn: { id: turnId, status: 'completed' } } });
    }
  } else if (msg.method === 'turn/interrupt') {
    send({ id: msg.id, result: { ok: true } });
    send({ method: 'turn/completed', params: { threadId: msg.params.threadId, turn: { id: msg.params.turnId, status: 'interrupted' } } });
  } else if (
    msg.method === 'thread/settings/update' ||
    msg.method === 'thread/name/set' ||
    msg.method === 'thread/archive' ||
    msg.method === 'thread/compact/start'
  ) {
    send({ id: msg.id, result: { ok: true } });
  } else if (msg.method === 'thread/fork') {
    send({ id: msg.id, result: { thread: { id: 'cx_thread_fork_1' } } });
  }
});
