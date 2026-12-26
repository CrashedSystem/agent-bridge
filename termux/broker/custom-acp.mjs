// Custom ACP agent registry (`~/.agent-bridge/custom-acp.json`) — allows adding
// Claude Code (`claude-agent-acp`), Agy (`agy acp`), Pi (`pi-acp`), Gemini CLI, etc.
// directly from the Flutter UI without editing scripts.
import fs from 'node:fs';
import path from 'node:path';
import { OpenCodeAdapter } from './adapters/opencode.mjs';

export class GenericAcpAdapter extends OpenCodeAdapter {
  constructor({ id, name, command, args = [], priority = 10, store, log }) {
    super({ store, log });
    this.id = id;
    this.name = name;
    this.priority = priority;
    this._customCmd = command;
    this._customArgs = args;
  }

  info() {
    return {
      ...super.info(),
      custom: true,
      command: this._customCmd,
      args: this._customArgs,
    };
  }

  _commandSpec() {
    return { cmd: this._customCmd, args: this._customArgs };
  }
}

export class CustomAcpRegistry {
  constructor(rundir) {
    this.file = path.join(rundir, 'custom-acp.json');
  }

  list() {
    try {
      const raw = JSON.parse(fs.readFileSync(this.file, 'utf8'));
      return Array.isArray(raw) ? raw : [];
    } catch {
      return [];
    }
  }

  save(entries) {
    fs.mkdirSync(path.dirname(this.file), { recursive: true, mode: 0o700 });
    const tmp = `${this.file}.${process.pid}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(entries, null, 2) + '\n', { mode: 0o600 });
    fs.renameSync(tmp, this.file);
  }

  add({ key, name, command, args = [] }) {
    const cleanKey = String(key || '')
      .trim()
      .toLowerCase()
      .replace(/[^a-z0-9_-]/g, '');
    if (!cleanKey) throw Object.assign(new Error('valid key is required (a-z, 0-9, -, _)'), { status: 400 });
    if (!command || !String(command).trim()) {
      throw Object.assign(new Error('command is required'), { status: 400 });
    }
    const id = `acp_${cleanKey}`;
    const entries = this.list().filter((e) => e.id !== id);
    const spec = {
      id,
      key: cleanKey,
      name: String(name || cleanKey).trim(),
      command: String(command).trim(),
      args: Array.isArray(args) ? args.map(String) : String(args || '').split(/\s+/).filter(Boolean),
    };
    entries.push(spec);
    this.save(entries);
    return spec;
  }

  remove(id) {
    const before = this.list();
    const after = before.filter((e) => e.id !== id && e.key !== id);
    this.save(after);
    return before.length !== after.length;
  }
}
