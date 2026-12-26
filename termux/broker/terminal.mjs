// Lightweight in-app Termux shell command runner (`/v1/terminal/exec`).
// Lets users run git, pkg, opencode auth, codex login, tests, etc. directly inside the Flutter UI.
import { spawn } from 'node:child_process';
import os from 'node:os';

const MAX_OUTPUT = 256 * 1024;

export function runShellCommand({ command, cwd, timeoutMs = 60_000 }) {
  if (!command || !String(command).trim()) {
    return Promise.reject(Object.assign(new Error('command is required'), { status: 400 }));
  }
  const targetCwd = cwd || process.env.AGENT_BRIDGE_CWD || os.homedir();
  const shell = process.env.SHELL || '/bin/sh';

  return new Promise((resolve) => {
    const startedAt = Date.now();
    const child = spawn(shell, ['-lc', String(command)], {
      cwd: targetCwd,
      env: { ...process.env },
      stdio: ['ignore', 'pipe', 'pipe'],
    });

    let stdout = '';
    let stderr = '';
    let timedOut = false;

    const append = (cur, chunk) => {
      if (cur.length >= MAX_OUTPUT) return cur;
      return cur + chunk.slice(0, MAX_OUTPUT - cur.length);
    };

    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', (c) => {
      stdout = append(stdout, c);
    });
    child.stderr.on('data', (c) => {
      stderr = append(stderr, c);
    });

    const timer = setTimeout(() => {
      timedOut = true;
      try {
        child.kill('SIGTERM');
      } catch {}
    }, Math.min(Math.max(timeoutMs, 1000), 180_000));
    timer.unref?.();

    child.on('close', (code, signal) => {
      clearTimeout(timer);
      resolve({
        exitCode: code ?? (timedOut ? 124 : -1),
        signal: signal || null,
        timedOut,
        durationMs: Date.now() - startedAt,
        cwd: targetCwd,
        stdout,
        stderr,
      });
    });

    child.on('error', (err) => {
      clearTimeout(timer);
      resolve({
        exitCode: -1,
        signal: null,
        timedOut: false,
        durationMs: Date.now() - startedAt,
        cwd: targetCwd,
        stdout,
        stderr: stderr + err.message,
      });
    });
  });
}
