import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { spawn, type ChildProcess } from 'node:child_process';
import type { SubconverterStatus } from '@shared/types';
import {
  isLoopbackPortFree,
  listLoopbackListenerPids,
  strongRandomSecret,
} from './mihomo';

const MAX_SUBCONVERTER_ATTEMPTS = 5;

class SubconverterConflictError extends Error {
  constructor(port: number) {
    super(`subconverter loopback port ${port} is owned by another process.`);
    this.name = 'SubconverterConflictError';
  }
}

function candidateDirs(resourcesPath?: string): string[] {
  const exeDir = path.dirname(process.execPath);
  return [
    process.env.CFW_SUBCONVERTER_DIR || '',
    resourcesPath ? path.join(resourcesPath, 'subconverter') : '',
    path.join(exeDir, 'subconverter'),
    path.join(exeDir, '..', 'subconverter'),
    process.env.ProgramFiles ? path.join(process.env.ProgramFiles, 'CFW Subconverter') : '',
    '/opt/cfw-subconverter',
  ].filter(Boolean);
}

function findBinary(dir: string): string | null {
  const exe = path.join(dir, process.platform === 'win32' ? 'subconverter.exe' : 'subconverter');
  return fs.existsSync(exe) && fs.existsSync(path.join(dir, 'pref.toml')) ? exe : null;
}

function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.unref();
    srv.on('error', reject);
    srv.listen(0, '127.0.0.1', () => {
      const addr = srv.address();
      const port = addr && typeof addr === 'object' ? addr.port : 0;
      srv.close(() => resolve(port));
    });
  });
}

function httpGetText(
  port: number,
  pathAndQuery: string,
  timeoutMs: number,
): Promise<{ status: number; body: string }> {
  return new Promise((resolve, reject) => {
    const req = http.get(
      `http://127.0.0.1:${port}${pathAndQuery}`,
      { timeout: timeoutMs },
      (res) => {
        const chunks: Buffer[] = [];
        let total = 0;
        res.on('data', (chunk: Buffer) => {
          total += chunk.length;
          if (total <= 64 * 1024) chunks.push(chunk);
        });
        res.on('end', () => {
          resolve({
            status: res.statusCode ?? 0,
            body: Buffer.concat(chunks).toString('utf8'),
          });
        });
      },
    );
    req.on('error', reject);
    req.on('timeout', () => {
      req.destroy(new Error('subconverter request timed out'));
    });
  });
}

export async function authenticateSubconverter(
  port: number,
  token: string,
): Promise<{ ok: boolean; retryable: boolean; error?: string }> {
  try {
    const res = await httpGetText(
      port,
      `/flushcache?token=${encodeURIComponent(token)}`,
      800,
    );
    if (res.status === 200 && res.body.trim() === 'done') return { ok: true, retryable: false };
    if (res.status === 403 || res.status === 401) {
      return { ok: false, retryable: false, error: 'subconverter rejected authentication token' };
    }
    if (res.status === 404) {
      return {
        ok: false,
        retryable: false,
        error: 'subconverter does not support authenticated handshake',
      };
    }
    return {
      ok: false,
      retryable: false,
      error: `subconverter authentication handshake failed (HTTP ${res.status})`,
    };
  } catch {
    return { ok: false, retryable: true };
  }
}

function pingVersion(port: number): Promise<boolean> {
  return httpGetText(port, '/version', 800)
    .then((res) => res.status === 200)
    .catch(() => false);
}

function waitForExit(child: ChildProcess, timeoutMs: number): Promise<void> {
  if (child.exitCode !== null || child.signalCode !== null) return Promise.resolve();
  return new Promise((resolve) => {
    const timer = setTimeout(resolve, timeoutMs);
    child.once('exit', () => {
      clearTimeout(timer);
      resolve();
    });
  });
}

function cleanWorkDir(dir: string): void {
  if (!dir) return;
  try {
    fs.rmSync(dir, { recursive: true, force: true });
  } catch {
    // ignore cleanup error
  }
}

export class SubconverterController {
  private proc: ChildProcess | null = null;
  private activePort = 0;
  private workDir = '';
  private starting: Promise<SubconverterStatus> | null = null;

  constructor(private readonly resourcesPath = '') {}

  discover(): { dir: string; bin: string } | null {
    for (const dir of candidateDirs(this.resourcesPath)) {
      const bin = findBinary(dir);
      if (bin) return { dir, bin };
    }
    return null;
  }

  status(): SubconverterStatus {
    const found = this.discover();
    const running = Boolean(
      this.proc && this.proc.exitCode === null && !this.proc.killed && this.activePort > 0,
    );
    return {
      available: Boolean(found),
      running,
      url: running ? `http://127.0.0.1:${this.activePort}/` : '',
      dir: found?.dir ?? '',
    };
  }

  start(userDataDir?: string): Promise<SubconverterStatus> {
    if (!this.starting) {
      this.starting = this.launch(userDataDir).finally(() => {
        this.starting = null;
      });
    }
    return this.starting;
  }

  private async launch(userDataDir?: string): Promise<SubconverterStatus> {
    const cur = this.status();
    if (cur.running) return cur;

    const found = this.discover();
    if (!found) throw new Error('Subconverter assets are unavailable.');

    const baseTmp = userDataDir && fs.existsSync(userDataDir) ? userDataDir : os.tmpdir();
    let lastError: unknown;
    for (let attempt = 1; attempt <= MAX_SUBCONVERTER_ATTEMPTS; attempt++) {
      const work = fs.mkdtempSync(path.join(baseTmp, 'cfw-subconverter-'));
      this.workDir = work;
      try {
        const port = await freePort();
        if (this.workDir !== work) throw new Error('Subconverter startup cancelled.');
        const free = await isLoopbackPortFree(port);
        if (!free) throw new SubconverterConflictError(port);
        const token = strongRandomSecret();
        this.prepareCopy(found.dir, work, port, token);
        return await this.startWorker(work, port, token);
      } catch (err) {
        lastError = err;
        if (this.proc) {
          const child = this.proc;
          this.proc = null;
          this.activePort = 0;
          if (child.exitCode === null && !child.killed) {
            try {
              child.kill();
            } catch {
              // ignore
            }
            await waitForExit(child, 1000);
          }
        }
        if (this.workDir === work) this.workDir = '';
        cleanWorkDir(work);
        if (err instanceof SubconverterConflictError && attempt < MAX_SUBCONVERTER_ATTEMPTS) {
          continue;
        }
        throw err;
      }
    }
    throw lastError instanceof Error ? lastError : new Error(String(lastError));
  }

  private prepareCopy(src: string, work: string, port: number, token: string): void {
    fs.cpSync(fs.realpathSync(src), work, { recursive: true, dereference: true });
    const prefPath = path.join(work, 'pref.toml');
    let pref = fs.readFileSync(prefPath, 'utf8');
    const portKey = /^[ \t]*port[ \t]*=[ \t]*\d+/m;
    const listenKey = /^[ \t]*listen[ \t]*=[ \t]*("[^"\r\n]*"|'[^'\r\n]*')/m;
    const tokenKey = /^[ \t]*api_access_token[ \t]*=[ \t]*"[^"\r\n]*"/m;
    const apiModeKey = /^[ \t]*api_mode[ \t]*=[ \t]*(?:true|false)[ \t]*$/m;
    if (!portKey.test(pref) || !listenKey.test(pref) || !tokenKey.test(pref) || !apiModeKey.test(pref)) {
      throw new Error('pref.toml requires listen, port, api_access_token and api_mode entries.');
    }
    pref = pref.replace(portKey, `port = ${port}`);
    pref = pref.replace(listenKey, 'listen = "127.0.0.1"');
    pref = pref.replace(tokenKey, `api_access_token = "${token}"`);
    // api_mode=false registers unauthenticated /get and /getlocal endpoints.
    pref = pref.replace(apiModeKey, 'api_mode = true');
    pref = pref.replace(
      /^([ \t]*managed_config_prefix[ \t]*=[ \t]*")http:\/\/127\.0\.0\.1:\d+(")/m,
      `$1http://127.0.0.1:${port}$2`,
    );
    fs.writeFileSync(prefPath, pref, 'utf8');

    const webDir = path.join(work, 'web');
    if (fs.existsSync(webDir)) {
      const cfg = `window.__SUB_WEB_CONFIG__ = { VITE_SUBCONVERTER_DEFAULT_BACKEND: "http://127.0.0.1:${port}/sub?", VITE_MYURLS_API: "", VITE_CONFIG_UPLOAD_API: "" };\n`;
      fs.writeFileSync(path.join(webDir, 'config.js'), cfg, 'utf8');
    }
  }

  private async startWorker(
    work: string,
    port: number,
    token: string,
  ): Promise<SubconverterStatus> {
    const exeName = process.platform === 'win32' ? 'subconverter.exe' : 'subconverter';
    const child = spawn(path.join(work, exeName), [], {
      cwd: work,
      windowsHide: true,
      stdio: 'ignore',
    });
    this.proc = child;
    const childPid = child.pid;
    let spawnError: Error | undefined;
    child.once('error', (err) => {
      spawnError = err;
    });
    let resolveExit: (() => void) | null = null;
    const exitSignal = new Promise<void>((resolve) => {
      resolveExit = resolve;
    });
    child.once('exit', () => {
      resolveExit?.();
      if (this.proc === child) {
        this.proc = null;
        this.activePort = 0;
        if (this.workDir === work) this.workDir = '';
      }
      cleanWorkDir(work);
    });

    const fail = async (err: unknown): Promise<never> => {
      if (this.proc === child) {
        this.proc = null;
        this.activePort = 0;
        if (this.workDir === work) this.workDir = '';
      }
      if (child.exitCode === null && !child.killed) {
        try {
          child.kill();
        } catch {
          // ignore
        }
        await waitForExit(child, 1000);
      }
      cleanWorkDir(work);
      throw err;
    };

    for (let i = 0; i < 30; i++) {
      if (spawnError) return fail(spawnError);
      if (child.exitCode !== null || child.signalCode) {
        const pids: number[] = await listLoopbackListenerPids(port).catch(() => [] as number[]);
        if (pids.length > 0 && (childPid === undefined || !pids.includes(childPid))) {
          return fail(new SubconverterConflictError(port));
        }
        return fail(
          new Error(`subconverter exited early (${child.exitCode ?? child.signalCode}).`),
        );
      }
      if (this.proc !== child) return fail(new Error('Subconverter startup cancelled.'));
      let pids: number[];
      try {
        pids = await listLoopbackListenerPids(port);
      } catch (err) {
        return fail(err instanceof Error ? err : new Error(String(err)));
      }
      if (pids.length > 1 || (pids.length === 1 && pids[0] !== childPid)) {
        return fail(new SubconverterConflictError(port));
      }
      if (pids.length === 1 && pids[0] === childPid) {
        const auth = await authenticateSubconverter(port, token);
        if (!auth.ok) {
          if (auth.retryable) {
            await Promise.race([
              exitSignal,
              new Promise((resolve) => setTimeout(resolve, 100)),
            ]);
            continue;
          }
          return fail(new Error(auth.error ?? 'subconverter authentication failed'));
        }
        const versionReady = await pingVersion(port);
        if (spawnError) return fail(spawnError);
        if (child.exitCode !== null || child.signalCode) {
          return fail(
            new Error(`subconverter exited early (${child.exitCode ?? child.signalCode}).`),
          );
        }
        if (this.proc !== child) return fail(new Error('Subconverter startup cancelled.'));
        if (versionReady) {
          // Re-verify listener ownership immediately after the authenticated
          // handshake: an impostor that answered HTTP 200 during the race is
          // rejected here before the port is reported ready. Node's http
          // client never follows redirects, so the token cannot leak to
          // another origin mid-handshake.
          const after = await listLoopbackListenerPids(port).catch(() => [] as number[]);
          if (after.length !== 1 || after[0] !== childPid) {
            return fail(new SubconverterConflictError(port));
          }
          this.activePort = port;
          return this.status();
        }
      }
      await Promise.race([
        exitSignal,
        new Promise((resolve) => setTimeout(resolve, i < 4 ? 50 : 150)),
      ]);
    }
    return fail(new Error('subconverter startup timed out.'));
  }

  stop(): SubconverterStatus {
    if (this.proc && this.proc.exitCode === null && !this.proc.killed) {
      try {
        this.proc.kill();
      } catch {
        // ignore
      }
    }
    this.proc = null;
    this.activePort = 0;
    cleanWorkDir(this.workDir);
    this.workDir = '';
    return this.status();
  }
}
