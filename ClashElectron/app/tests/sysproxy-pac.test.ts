import http from 'node:http';
import { describe, expect, it, vi } from 'vitest';
import {
  applySystemProxy,
  fingerprintsMatch,
  snapshotFingerprint,
} from '../src/main/sysproxy';
import { PacServer } from '../src/main/pac';
import { runJsSandbox, runJsSandboxAsync } from '../src/main/js-sandbox';

describe('owned proxy fingerprint', () => {
  it('skips restore when registry no longer matches last applied values', () => {
    const ours = snapshotFingerprint(
      { type: 'REG_DWORD', value: '1' },
      { type: 'REG_SZ', value: '127.0.0.1:7890' },
      { type: 'REG_SZ', value: 'localhost' },
      null,
    );
    const other = snapshotFingerprint(
      { type: 'REG_DWORD', value: '1' },
      { type: 'REG_SZ', value: '127.0.0.1:1080' },
      { type: 'REG_SZ', value: 'localhost' },
      null,
    );
    expect(fingerprintsMatch(ours, ours)).toBe(true);
    expect(fingerprintsMatch(other, ours)).toBe(false);
  });
});

describe('applySystemProxy validation', () => {
  it('throws when proxyType is pac and pacUrl is missing or blank', async () => {
    await expect(applySystemProxy(true, 7890, undefined, 'pac')).rejects.toThrow(
      'PAC URL is required when proxyType is pac.',
    );
    await expect(applySystemProxy(true, 7890, undefined, 'pac', '   ')).rejects.toThrow(
      'PAC URL is required when proxyType is pac.',
    );
  });

  it('throws when proxyType is http and port is invalid', async () => {
    await expect(applySystemProxy(true, 0)).rejects.toThrow('Invalid proxy port: 0');
    await expect(applySystemProxy(true, -1)).rejects.toThrow('Invalid proxy port: -1');
    await expect(applySystemProxy(true, 65536)).rejects.toThrow('Invalid proxy port: 65536');
    await expect(applySystemProxy(true, Number.NaN)).rejects.toThrow('Invalid proxy port: NaN');
    await expect(applySystemProxy(true, 7890.5)).rejects.toThrow('Invalid proxy port: 7890.5');
  });
});

describe('PacServer.stop', () => {
  it('calls closeAllConnections before close on active server', async () => {
    const pac = new PacServer(() => ({ port: 7890 }));
    const url = await pac.start();
    expect(url).toMatch(/^http:\/\/127\.0\.0\.1:\d+\/proxy\.pac$/);

    const internalServer = (pac as unknown as { server: http.Server }).server;
    const closeAllSpy = vi.spyOn(internalServer, 'closeAllConnections');
    const closeSpy = vi.spyOn(internalServer, 'close');

    pac.stop();
    expect(closeAllSpy).toHaveBeenCalledTimes(1);
    expect(closeSpy).toHaveBeenCalledTimes(1);
    expect(pac.url).toBe('');
  });

  it('stops cleanly with an open keep-alive connection', async () => {
    const pac = new PacServer(() => ({ port: 7890 }));
    const url = await pac.start();
    const parsed = new URL(url);
    const agent = new http.Agent({ keepAlive: true });

    const body = await new Promise<string>((resolve, reject) => {
      const req = http.get(
        {
          hostname: parsed.hostname,
          port: Number(parsed.port),
          path: parsed.pathname,
          agent,
        },
        (res) => {
          const chunks: Buffer[] = [];
          res.on('data', (c: Buffer) => chunks.push(c));
          res.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
        },
      );
      req.on('error', reject);
    });

    expect(body).toContain('FindProxyForURL');
    pac.stop();
    agent.destroy();
    expect(pac.url).toBe('');
  });
});

describe('js-sandbox', () => {
  it('runs mixin synchronously via runJsSandbox', () => {
    const outcome = runJsSandbox({
      kind: 'mixin',
      code: 'module.exports.parse = (content) => ({ ...content, mixed: true });',
      base: { port: 7890 },
    });
    expect(outcome).toEqual({ ok: true, result: { port: 7890, mixed: true } });
  });

  it('runs mixin asynchronously via runJsSandboxAsync', async () => {
    const outcome = await runJsSandboxAsync({
      kind: 'mixin',
      code: 'module.exports.parse = (content) => ({ ...content, asyncMixed: true });',
      base: { port: 7890 },
    });
    expect(outcome).toEqual({ ok: true, result: { port: 7890, asyncMixed: true } });
  });

  it('kills slow async sandbox execution on timeout', async () => {
    const outcome = await runJsSandboxAsync(
      {
        kind: 'mixin',
        code: 'while (true) {}',
        base: { port: 7890 },
      },
      200,
    );
    expect(outcome).toEqual({ ok: false });
  });
});
