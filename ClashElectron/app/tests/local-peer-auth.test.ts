import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { spawn, type ChildProcess } from 'node:child_process';
import { describe, expect, it } from 'vitest';
import {
  ControllerPortConflictError,
  MihomoController,
  isPeerResetError,
  parseNetstatListenerPids,
  parseProcNetTcpListenerInodes,
} from '../src/main/mihomo';
import { authenticateSubconverter } from '../src/main/subconverter';

function spawnMockPeer(
  version: string,
  recordPath?: string,
): Promise<{ child: ChildProcess; port: number }> {
  const script = `
    const http = require('node:http');
    const fs = require('node:fs');
    const version = process.env.MOCK_VERSION || 'v0.0.0';
    const recordPath = process.env.MOCK_RECORD || '';
    const server = http.createServer((req, res) => {
      if (recordPath) {
        fs.appendFileSync(recordPath, JSON.stringify({ path: req.url, auth: req.headers.authorization || '' }) + '\\n');
      }
      if (req.url === '/version') {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ meta: true, version }));
        return;
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true, auth: req.headers.authorization || '' }));
    });
    server.listen(0, '127.0.0.1', () => {
      process.stdout.write(String(server.address().port) + '\\n');
    });
  `;
  const child = spawn(process.execPath, ['-e', script], {
    env: { ...process.env, MOCK_VERSION: version, MOCK_RECORD: recordPath ?? '' },
    stdio: ['ignore', 'pipe', 'pipe'],
    windowsHide: true,
  });
  return new Promise((resolve, reject) => {
    let buf = '';
    const timer = setTimeout(() => reject(new Error('mock peer did not report its port')), 5000);
    child.stdout?.setEncoding('utf8');
    child.stdout?.on('data', (chunk: string) => {
      buf += chunk;
      const line = buf.split(/\r?\n/)[0];
      if (buf.includes('\n') && line && /^\d+$/.test(line.trim())) {
        clearTimeout(timer);
        resolve({ child, port: Number(line.trim()) });
      }
    });
    child.once('error', (err) => {
      clearTimeout(timer);
      reject(err);
    });
    child.once('exit', (code) => {
      if (code !== null && !buf.includes('\n')) {
        clearTimeout(timer);
        reject(new Error(`mock peer exited early (${code})`));
      }
    });
  });
}

async function killChild(child: ChildProcess): Promise<void> {
  if (child.exitCode !== null || child.signalCode !== null) return;
  await new Promise<void>((resolve) => {
    const timer = setTimeout(resolve, 1000);
    child.once('exit', () => {
      clearTimeout(timer);
      resolve();
    });
    try {
      child.kill();
    } catch {
      clearTimeout(timer);
      resolve();
    }
  });
}

describe('local listener ownership helpers', () => {
  it('parses Windows netstat listener lines for the requested loopback port', () => {
    const out = [
      '  TCP    127.0.0.1:62412        0.0.0.0:0              LISTENING       60236',
      '  TCP    127.0.0.1:62412        127.0.0.1:55555        ESTABLISHED     60236',
      '  TCP    127.0.0.1:62413        0.0.0.0:0              LISTENING       42',
    ].join('\r\n');
    expect(parseNetstatListenerPids(out, 62412)).toEqual([60236]);
    expect(parseNetstatListenerPids(out, 62499)).toEqual([]);
  });

  it('parses /proc/net/tcp listening loopback inodes', () => {
    const sample = [
      '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode',
      '   0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 12345 1 0 100 0 0 10 0',
      '   1: 0100007F:1F90 0100007F:C350 01 00000000:00000000 00:00000000 00000000  1000        0 99999 1 0 100 0 0 10 0',
      '   2: 0100007F:1F91 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 54321 1 0 100 0 0 10 0',
    ].join('\n');
    expect(parseProcNetTcpListenerInodes(sample, 8080)).toEqual(['12345']);
  });
});

describe('controller peer authentication', () => {
  it('never sends the bearer secret to a /version-200 listener that is not the child', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-peer-unowned-'));
    const seenAuth: string[] = [];
    const server = http.createServer((req, res) => {
      seenAuth.push(String(req.headers.authorization ?? ''));
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ meta: true, version: 'v1.2.3' }));
    });
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
    const addr = server.address();
    const port = typeof addr === 'object' && addr ? addr.port : 0;
    const decoy = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 15000)'], {
      stdio: 'ignore',
      windowsHide: true,
    });
    try {
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      ctl.renderRuntimeConfig(null, {
        'external-controller': `127.0.0.1:${port}`,
        secret: 'peer-secret',
      });
      (ctl as unknown as { child: ChildProcess | null }).child = decoy;
      await expect(ctl.waitReady(4, 'v1.2.3')).rejects.toBeInstanceOf(
        ControllerPortConflictError,
      );
      expect(seenAuth.every((v) => v === '')).toBe(true);
      expect(seenAuth.length).toBe(0);
    } finally {
      await killChild(decoy);
      await new Promise<void>((resolve) => server.close(() => resolve()));
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('accepts only a child-owned /version peer and sends the bearer after ownership', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-peer-owned-'));
    const record = path.join(dir, 'requests.jsonl');
    const peer = await spawnMockPeer('v1.2.3', record);
    try {
      fs.writeFileSync(
        path.join(dir, 'config.yaml'),
        `external-controller: 127.0.0.1:${peer.port}\nsecret: peer-secret\n`,
        'utf8',
      );
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      (ctl as unknown as { child: ChildProcess | null }).child = peer.child;
      await expect(ctl.waitReady(30, 'v1.2.3')).resolves.toBe('v1.2.3');
      const info = await ctl.request<{ auth?: string }>('GET', '/probe');
      expect(info.auth).toBe('Bearer peer-secret');
      const lines = fs
        .readFileSync(record, 'utf8')
        .split(/\r?\n/)
        .filter(Boolean)
        .map((l) => JSON.parse(l) as { path: string; auth: string });
      expect(lines.length).toBeGreaterThanOrEqual(2);
      expect(lines.every((l) => l.auth === 'Bearer peer-secret')).toBe(true);
    } finally {
      await killChild(peer.child);
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('rejects a child-owned peer whose /version tag does not match', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-peer-version-'));
    const peer = await spawnMockPeer('v9.9.9');
    try {
      fs.writeFileSync(
        path.join(dir, 'config.yaml'),
        `external-controller: 127.0.0.1:${peer.port}\nsecret: peer-secret\n`,
        'utf8',
      );
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      (ctl as unknown as { child: ChildProcess | null }).child = peer.child;
      await expect(ctl.waitReady(4, 'v1.2.3')).rejects.toThrow(/version mismatch/i);
      await expect(ctl.request('GET', '/probe')).rejects.toThrow(/not verified/i);
    } finally {
      await killChild(peer.child);
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('rejects controller requests before peer verification', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-peer-untrusted-'));
    try {
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      await expect(ctl.request('GET', '/proxies')).rejects.toThrow(/not verified/i);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe('subconverter authentication handshake', () => {
  async function withServer(
    handler: (req: http.IncomingMessage, res: http.ServerResponse) => void,
    fn: (port: number) => Promise<void>,
  ): Promise<void> {
    const server = http.createServer(handler);
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
    const addr = server.address();
    const port = typeof addr === 'object' && addr ? addr.port : 0;
    try {
      await fn(port);
    } finally {
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  }

  it('accepts a 200 done handshake only', async () => {
    await withServer(
      (req, res) => {
        if (req.url?.includes('token=good-token')) {
          res.writeHead(200);
          res.end('done');
        } else {
          res.writeHead(403);
          res.end('invalid token');
        }
      },
      async (port) => {
        await expect(authenticateSubconverter(port, 'good-token')).resolves.toMatchObject({
          ok: true,
        });
        const bad = await authenticateSubconverter(port, 'wrong-token');
        expect(bad.ok).toBe(false);
        expect(bad.error).toMatch(/rejected authentication token/);
        // Negative test: the token must never appear in the error output.
        expect(bad.error).not.toContain('wrong-token');
        const missing = await authenticateSubconverter(port, '');
        expect(missing.ok).toBe(false);
        expect(missing.error).toMatch(/rejected authentication token/);
      },
    );
  });

  it('rejects a 200 that does not report done', async () => {
    await withServer(
      (_req, res) => {
        res.writeHead(200);
        res.end('ok');
      },
      async (port) => {
        const res = await authenticateSubconverter(port, 't');
        expect(res.ok).toBe(false);
        expect(res.error).toMatch(/handshake failed/);
      },
    );
  });

  it('rejects a missing authenticated handshake endpoint', async () => {
    await withServer(
      (_req, res) => {
        res.writeHead(404);
        res.end('nope');
      },
      async (port) => {
        const res = await authenticateSubconverter(port, 't');
        expect(res.ok).toBe(false);
        expect(res.retryable).toBe(false);
        expect(res.error).toMatch(/does not support authenticated handshake/);
      },
    );
  });

  it('reports an impostor 200 handshake as retryable-safe only before ownership', async () => {
    // An impostor answering 200 "done" cannot be distinguished at the HTTP
    // layer alone; the caller must therefore gate the handshake behind the
    // listener-PID ownership check (see startWorker) and re-verify after.
    await withServer(
      (_req, res) => {
        res.writeHead(200);
        res.end('done');
      },
      async (port) => {
        await expect(authenticateSubconverter(port, 'secret-token')).resolves.toMatchObject({
          ok: true,
        });
      },
    );
  });
});

describe('peer reset trust invalidation', () => {
  it('clears trust on reset-shaped and 401 errors only', () => {
    expect(isPeerResetError('Mihomo HTTP 401: unauthorized')).toBe(true);
    expect(isPeerResetError('read ECONNRESET')).toBe(true);
    expect(isPeerResetError('socket hang up')).toBe(true);
    expect(isPeerResetError('controller timeout')).toBe(false);
    expect(isPeerResetError('Mihomo HTTP 404: missing')).toBe(false);
  });
});

describe('controller port defaults and secrets', () => {
  it('defaults new configs to a random loopback controller port and strong secret', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-port-default-'));
    try {
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      const cfg = ctl.renderRuntimeConfig(null, {});
      const ec = String(cfg['external-controller']);
      const match = /^127\.0\.0\.1:(\d+)$/.exec(ec);
      expect(match).not.toBeNull();
      const port = Number(match![1]);
      expect(port).toBeGreaterThanOrEqual(49152);
      expect(port).toBeLessThanOrEqual(65535);
      expect(port).not.toBe(9090);
      expect(typeof cfg.secret).toBe('string');
      expect((cfg.secret as string).length).toBeGreaterThanOrEqual(64);

      const again = ctl.renderRuntimeConfig(null, {});
      expect(again['external-controller']).toBe(ec);
      expect(again.secret).toBe(cfg.secret);

      const fixed = ctl.renderRuntimeConfig(null, { randomControllerPort: false });
      expect(fixed['external-controller']).toBe('127.0.0.1:9090');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});
