// Newline-delimited JSON-RPC 2.0 over stdio transport.
// Used by both OpenCode (`opencode acp`) and Codex (`codex app-server`).
import { EventEmitter } from 'node:events';

export class StdioJsonRpc extends EventEmitter {
  constructor(child, { omitJsonRpcHeader = false, maxLineBytes = 16 * 1024 * 1024 } = {}) {
    super();
    this.child = child;
    this.omitJsonRpcHeader = omitJsonRpcHeader;
    this.maxLineBytes = maxLineBytes;
    this._nextId = 1;
    this._pending = new Map();
    this._buf = '';
    this._closed = false;

    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk) => this._onChunk(chunk));
    child.on('exit', (code, signal) => this._onClose(new Error(`process exited (code=${code}, signal=${signal})`)));
    child.on('error', (err) => this._onClose(err));
  }

  request(method, params, { timeoutMs = 60_000 } = {}) {
    if (this._closed) return Promise.reject(new Error('JSON-RPC transport closed'));
    const id = this._nextId++;
    const frame = this.omitJsonRpcHeader
      ? { id, method, ...(params !== undefined ? { params } : {}) }
      : { jsonrpc: '2.0', id, method, ...(params !== undefined ? { params } : {}) };

    return new Promise((resolve, reject) => {
      const timer =
        timeoutMs > 0
          ? setTimeout(() => {
              this._pending.delete(id);
              reject(new Error(`JSON-RPC timeout on ${method}`));
            }, timeoutMs)
          : null;
      timer?.unref?.();
      this._pending.set(id, { resolve, reject, timer, method });
      this._write(frame);
    });
  }

  notify(method, params) {
    if (this._closed) return;
    const frame = this.omitJsonRpcHeader
      ? { method, ...(params !== undefined ? { params } : {}) }
      : { jsonrpc: '2.0', method, ...(params !== undefined ? { params } : {}) };
    this._write(frame);
  }

  respond(id, result) {
    if (this._closed) return;
    const frame = this.omitJsonRpcHeader
      ? { id, result }
      : { jsonrpc: '2.0', id, result };
    this._write(frame);
  }

  respondError(id, code, message) {
    if (this._closed) return;
    const frame = this.omitJsonRpcHeader
      ? { id, error: { code, message } }
      : { jsonrpc: '2.0', id, error: { code, message } };
    this._write(frame);
  }

  _write(obj) {
    try {
      this.child.stdin.write(JSON.stringify(obj) + '\n');
    } catch (err) {
      this._onClose(err);
    }
  }

  _onChunk(chunk) {
    this._buf += chunk;
    if (this._buf.length > this.maxLineBytes) {
      this.emit('stderr', `[jsonrpc] dropped oversized buffer (${this._buf.length} bytes)`);
      this._buf = '';
      return;
    }
    let idx;
    while ((idx = this._buf.indexOf('\n')) !== -1) {
      const line = this._buf.slice(0, idx).replace(/\r$/, '').trim();
      this._buf = this._buf.slice(idx + 1);
      if (!line) continue;
      let msg;
      try {
        msg = JSON.parse(line);
      } catch {
        this.emit('nonjson', line);
        continue;
      }
      this._dispatch(msg);
    }
  }

  _dispatch(msg) {
    if (!msg || typeof msg !== 'object') return;
    const hasId = msg.id !== undefined && msg.id !== null;
    const hasMethod = typeof msg.method === 'string';

    if (hasId && !hasMethod) {
      const pending = this._pending.get(msg.id);
      if (!pending) return;
      this._pending.delete(msg.id);
      if (pending.timer) clearTimeout(pending.timer);
      if (msg.error) {
        const err = new Error(msg.error.message || JSON.stringify(msg.error));
        err.code = msg.error.code;
        err.data = msg.error.data;
        pending.reject(err);
      } else {
        pending.resolve(msg.result);
      }
      return;
    }

    if (hasId && hasMethod) {
      this.emit('request', msg.id, msg.method, msg.params ?? {});
      return;
    }

    if (hasMethod) {
      this.emit('notification', msg.method, msg.params ?? {});
    }
  }

  _onClose(err) {
    if (this._closed) return;
    this._closed = true;
    for (const [, p] of this._pending) {
      if (p.timer) clearTimeout(p.timer);
      p.reject(err);
    }
    this._pending.clear();
    this.emit('close', err);
  }
}
