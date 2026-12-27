// Coordinates built-in engines (OpenCode #1, Codex #2, DSH #3) + user-registered Custom ACP agents.
import { spawnSync } from 'node:child_process';
import { OpenCodeAdapter } from './adapters/opencode.mjs';
import { CodexAdapter } from './adapters/codex.mjs';
import { DshAdapter } from './adapters/dsh.mjs';
import { CustomAcpRegistry, GenericAcpAdapter } from './custom-acp.mjs';

const MAX_LOG_LINES = 400;

function detectBinary(bin, envOverride) {
  if (envOverride && process.env[envOverride]) {
    return { installed: true, path: process.env[envOverride] };
  }
  try {
    const r = spawnSync('which', [bin], { encoding: 'utf8' });
    if (r.status === 0 && r.stdout.trim()) {
      return { installed: true, path: r.stdout.trim() };
    }
  } catch {}
  return { installed: false, path: null };
}

export class EngineManager {
  constructor(store, rundir) {
    this.store = store;
    this.logs = new Map();
    this.adapters = new Map();
    this.customRegistry = new CustomAcpRegistry(rundir);
    this.brokerAuth = null;

    this._registerBuiltin(OpenCodeAdapter, 'opencode');
    this._registerBuiltin(CodexAdapter, 'codex');
    this._registerBuiltin(DshAdapter, 'dsh');
    this._loadCustomAdapters();
  }

  setBrokerAuth(auth) {
    this.brokerAuth = auth;
    for (const adapter of this.adapters.values()) {
      adapter.brokerAuth = auth;
    }
  }

  _makeLogger(id) {
    this.logs.set(id, []);
    return (msg) => {
      const line = `${new Date().toISOString().slice(11, 19)} ${msg}`;
      const buf = this.logs.get(id);
      buf.push(line);
      if (buf.length > MAX_LOG_LINES) buf.splice(0, buf.length - MAX_LOG_LINES);
    };
  }

  _registerBuiltin(AdapterClass, id) {
    const adapter = new AdapterClass({ store: this.store, log: this._makeLogger(id) });
    adapter.brokerAuth = this.brokerAuth;
    this.adapters.set(adapter.id, adapter);
  }

  _loadCustomAdapters() {
    let prio = 10;
    for (const spec of this.customRegistry.list()) {
      this._mountCustom(spec, prio++);
    }
  }

  _mountCustom(spec, priority = 10) {
    const adapter = new GenericAcpAdapter({
      id: spec.id,
      name: spec.name,
      command: spec.command,
      args: spec.args,
      priority,
      store: this.store,
      log: this._makeLogger(spec.id),
    });
    adapter.brokerAuth = this.brokerAuth;
    this.adapters.set(spec.id, adapter);
    return adapter;
  }

  addCustomAcp(input) {
    const spec = this.customRegistry.add(input);
    const adapter = this._mountCustom(spec, 10 + this.customRegistry.list().length);
    this.store.emit('engine', adapter.info());
    return adapter.info();
  }

  async removeCustomAcp(id) {
    const adapter = this.adapters.get(id);
    if (adapter) {
      await adapter.stop().catch(() => {});
      this.adapters.delete(id);
      this.logs.delete(id);
    }
    const removed = this.customRegistry.remove(id);
    if (!removed && !adapter) {
      throw Object.assign(new Error(`custom ACP agent not found: ${id}`), { status: 404 });
    }
    return { removed: true, id };
  }

  get(id) {
    const adapter = this.adapters.get(id);
    if (!adapter) {
      throw Object.assign(new Error(`unknown engine: ${id}`), { status: 404 });
    }
    return adapter;
  }

  listEngines() {
    const builtinDetections = {
      opencode: detectBinary('opencode', 'AGENT_BRIDGE_OPENCODE_CMD'),
      codex: detectBinary('codex', 'AGENT_BRIDGE_CODEX_CMD'),
      dsh: detectBinary('dsh', 'AGENT_BRIDGE_DSH_CMD'),
    };
    return Array.from(this.adapters.values())
      .sort((a, b) => a.priority - b.priority)
      .map((a) => {
        const info = a.info();
        const det = info.custom ? detectBinary(info.command) : builtinDetections[a.id];
        return {
          ...info,
          installed: det?.installed ?? false,
          binaryPath: det?.path ?? null,
        };
      });
  }

  getLogs(id, tail = 200) {
    this.get(id);
    const lines = this.logs.get(id) || [];
    return lines.slice(-Math.max(1, Math.min(tail, MAX_LOG_LINES)));
  }

  async stopAll() {
    await Promise.allSettled(Array.from(this.adapters.values()).map((a) => a.stop()));
  }
}
