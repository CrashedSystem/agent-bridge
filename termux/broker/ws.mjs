// Minimal zero-dependency RFC 6455 WebSocket server for Node.js 22+.
// Includes per-client outbound byte-budget backpressure (inspired by ftermd-rs):
// a frozen background phone app stops reading, so dropping only the stalled WS
// protects the broker and keeps all agent sessions alive.
import crypto from 'node:crypto';
import { EventEmitter } from 'node:events';

const WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
const DEFAULT_MAX_OUTBUF = 4 * 1024 * 1024; // 4 MiB per client
const DEFAULT_MAX_FRAME = 8 * 1024 * 1024; // 8 MiB inbound frame cap

export class WsClient extends EventEmitter {
  constructor(socket, { maxOutbuf = DEFAULT_MAX_OUTBUF, maxFrame = DEFAULT_MAX_FRAME } = {}) {
    super();
    this.socket = socket;
    this.maxOutbuf = maxOutbuf;
    this.maxFrame = maxFrame;
    this.closed = false;
    this._buf = Buffer.alloc(0);
    this._fragOpcode = 0;
    this._fragParts = [];
    this._fragLen = 0;

    socket.setNoDelay(true);
    socket.on('data', (chunk) => this._onData(chunk));
    socket.on('end', () => this._markClosed(1000, 'eof'));
    socket.on('close', () => this._markClosed(1006, 'closed'));
    socket.on('error', () => this._markClosed(1006, 'error'));
  }

  sendText(text) {
    if (this.closed) return false;
    const payload = Buffer.from(text, 'utf8');
    return this._sendFrame(0x1, payload);
  }

  sendJson(obj) {
    return this.sendText(JSON.stringify(obj));
  }

  ping(payload = Buffer.alloc(0)) {
    if (this.closed) return false;
    return this._sendFrame(0x9, payload);
  }

  close(code = 1000, reason = '') {
    if (this.closed) return;
    const reasonBuf = Buffer.from(reason, 'utf8').subarray(0, 123);
    const body = Buffer.alloc(2 + reasonBuf.length);
    body.writeUInt16BE(code, 0);
    reasonBuf.copy(body, 2);
    this._sendFrame(0x8, body);
    this._markClosed(code, reason);
    try {
      this.socket.end();
    } catch {}
  }

  _sendFrame(opcode, payload) {
    if (this.closed || this.socket.destroyed) return false;
    if (this.socket.writableLength + payload.length > this.maxOutbuf) {
      // Drop slow client immediately; agent sessions remain alive.
      this.emit('backpressure');
      this._markClosed(1008, 'slow client');
      this.socket.destroy();
      return false;
    }
    const len = payload.length;
    let header;
    if (len < 126) {
      header = Buffer.alloc(2);
      header[0] = 0x80 | opcode;
      header[1] = len;
    } else if (len < 65536) {
      header = Buffer.alloc(4);
      header[0] = 0x80 | opcode;
      header[1] = 126;
      header.writeUInt16BE(len, 2);
    } else {
      header = Buffer.alloc(10);
      header[0] = 0x80 | opcode;
      header[1] = 127;
      header.writeBigUInt64BE(BigInt(len), 2);
    }
    try {
      this.socket.write(Buffer.concat([header, payload]));
      return true;
    } catch {
      this._markClosed(1006, 'write failed');
      return false;
    }
  }

  _onData(chunk) {
    if (this.closed) return;
    this._buf = this._buf.length ? Buffer.concat([this._buf, chunk]) : chunk;

    while (this._buf.length >= 2) {
      const b0 = this._buf[0];
      const b1 = this._buf[1];
      const fin = (b0 & 0x80) !== 0;
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let payloadLen = b1 & 0x7f;
      let offset = 2;

      if (payloadLen === 126) {
        if (this._buf.length < 4) return;
        payloadLen = this._buf.readUInt16BE(2);
        offset = 4;
      } else if (payloadLen === 127) {
        if (this._buf.length < 10) return;
        const big = this._buf.readBigUInt64BE(2);
        if (big > BigInt(this.maxFrame)) {
          this.close(1009, 'frame too large');
          return;
        }
        payloadLen = Number(big);
        offset = 10;
      }

      if (payloadLen > this.maxFrame) {
        this.close(1009, 'frame too large');
        return;
      }

      if (!masked) {
        // RFC 6455 §5.1: client-to-server frames MUST be masked.
        this.close(1002, 'unmasked client frame');
        return;
      }

      const frameSize = offset + 4 + payloadLen;
      if (this._buf.length < frameSize) return;

      const maskKey = this._buf.subarray(offset, offset + 4);
      const raw = Buffer.from(this._buf.subarray(offset + 4, frameSize));
      this._buf = this._buf.subarray(frameSize);

      for (let i = 0; i < raw.length; i++) {
        raw[i] ^= maskKey[i & 3];
      }

      if (opcode === 0x8) {
        this.close(1000, 'bye');
        return;
      }
      if (opcode === 0x9) {
        this._sendFrame(0xa, raw);
        continue;
      }
      if (opcode === 0xa) {
        this.emit('pong', raw);
        continue;
      }

      if (opcode === 0x0) {
        if (!this._fragOpcode) {
          this.close(1002, 'unexpected continuation');
          return;
        }
        this._fragLen += raw.length;
        if (this._fragLen > this.maxFrame) {
          this.close(1009, 'message too large');
          return;
        }
        this._fragParts.push(raw);
        if (fin) {
          const full = Buffer.concat(this._fragParts);
          const op = this._fragOpcode;
          this._fragOpcode = 0;
          this._fragParts = [];
          this._fragLen = 0;
          if (op === 0x1) this.emit('message', full.toString('utf8'));
        }
      } else if (opcode === 0x1 || opcode === 0x2) {
        if (fin) {
          if (opcode === 0x1) this.emit('message', raw.toString('utf8'));
        } else {
          this._fragOpcode = opcode;
          this._fragParts = [raw];
          this._fragLen = raw.length;
        }
      }
    }
  }

  _markClosed(code, reason) {
    if (this.closed) return;
    this.closed = true;
    this.emit('close', code, reason);
  }
}

export function acceptWebSocket(req, socket, head, opts) {
  const key = req.headers['sec-websocket-key'];
  if (!key || typeof key !== 'string') {
    socket.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n');
    return null;
  }
  const accept = crypto
    .createHash('sha1')
    .update(key + WS_GUID)
    .digest('base64');

  socket.write(
    'HTTP/1.1 101 Switching Protocols\r\n' +
      'Upgrade: websocket\r\n' +
      'Connection: Upgrade\r\n' +
      `Sec-WebSocket-Accept: ${accept}\r\n\r\n`,
  );

  const client = new WsClient(socket, opts);
  if (head && head.length) {
    client._onData(head);
  }
  return client;
}
