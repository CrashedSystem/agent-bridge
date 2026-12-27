// Bounded session & event store with monotonic sequence numbers, Plan/Todo items,
// attachments, usage metrics, diffs, and rename/delete/model/mode support.
import { EventEmitter } from 'node:events';

const MAX_EVENTS_PER_SESSION = 2000;
const MAX_MESSAGES_PER_SESSION = 400;

export class SessionStore extends EventEmitter {
  constructor() {
    super();
    this.sessions = new Map(); // key = `${engine}:${sessionId}`
    this._globalSeq = 0;
    this._needsParaBreak = new WeakSet();
  }

  keyOf(engine, sessionId) {
    return `${engine}:${sessionId}`;
  }

  upsertSession(engine, sessionId, patch = {}) {
    const key = this.keyOf(engine, sessionId);
    let rec = this.sessions.get(key);
    const now = Date.now();
    if (!rec) {
      rec = {
        key,
        engine,
        id: sessionId,
        title: patch.title || 'New Chat',
        cwd: patch.cwd || process.env.HOME || '/',
        model: patch.model || null,
        mode: patch.mode || 'auto',
        busy: false,
        createdAt: patch.createdAt || now,
        updatedAt: patch.updatedAt || now,
        messages: [],
        events: [],
        commands: [],
        plan: [],
        pendingApprovals: new Map(),
        lastSeq: 0,
        usage: null,
        diff: null,
      };
      this.sessions.set(key, rec);
    }
    if (patch.title !== undefined && patch.title !== '') rec.title = patch.title;
    if (patch.cwd !== undefined) rec.cwd = patch.cwd;
    if (patch.model !== undefined) rec.model = patch.model;
    if (patch.mode !== undefined) rec.mode = patch.mode;
    if (patch.busy !== undefined) rec.busy = patch.busy;
    if (patch.updatedAt !== undefined) rec.updatedAt = patch.updatedAt;
    if (patch.commands !== undefined) rec.commands = patch.commands;
    return rec;
  }

  get(engine, sessionId) {
    return this.sessions.get(this.keyOf(engine, sessionId)) || null;
  }

  delete(engine, sessionId) {
    return this.sessions.delete(this.keyOf(engine, sessionId));
  }

  list(engineFilter = null) {
    const out = [];
    for (const rec of this.sessions.values()) {
      if (engineFilter && rec.engine !== engineFilter) continue;
      out.push(this.summaryOf(rec));
    }
    out.sort((a, b) => b.updatedAt - a.updatedAt);
    return out;
  }

  summaryOf(rec) {
    return {
      key: rec.key,
      engine: rec.engine,
      id: rec.id,
      title: rec.title,
      cwd: rec.cwd,
      model: rec.model,
      mode: rec.mode,
      busy: rec.busy,
      createdAt: rec.createdAt,
      updatedAt: rec.updatedAt,
      lastSeq: rec.lastSeq,
      pendingApprovalCount: rec.pendingApprovals.size,
      usage: rec.usage,
    };
  }

  snapshotOf(rec) {
    return {
      session: this.summaryOf(rec),
      messages: rec.messages,
      commands: rec.commands,
      plan: rec.plan,
      pendingApprovals: Array.from(rec.pendingApprovals.values()),
      diff: rec.diff,
      usage: rec.usage,
      lastSeq: rec.lastSeq,
    };
  }

  hydrateMessages(engine, sessionId, messages, metaPatch = {}, { force = false } = {}) {
    const rec = this.upsertSession(engine, sessionId, metaPatch);
    if (!Array.isArray(messages) || messages.length === 0) return rec;
    if (rec.busy) return rec;
    if (!force && rec.messages.length > 0) return rec;
    rec.messages = messages.slice(-MAX_MESSAGES_PER_SESSION);
    if ((!rec.title || rec.title === 'New Chat' || rec.title === 'Codex Thread' || rec.title === 'DSH Session')) {
      const firstUser = rec.messages.find((m) => m.role === 'user' && m.text && m.text.trim());
      if (firstUser) {
        rec.title = firstUser.text.trim().split('\n')[0].slice(0, 48);
      }
    }
    return rec;
  }

  appendUserMessage(engine, sessionId, { requestId, text, attachments = [] }) {
    const rec = this.upsertSession(engine, sessionId);
    const msg = {
      id: requestId || `u_${Date.now()}_${Math.random().toString(16).slice(2, 8)}`,
      role: 'user',
      text,
      thinking: '',
      tools: [],
      attachments: attachments.map((a) => ({
        id: a.id,
        name: a.name,
        mimeType: a.mimeType,
        size: a.size,
      })),
      status: 'done',
      createdAt: Date.now(),
    };
    if (rec.title === 'New Chat' && text.trim()) {
      rec.title = text.trim().split('\n')[0].slice(0, 48);
    }
    rec.messages.push(msg);
    this._trimMessages(rec);
    rec.updatedAt = Date.now();
    this.emitEvent(engine, sessionId, 'message.user', { message: msg });
    return msg;
  }

  ensureAssistantMessage(rec, turnId) {
    const last = rec.messages[rec.messages.length - 1];
    if (last && last.role === 'assistant' && last.status === 'streaming' && (!turnId || last.turnId === turnId)) {
      return last;
    }
    const msg = {
      id: `a_${Date.now()}_${Math.random().toString(16).slice(2, 8)}`,
      turnId: turnId || null,
      role: 'assistant',
      text: '',
      thinking: '',
      tools: [],
      attachments: [],
      status: 'streaming',
      createdAt: Date.now(),
    };
    rec.messages.push(msg);
    this._trimMessages(rec);
    return msg;
  }

  emitEvent(engine, sessionId, type, data = {}) {
    const rec = this.upsertSession(engine, sessionId);
    const seq = ++this._globalSeq;
    rec.lastSeq = seq;
    rec.updatedAt = Date.now();

    if (type === 'turn.start') {
      rec.busy = true;
      this.ensureAssistantMessage(rec, data.turnId);
    } else if (type === 'text.delta' && data.text) {
      const m = this.ensureAssistantMessage(rec, data.turnId);
      if (this._needsParaBreak.has(m)) {
        this._needsParaBreak.delete(m);
        if (m.text && !m.text.endsWith('\n') && !data.text.startsWith('\n')) {
          m.text += '\n\n';
        }
      }
      m.text += data.text;
    } else if (type === 'thinking.delta' && data.text) {
      const m = this.ensureAssistantMessage(rec, data.turnId);
      m.thinking += data.text;
    } else if (type === 'tool.call') {
      const m = this.ensureAssistantMessage(rec, data.turnId);
      if (m.text && m.text.length > 0) this._needsParaBreak.add(m);
      const existing = m.tools.find((t) => t.callId === data.callId);
      if (existing) {
        if (data.name) existing.name = data.name;
        if (data.title && (data.title !== 'Tool' || !existing.title)) existing.title = data.title;
        if (data.input) existing.input = data.input;
        if (data.output) existing.output = data.output;
        if (data.diff !== undefined && data.diff !== null) existing.diff = data.diff;
        if (data.status) existing.status = data.status;
      } else {
        m.tools.push({
          callId: data.callId || `tool_${Date.now()}`,
          name: data.name || 'tool',
          title: data.title || data.name || 'Tool',
          input: data.input || '',
          output: data.output || '',
          diff: data.diff || null,
          status: data.status || 'running',
        });
      }
    } else if (type === 'tool.update') {
      const m = this.ensureAssistantMessage(rec, data.turnId);
      if (m.text && m.text.length > 0) this._needsParaBreak.add(m);
      let existing = m.tools.find((t) => t.callId === data.callId);
      if (!existing) {
        existing = {
          callId: data.callId || `tool_${Date.now()}`,
          name: data.name || 'tool',
          title: data.title || data.name || 'Tool',
          input: data.input || '',
          output: '',
          diff: null,
          status: 'running',
        };
        m.tools.push(existing);
      }
      if (data.name) existing.name = data.name;
      if (data.title && (data.title !== 'Tool' || !existing.title)) existing.title = data.title;
      if (data.input) existing.input = data.input;
      if (data.outputDelta) existing.output += data.outputDelta;
      if (data.output !== undefined && (data.output !== '' || !existing.output)) existing.output = data.output;
      if (data.diff !== undefined && data.diff !== null) existing.diff = data.diff;
      if (data.status) existing.status = data.status;
    } else if (type === 'approval.request') {
      rec.pendingApprovals.set(data.approvalId, {
        approvalId: data.approvalId,
        engine,
        sessionId,
        title: data.title || 'Approval required',
        toolName: data.toolName || 'tool',
        command: data.command || '',
        diff: data.diff || null,
        options: data.options || [
          { id: 'allow_once', label: 'Allow Once' },
          { id: 'allow_session', label: 'Allow Session' },
          { id: 'deny', label: 'Deny' },
        ],
        createdAt: Date.now(),
      });
    } else if (type === 'approval.resolved') {
      rec.pendingApprovals.delete(data.approvalId);
    } else if (type === 'commands.update' && Array.isArray(data.commands)) {
      rec.commands = data.commands;
    } else if (type === 'plan.update' && Array.isArray(data.items)) {
      rec.plan = data.items;
    } else if (type === 'session.title' && data.title) {
      rec.title = data.title;
    } else if (type === 'usage.update') {
      rec.usage = { ...(rec.usage || {}), ...data };
    } else if (type === 'diff.update') {
      rec.diff = data.diff || null;
    } else if (type === 'turn.end') {
      rec.busy = false;
      const last = rec.messages[rec.messages.length - 1];
      if (last && last.role === 'assistant') {
        this._needsParaBreak.delete(last);
        const endStatus = data.status || 'done';
        if (last.status === 'streaming') {
          last.status = endStatus;
          if (data.error) last.error = data.error;
          if (data.usage) {
            last.usage = data.usage;
            rec.usage = { ...(rec.usage || {}), ...data.usage };
          }
          last.completedAt = Date.now();
        }
        const settledToolStatus =
          endStatus === 'error' ? 'error' : endStatus === 'cancelled' ? 'cancelled' : 'completed';
        for (const t of last.tools) {
          if (t.status === 'running' || t.status === 'in_progress' || t.status === 'pending') {
            t.status = settledToolStatus;
          }
        }
      }
    }

    const envelope = {
      seq,
      type,
      engine,
      sessionId,
      ts: Date.now(),
      data,
    };
    rec.events.push(envelope);
    if (rec.events.length > MAX_EVENTS_PER_SESSION) {
      rec.events.splice(0, rec.events.length - MAX_EVENTS_PER_SESSION);
    }
    this.emit('event', envelope);
    return envelope;
  }

  replayAfter(engine, sessionId, afterSeq = 0) {
    const rec = this.get(engine, sessionId);
    if (!rec) return [];
    return rec.events.filter((e) => e.seq > afterSeq);
  }

  _trimMessages(rec) {
    if (rec.messages.length > MAX_MESSAGES_PER_SESSION) {
      rec.messages.splice(0, rec.messages.length - MAX_MESSAGES_PER_SESSION);
    }
  }
}
