// Workspace filesystem explorer & @mention file search + safe path resolution.
import fs from 'node:fs/promises';
import path from 'node:path';

const IGNORE_DIRS = new Set(['.git', 'node_modules', '.dart_tool', 'build', '.gradle', '__pycache__', 'dist', '.next']);
const MAX_READ_BYTES = 256 * 1024; // 256 KiB preview cap

export function safeResolve(root, rel = '.') {
  const base = path.resolve(root || process.env.HOME || '/');
  const target = path.resolve(base, rel || '.');
  if (target !== base && !target.startsWith(base + path.sep)) {
    throw Object.assign(new Error('path escapes workspace root'), { status: 403 });
  }
  return { base, target };
}

export async function listDirectory(root, rel = '.') {
  const { base, target } = safeResolve(root, rel);
  const dirents = await fs.readdir(target, { withFileTypes: true });
  const entries = [];
  for (const d of dirents) {
    if (d.name === '.' || d.name === '..') continue;
    const full = path.join(target, d.name);
    let size = 0;
    let mtimeMs = 0;
    try {
      const st = await fs.stat(full);
      size = st.size;
      mtimeMs = Math.floor(st.mtimeMs);
    } catch {}
    entries.push({
      name: d.name,
      path: path.relative(base, full),
      isDir: d.isDirectory(),
      size,
      mtimeMs,
    });
  }
  entries.sort((a, b) => (a.isDir === b.isDir ? a.name.localeCompare(b.name) : a.isDir ? -1 : 1));
  return { root: base, rel: path.relative(base, target) || '.', entries };
}

export async function readWorkspaceFile(root, rel) {
  if (!rel) throw Object.assign(new Error('path is required'), { status: 400 });
  const { base, target } = safeResolve(root, rel);
  const st = await fs.stat(target);
  if (st.isDirectory()) throw Object.assign(new Error('cannot read directory'), { status: 400 });

  const fh = await fs.open(target, 'r');
  try {
    const readLen = Math.min(st.size, MAX_READ_BYTES);
    const buf = Buffer.alloc(readLen);
    await fh.read(buf, 0, readLen, 0);
    // Simple binary check (NUL byte in first 4 KiB)
    const sample = buf.subarray(0, Math.min(buf.length, 4096));
    const isBinary = sample.includes(0);
    return {
      root: base,
      path: path.relative(base, target),
      size: st.size,
      truncated: st.size > MAX_READ_BYTES,
      isBinary,
      content: isBinary ? '' : buf.toString('utf8'),
    };
  } finally {
    await fh.close();
  }
}

export async function searchWorkspaceFiles(root, query = '', limit = 40) {
  const base = path.resolve(root || process.env.HOME || '/');
  const q = query.trim().toLowerCase();
  const matches = [];
  const maxWalk = 1500;
  let visited = 0;

  async function walk(dir, depth) {
    if (depth > 5 || visited >= maxWalk || matches.length >= limit) return;
    let dirents;
    try {
      dirents = await fs.readdir(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const d of dirents) {
      if (visited >= maxWalk || matches.length >= limit) break;
      if (IGNORE_DIRS.has(d.name)) continue;
      visited++;
      const full = path.join(dir, d.name);
      const rel = path.relative(base, full);
      if (d.isDirectory()) {
        await walk(full, depth + 1);
      } else if (!q || rel.toLowerCase().includes(q)) {
        matches.push({ name: d.name, path: rel });
      }
    }
  }

  await walk(base, 0);
  return { root: base, query, files: matches };
}
