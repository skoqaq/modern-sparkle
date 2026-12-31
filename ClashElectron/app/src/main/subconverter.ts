import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { spawn, type ChildProcess } from 'node:child_process';
import type { SubconverterStatus } from '@shared/types';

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

function pingVersion(port: number): Promise<boolean> {
  return new Promise((resolve) => {
    const req = http.get(`http://127.0.0.1:${port}/version`, { timeout: 600 }, (res) => {
      res.resume();
      resolve(res.statusCode === 200);
    });
    req.on('error', () => resolve(false));
    req.on('timeout', () => {
      req.destroy();
      resolve(false);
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
    const work = fs.mkdtempSync(path.join(baseTmp, 'cfw-subconverter-'));
    this.workDir = work;
    try {
      const port = await freePort();
      if (this.workDir !== work) throw new Error('Subconverter startup cancelled.');
      this.prepareCopy(found.dir, work, port);
      return await this.startWorker(work, port);
    } catch (err) {
      if (this.workDir === work) this.stop();
      throw err;
    }
  }

  private prepareCopy(src: string, work: string, port: number): void {
    fs.cpSync(fs.realpathSync(src), work, { recursive: true, dereference: true });
    const prefPath = path.join(work, 'pref.toml');
    let pref = fs.readFileSync(prefPath, 'utf8');
    const portKey = /^[ \t]*port[ \t]*=[ \t]*\d+/m;
    const listenKey = /^[ \t]*listen[ \t]*=[ \t]*("[^"\r\n]*"|'[^'\r\n]*')/m;
    const tokenKey = /^[ \t]*api_access_token[ \t]*=[ \t]*"[^"\r\n]*"/m;
    if (!portKey.test(pref) || !listenKey.test(pref) || !tokenKey.test(pref)) {
      throw new Error('pref.toml requires listen, port and api_access_token entries.');
    }
    pref = pref.replace(portKey, `port = ${port}`);
    pref = pref.replace(listenKey, 'listen = "127.0.0.1"');
    pref = pref.replace(tokenKey, `api_access_token = "${crypto.randomBytes(16).toString('hex')}"`);
    fs.writeFileSync(prefPath, pref, 'utf8');

    const webDir = path.join(work, 'web');
    if (fs.existsSync(webDir)) {
      const cfg = `window.__SUB_WEB_CONFIG__ = { VITE_SUBCONVERTER_DEFAULT_BACKEND: "http://127.0.0.1:${port}/sub?", VITE_MYURLS_API: "", VITE_CONFIG_UPLOAD_API: "" };\n`;
      fs.writeFileSync(path.join(webDir, 'config.js'), cfg, 'utf8');
    }
  }

  private async startWorker(work: string, port: number): Promise<SubconverterStatus> {
    const exeName = process.platform === 'win32' ? 'subconverter.exe' : 'subconverter';
    const child = spawn(path.join(work, exeName), [], {
      cwd: work,
      windowsHide: true,
      stdio: 'ignore',
    });
    this.proc = child;
    let spawnError: Error | undefined;
    child.once('error', (err) => {
      spawnError = err;
    });
    child.once('close', () => {
      if (this.proc === child) {
        this.proc = null;
        this.activePort = 0;
        this.workDir = '';
      }
      cleanWorkDir(work);
    });

    for (let i = 0; i < 30; i++) {
      const ready = await pingVersion(port);
      if (spawnError) throw spawnError;
      if (child.exitCode !== null || child.signalCode) {
        throw new Error(`subconverter exited early (${child.exitCode ?? child.signalCode}).`);
      }
      if (this.proc !== child) throw new Error('Subconverter startup cancelled.');
      if (ready) {
        this.activePort = port;
        return this.status();
      }
      await new Promise((r) => setTimeout(r, 150));
    }
    throw new Error('subconverter startup timed out.');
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
