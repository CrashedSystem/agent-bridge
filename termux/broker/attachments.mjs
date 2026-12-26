// Attachment staging (images & files) in Termux private rundir (`~/.agent-bridge/attachments`).
import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';

const MAX_ATTACHMENT_BYTES = 15 * 1024 * 1024; // 15 MiB

const MIME_TO_EXT = {
  'image/png': '.png',
  'image/jpeg': '.jpg',
  'image/webp': '.webp',
  'image/gif': '.gif',
  'text/plain': '.txt',
  'application/pdf': '.pdf',
};

export class AttachmentStore {
  constructor(rundir) {
    this.dir = path.join(rundir, 'attachments');
    this.index = new Map(); // id -> { id, name, mimeType, size, path, base64? }
  }

  async save({ name, mimeType = 'application/octet-stream', base64 }) {
    if (!base64 || typeof base64 !== 'string') {
      throw Object.assign(new Error('base64 data is required'), { status: 400 });
    }
    const bytes = Buffer.from(base64, 'base64');
    if (bytes.length === 0 || bytes.length > MAX_ATTACHMENT_BYTES) {
      throw Object.assign(new Error('attachment size out of bounds (max 15 MiB)'), { status: 413 });
    }
    await fs.mkdir(this.dir, { recursive: true, mode: 0o700 });
    const id = `att_${crypto.randomUUID()}`;
    const safeName = path.basename(name || `upload${MIME_TO_EXT[mimeType] || '.bin'}`).replace(/[^a-zA-Z0-9._-]/g, '_');
    const filePath = path.join(this.dir, `${id}_${safeName}`);
    await fs.writeFile(filePath, bytes, { mode: 0o600 });

    const meta = {
      id,
      name: safeName,
      mimeType,
      size: bytes.length,
      path: filePath,
    };
    this.index.set(id, meta);
    return meta;
  }

  get(id) {
    return this.index.get(id) || null;
  }

  async resolveMany(ids = []) {
    const out = [];
    for (const id of ids) {
      const meta = this.index.get(id);
      if (!meta) continue;
      try {
        const bytes = await fs.readFile(meta.path);
        out.push({ ...meta, base64: bytes.toString('base64') });
      } catch {}
    }
    return out;
  }
}
