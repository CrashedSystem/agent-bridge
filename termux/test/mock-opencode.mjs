#!/usr/bin/env node
// Mock OpenCode ACP server (`opencode acp`) for automated E2E tests.
import crypto from 'node:crypto';
import readline from 'node:readline';

const rl = readline.createInterface({ input: process.stdin });
const send = (obj) => process.stdout.write(JSON.stringify({ jsonrpc: '2.0', ...obj }) + '\n');

let pendingPerm = null;
const rejectMcp = process.argv.includes('--reject-mcp');
let lastMcpServers = [];

const MODEL_OPTIONS = [
  { value: 'anthropic/claude-sonnet-4', name: 'Claude Sonnet 4' },
  { value: 'anthropic/claude-haiku-4', name: 'Claude Haiku 4' },
];
let currentModel = 'anthropic/claude-sonnet-4';

function modelConfigOption(current) {
  return {
    id: 'model',
    name: 'Model',
    category: 'model',
    type: 'select',
    currentValue: current,
    options: MODEL_OPTIONS,
  };
}

rl.on('line', (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);

  // Response to our permission request
  if (msg.id && !msg.method && pendingPerm && msg.id === pendingPerm.rpcId) {
    const p = pendingPerm;
    pendingPerm = null;
    const allowed = msg.result?.outcome?.outcome === 'selected' && !String(msg.result?.outcome?.optionId).includes('reject');
    send({
      method: 'session/update',
      params: {
        sessionId: p.sessionId,
        update: {
          sessionUpdate: 'tool_call_update',
          toolCallId: 'tc_1',
          status: allowed ? 'completed' : 'failed',
          content: [{ type: 'text', text: allowed ? 'ran ok: hello' : 'denied by user' }],
        },
      },
    });
    send({
      method: 'session/update',
      params: {
        sessionId: p.sessionId,
        update: {
          sessionUpdate: 'agent_message_chunk',
          content: { type: 'text', text: allowed ? 'Done running tool.' : 'Tool was denied.' },
        },
      },
    });
    send({ id: p.promptRpcId, result: { stopReason: 'end_turn', usage: { inputTokens: 12, outputTokens: 8 } } });
    return;
  }

  if (msg.method === 'initialize') {
    send({ id: msg.id, result: { protocolVersion: 1, agentCapabilities: { loadSession: true } } });
  } else if (msg.method === 'session/new') {
    const incomingMcp = Array.isArray(msg.params?.mcpServers) ? msg.params.mcpServers : [];
    if (rejectMcp && incomingMcp.length > 0) {
      send({ id: msg.id, error: { code: -32602, message: 'mcpServers not supported' } });
      return;
    }
    lastMcpServers = incomingMcp;
    const sessionId = `oc_sess_${crypto.randomBytes(4).toString('hex')}`;
    send({
      id: msg.id,
      result: {
        sessionId,
        configOptions: [modelConfigOption('anthropic/claude-sonnet-4')],
      },
    });
    send({
      method: 'session/update',
      params: {
        sessionId,
        update: {
          sessionUpdate: 'available_commands_update',
          availableCommands: [{ name: 'compact', description: 'Compact session context' }],
        },
      },
    });
  } else if (msg.method === 'session/set_config_option') {
    const { sessionId, configId, value } = msg.params || {};
    if (configId === 'model' && MODEL_OPTIONS.some((o) => o.value === value)) currentModel = value;
    send({ id: msg.id, result: { configOptions: [modelConfigOption(currentModel)] } });
    send({
      method: 'session/update',
      params: { sessionId, update: { sessionUpdate: 'config_option_update', configOptions: [modelConfigOption(currentModel)] } },
    });
  } else if (msg.method === 'session/list') {
    send({
      id: msg.id,
      result: {
        sessions: [
          { sessionId: 'oc_existing_1', title: 'Existing OpenCode Chat', cwd: '/tmp', updatedAt: Date.now() - 60000 },
        ],
      },
    });
  } else if (msg.method === 'session/load') {
    const incomingMcp = Array.isArray(msg.params?.mcpServers) ? msg.params.mcpServers : [];
    if (rejectMcp && incomingMcp.length > 0) {
      send({ id: msg.id, error: { code: -32602, message: 'mcpServers not supported' } });
      return;
    }
    lastMcpServers = incomingMcp;
    const sid = msg.params.sessionId;
    if (sid === 'oc_existing_1') {
      send({
        method: 'session/update',
        params: { sessionId: sid, update: { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'Previous OpenCode question' } } },
      });
      send({
        method: 'session/update',
        params: { sessionId: sid, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Previous OpenCode answer' } } },
      });
    } else if (sid === 'oc_ctx_replay') {
      send({
        method: 'session/update',
        params: {
          sessionId: sid,
          update: {
            sessionUpdate: 'user_message_chunk',
            content: {
              type: 'text',
              text: 'User visible question\n<agent-bridge-system-context>\n## Android 백그라운드 기기 제어 규칙\n</agent-bridge-system-context>',
            },
          },
        },
      });
      send({
        method: 'session/update',
        params: { sessionId: sid, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Clean reply' } } },
      });
    } else if (sid === 'oc_progress_1') {
      globalThis.__ocProgressLoads = (globalThis.__ocProgressLoads || 0) + 1;
      const loadCount = globalThis.__ocProgressLoads;
      send({
        method: 'session/update',
        params: { sessionId: sid, update: { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'Run build script' } } },
      });
      send({
        method: 'session/update',
        params: { sessionId: sid, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Step 1.' } } },
      });
      send({
        method: 'session/update',
        params: {
          sessionId: sid,
          update: { sessionUpdate: 'tool_call', toolCallId: 'tc_a', kind: 'bash', title: 'npm run lint', status: 'in_progress' },
        },
      });
      send({
        method: 'session/update',
        params: {
          sessionId: sid,
          update: {
            sessionUpdate: 'tool_call_update',
            toolCallId: 'tc_a',
            status: 'completed',
            content: [{ type: 'text', text: 'lint ok' }],
          },
        },
      });
      send({
        method: 'session/update',
        params: { sessionId: sid, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Step 2.' } } },
      });
      send({
        method: 'session/update',
        params: {
          sessionId: sid,
          update: { sessionUpdate: 'tool_call', toolCallId: 'tc_b', kind: 'bash', title: 'python3 test.py', status: 'in_progress' },
        },
      });
      if (loadCount >= 2) {
        send({
          method: 'session/update',
          params: {
            sessionId: sid,
            update: {
              sessionUpdate: 'tool_call_update',
              toolCallId: 'tc_b',
              status: 'completed',
              content: [{ type: 'text', text: 'pytest passed' }],
            },
          },
        });
        send({
          method: 'session/update',
          params: { sessionId: sid, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'All tests passed!' } } },
        });
      }
    }
    send({
      id: msg.id,
      result: {
        configOptions: [modelConfigOption('anthropic/claude-sonnet-4')],
      },
    });
  } else if (msg.method === 'session/prompt') {
    const sid = msg.params.sessionId;
    const blocks = Array.isArray(msg.params.prompt) ? msg.params.prompt : [];
    const text = blocks[0]?.text || '';
    const joined = blocks.map((b) => b?.text || '').join('\n');
    send({
      method: 'session/update',
      params: { sessionId: sid, update: { sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: 'Planning response...' } } },
    });
    if (text.includes('INSPECT_PHONE_WIRING')) {
      const report = {
        mcpNames: lastMcpServers.map((s) => s.name),
        promptBlockCount: blocks.length,
        hasPhoneRules: joined.includes('SafetyGate') && joined.includes('<agent-bridge-system-context>'),
        hasCliFallback: joined.includes('Termux shell CLI'),
        hasEnvCli: Boolean(process.env.AGENT_BRIDGE_PHONE_CLI),
      };
      send({
        method: 'session/update',
        params: { sessionId: sid, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: JSON.stringify(report) } } },
      });
      send({ id: msg.id, result: { stopReason: 'end_turn' } });
    } else if (text.includes('NEED_APPROVAL')) {
      send({
        method: 'session/update',
        params: {
          sessionId: sid,
          update: {
            sessionUpdate: 'tool_call',
            toolCallId: 'tc_1',
            kind: 'bash',
            title: 'Run shell command',
            rawInput: { command: 'echo hello' },
            status: 'in_progress',
          },
        },
      });
      pendingPerm = { rpcId: 9001, sessionId: sid, promptRpcId: msg.id };
      send({
        id: 9001,
        method: 'session/request_permission',
        params: {
          sessionId: sid,
          toolCall: { toolCallId: 'tc_1', kind: 'bash', title: 'echo hello', rawInput: { command: 'echo hello' } },
          options: [
            { optionId: 'allow_once', kind: 'allow_once', name: 'Allow once' },
            { optionId: 'allow_always', kind: 'allow_always', name: 'Always' },
            { optionId: 'reject_once', kind: 'reject_once', name: 'Reject' },
          ],
        },
      });
    } else {
      send({
        method: 'session/update',
        params: { sessionId: sid, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: `OpenCode echo: ${text}` } } },
      });
      send({ id: msg.id, result: { stopReason: 'end_turn' } });
    }
  } else if (msg.method === 'session/cancel') {
    if (pendingPerm) {
      const p = pendingPerm;
      pendingPerm = null;
      send({ id: p.promptRpcId, result: { stopReason: 'cancelled' } });
    }
  }
});
