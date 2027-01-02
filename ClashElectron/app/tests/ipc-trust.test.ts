import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { describe, expect, it } from 'vitest';
import {
  assertBackupExportOptions,
  assertBackupImportOptions,
  assertControllerPatch,
  assertExternalUrl,
  assertOpenPathTarget,
  assertProfileFilename,
  assertSetSettingArgs,
  assertTapActionArgs,
} from '../src/shared/ipc';
import {
  assertTrustedIpcSender,
  buildContentSecurityPolicy,
  createAppUrlPolicy,
  createPrivilegeGate,
  createRateLimiter,
  createTrustedIpcHandler,
  type IpcFrame,
  type IpcRejectionInfo,
  type IpcWebContents,
  type TrustedIpcEvent,
} from '../src/main/ipc-trust';

const rendererPath = path.resolve(process.cwd(), 'dist', 'renderer', 'index.html');
const rendererUrl = pathToFileURL(rendererPath).toString();

function makeWorld(url = rendererUrl) {
  const mainFrame: IpcFrame = { url, parent: null, top: null };
  const webContents: IpcWebContents = {
    mainFrame,
    isDestroyed: () => false,
  };
  const event: TrustedIpcEvent = { sender: webContents, senderFrame: mainFrame };
  return { mainFrame, webContents, event };
}

describe('app URL policy', () => {
  it('accepts only the exact production renderer index file', () => {
    const isAppUrl = createAppUrlPolicy({ rendererIndexPath: rendererPath });
    expect(isAppUrl(rendererUrl)).toBe(true);
    expect(isAppUrl(`${rendererUrl}#/home`)).toBe(true);
    expect(isAppUrl(pathToFileURL(`${rendererPath}.evil`).toString())).toBe(false);
    expect(isAppUrl(pathToFileURL(path.resolve(process.cwd(), 'index.html')).toString())).toBe(
      false,
    );
    expect(isAppUrl('http://127.0.0.1:5173/')).toBe(false);
    expect(isAppUrl('http://localhost:5173/')).toBe(false);
    expect(isAppUrl('https://example.com/')).toBe(false);
    expect(isAppUrl(undefined)).toBe(false);
  });

  it('accepts dev server only for the exact configured protocol, host, and port', () => {
    const isAppUrl = createAppUrlPolicy({
      rendererIndexPath: rendererPath,
      devServerUrl: 'http://127.0.0.1:5173/',
    });
    expect(isAppUrl('http://127.0.0.1:5173/')).toBe(true);
    expect(isAppUrl('http://127.0.0.1:5173/src/renderer/main.ts')).toBe(true);
    expect(isAppUrl('http://127.0.0.1:5174/')).toBe(false);
    expect(isAppUrl('http://localhost:5173/')).toBe(false);
    expect(isAppUrl('https://127.0.0.1:5173/')).toBe(false);
    expect(isAppUrl('http://127.0.0.1:5173.evil.example/')).toBe(false);
    expect(isAppUrl('http://user:pass@127.0.0.1:5173/')).toBe(false);
    expect(isAppUrl(rendererUrl)).toBe(true);
  });

  it('rejects malformed dev server URLs and ignores dev URLs when not configured', () => {
    const policy = createAppUrlPolicy({
      rendererIndexPath: rendererPath,
      devServerUrl: 'not a url',
    });
    expect(policy('http://127.0.0.1:5173/')).toBe(false);
    expect(policy(rendererUrl)).toBe(true);
  });
});

describe('assertTrustedIpcSender', () => {
  it('accepts the trusted main window main frame at the app URL', () => {
    const { webContents, event } = makeWorld();
    expect(() =>
      assertTrustedIpcSender(event, {
        channel: 'cfw:test',
        trustedWebContents: webContents,
        isAppUrl: createAppUrlPolicy({ rendererIndexPath: rendererPath }),
      }),
    ).not.toThrow();
  });

  it('rejects a second window sender even if its URL matches', () => {
    const trusted = makeWorld();
    const second = makeWorld();
    expect(() =>
      assertTrustedIpcSender(second.event, {
        channel: 'cfw:test',
        trustedWebContents: trusted.webContents,
        isAppUrl: () => true,
      }),
    ).toThrow(/not the trusted main window/i);
  });

  it('rejects a foreign frame URL', () => {
    const trusted = makeWorld();
    const foreign = makeWorld('https://evil.example/page?token=topsecret#frag');
    const rejected: IpcRejectionInfo[] = [];
    expect(() =>
      assertTrustedIpcSender(foreign.event, {
        channel: 'cfw:test',
        trustedWebContents: foreign.webContents,
        isAppUrl: createAppUrlPolicy({ rendererIndexPath: rendererPath }),
        onRejected: (info) => rejected.push(info),
      }),
    ).toThrow(/frame URL is not the app renderer/i);
    expect(rejected).toHaveLength(1);
    expect(rejected[0].channel).toBe('cfw:test');
    expect(rejected[0].frameUrl).toBe('https://evil.example/page');
    expect(rejected[0].frameUrl).not.toContain('topsecret');
    expect(trusted.webContents).not.toBe(foreign.webContents);
  });

  it('rejects subframes and frames other than the main frame', () => {
    const trusted = makeWorld();
    const childFrame: IpcFrame = {
      url: rendererUrl,
      parent: trusted.mainFrame,
      top: trusted.mainFrame,
    };
    expect(() =>
      assertTrustedIpcSender(
        { sender: trusted.webContents, senderFrame: childFrame },
        {
          channel: 'cfw:test',
          trustedWebContents: trusted.webContents,
          isAppUrl: () => true,
        },
      ),
    ).toThrow(/sender frame is not the main frame/i);

    trusted.mainFrame.parent = trusted.mainFrame;
    trusted.mainFrame.top = trusted.mainFrame;
    expect(() =>
      assertTrustedIpcSender(
        { sender: trusted.webContents, senderFrame: trusted.mainFrame },
        {
          channel: 'cfw:test',
          trustedWebContents: trusted.webContents,
          isAppUrl: () => true,
        },
      ),
    ).toThrow(/subframes are not allowed/i);
  });

  it('rejects missing or destroyed trusted windows and missing events', () => {
    const trusted = makeWorld();
    expect(() =>
      assertTrustedIpcSender(trusted.event, {
        channel: 'cfw:test',
        trustedWebContents: null,
        isAppUrl: () => true,
      }),
    ).toThrow(/trusted window is not available/i);
    expect(() =>
      assertTrustedIpcSender(trusted.event, {
        channel: 'cfw:test',
        trustedWebContents: { ...trusted.webContents, isDestroyed: () => true },
        isAppUrl: () => true,
      }),
    ).toThrow(/trusted window is destroyed/i);
    expect(() =>
      assertTrustedIpcSender(undefined, {
        channel: 'cfw:test',
        trustedWebContents: trusted.webContents,
        isAppUrl: () => true,
      }),
    ).toThrow(/not the trusted main window/i);
  });
});

describe('createTrustedIpcHandler', () => {
  it('wraps ipcMain.handle and runs the listener only for trusted senders', () => {
    const trusted = makeWorld();
    const handlers = new Map<string, (event: TrustedIpcEvent, ...args: any[]) => unknown>();
    const rejected: IpcRejectionInfo[] = [];
    const accepted: string[] = [];
    let calls = 0;
    const handleTrusted = createTrustedIpcHandler({
      ipcMain: {
        handle: (channel, listener) => {
          handlers.set(channel, listener);
        },
      },
      getTrustedWebContents: () => trusted.webContents,
      isAppUrl: createAppUrlPolicy({ rendererIndexPath: rendererPath }),
      onRejected: (info) => rejected.push(info),
      onAccepted: (channel) => accepted.push(channel),
    });
    handleTrusted('cfw:echo', (_event, value: string) => {
      calls++;
      return `ok:${value}`;
    });
    const handler = handlers.get('cfw:echo');
    expect(handler).toBeTypeOf('function');
    expect(handler!(trusted.event, 'hello')).toBe('ok:hello');
    expect(calls).toBe(1);
    expect(accepted).toEqual(['cfw:echo']);

    const second = makeWorld();
    expect(() => handler!(second.event, 'bad')).toThrow(/not the trusted main window/i);
    expect(calls).toBe(1);
    expect(rejected).toHaveLength(1);
    expect(rejected[0].reason).toMatch(/not the trusted main window/i);

    const foreign = makeWorld('https://evil.example/');
    const handleTrustedForeign = createTrustedIpcHandler({
      ipcMain: {
        handle: (channel, listener) => {
          handlers.set(channel, listener);
        },
      },
      getTrustedWebContents: () => foreign.webContents,
      isAppUrl: createAppUrlPolicy({ rendererIndexPath: rendererPath }),
    });
    handleTrustedForeign('cfw:foreign', () => 'never');
    const foreignHandler = handlers.get('cfw:foreign');
    expect(() => foreignHandler!(foreign.event, 'bad')).toThrow(
      /frame URL is not the app renderer/i,
    );
    expect(calls).toBe(1);
  });
});

describe('IPC argument validation', () => {
  it('rejects profile path traversal and accepts plain filenames', () => {
    expect(assertProfileFilename('123.yml')).toBe('123.yml');
    for (const bad of ['', '.', '..', '../secret.yml', 'a/b.yml', 'a\\b.yml', 'a..b.yml', 'a\nb']) {
      expect(() => assertProfileFilename(bad)).toThrow(/profile filename/i);
    }
  });

  it('restricts external URLs to http(s) without credentials', () => {
    expect(assertExternalUrl('https://example.com/path?q=1')).toBe('https://example.com/path?q=1');
    for (const bad of ['file:///etc/passwd', 'javascript:alert(1)', 'clash://install-config', 'http://u:p@example.com/']) {
      expect(() => assertExternalUrl(bad)).toThrow(/external URL/i);
    }
  });

  it('restricts openPath targets and backup/tap/controller options', () => {
    expect(assertOpenPathTarget('home')).toBe('home');
    expect(assertOpenPathTarget('logs')).toBe('logs');
    expect(() => assertOpenPathTarget('/etc')).toThrow(/open path target/i);

    expect(assertBackupExportOptions(undefined)).toBeUndefined();
    expect(assertBackupExportOptions('pw')).toBe('pw');
    expect(assertBackupExportOptions({ passphrase: 'pw' })).toEqual({ passphrase: 'pw' });
    expect(() => assertBackupExportOptions({ passphrase: 'a', recipient: 'age1x' })).toThrow(
      /backup options/i,
    );
    expect(() => assertBackupExportOptions({ passphrase: 123 })).toThrow(/backup passphrase/i);
    expect(() => assertBackupExportOptions({ extra: true })).toThrow(/backup export options/i);

    expect(assertBackupImportOptions({ identity: 'AGE-SECRET-KEY-1X' })).toEqual({
      identity: 'AGE-SECRET-KEY-1X',
    });
    expect(() => assertBackupImportOptions({ passphrase: 'a', identity: 'x' })).toThrow(
      /backup options/i,
    );
    expect(() => assertBackupImportOptions({ identity: 'bad\u0000value' })).toThrow(/backup identity/i);

    expect(assertTapActionArgs('install', { ip: '10.0.0.1' })).toEqual({
      action: 'install',
      config: { ip: '10.0.0.1' },
    });
    expect(() => assertTapActionArgs('install', { ip: '1.2.3.4;rm -rf /' })).toThrow(/tap ip/i);
    expect(() => assertTapActionArgs('install', { extra: '1' })).toThrow(/tap config/i);

    expect(assertControllerPatch({ host: '127.0.0.1', port: 9090, secret: 's' })).toEqual({
      host: '127.0.0.1',
      port: 9090,
      secret: 's',
    });
    expect(() => assertControllerPatch({ host: '127.0.0.1', port: 0, secret: '' })).toThrow(
      /controller port/i,
    );
    expect(() => assertControllerPatch({ host: 'bad host', port: 9090, secret: '' })).toThrow(
      /controller host/i,
    );
    expect(() => assertControllerPatch({ host: '0.0.0.0', port: 9090, secret: 's' })).toThrow(
      /controller host/i,
    );
    expect(() => assertControllerPatch({ host: '192.168.1.5', port: 9090, secret: 's' })).toThrow(
      /controller host/i,
    );
    expect(assertControllerPatch({ host: '::1', port: 9090, secret: '' })).toEqual({
      host: '[::1]',
      port: 9090,
      secret: '',
    });
    expect(assertControllerPatch({ host: '', port: 9090, secret: '' }).host).toBe('127.0.0.1');
  });

  it('validates setSetting keys and values', () => {
    expect(assertSetSettingArgs('port', 7890)).toEqual({ key: 'port', value: 7890 });
    expect(assertSetSettingArgs('allowLan', true)).toEqual({ key: 'allowLan', value: true });
    expect(assertSetSettingArgs('proxyType', 'pac')).toEqual({ key: 'proxyType', value: 'pac' });
    expect(() => assertSetSettingArgs('allowLan', 'yes')).toThrow(/setting allowLan/i);
    expect(() => assertSetSettingArgs('port', 70000)).toThrow(/mixed port/i);
    expect(() => assertSetSettingArgs('unknown', 1)).toThrow(/setting key/i);
  });
});

describe('buildContentSecurityPolicy', () => {
  it('omits unsafe-eval and localhost/dev origins in production', () => {
    const csp = buildContentSecurityPolicy();
    expect(csp).not.toContain('unsafe-eval');
    expect(csp).not.toContain('localhost');
    expect(csp).toContain("object-src 'none'");
    expect(csp).toContain("frame-src 'none'");
    expect(csp).toContain('http://127.0.0.1:*');
  });

  it('allows only the configured dev origin in development', () => {
    const csp = buildContentSecurityPolicy({ devServerUrl: 'http://127.0.0.1:5173/' });
    expect(csp).toContain('http://127.0.0.1:5173');
    expect(csp).toContain('ws://127.0.0.1:5173');
    expect(csp).not.toContain('unsafe-eval');
    expect(csp).not.toContain('http://localhost:*');
  });
});

describe('createRateLimiter', () => {
  it('allows up to max calls per window then blocks', () => {
    const limiter = createRateLimiter({ max: 2, windowMs: 1000 });
    expect(limiter.tryCall('ch', 0)).toBe(true);
    expect(limiter.tryCall('ch', 1)).toBe(true);
    expect(limiter.tryCall('ch', 2)).toBe(false);
    expect(limiter.tryCall('other', 2)).toBe(true);
  });

  it('opens a new window after windowMs elapses', () => {
    const limiter = createRateLimiter({ max: 1, windowMs: 1000 });
    expect(limiter.tryCall('ch', 0)).toBe(true);
    expect(limiter.tryCall('ch', 500)).toBe(false);
    expect(limiter.tryCall('ch', 1000)).toBe(true);
  });

  it('reset clears a single key or everything', () => {
    const limiter = createRateLimiter({ max: 1, windowMs: 1000 });
    limiter.tryCall('a', 0);
    limiter.tryCall('b', 0);
    limiter.reset('a');
    expect(limiter.tryCall('a', 0)).toBe(true);
    expect(limiter.tryCall('b', 0)).toBe(false);
    limiter.reset();
    expect(limiter.tryCall('b', 0)).toBe(true);
  });
});

describe('createPrivilegeGate', () => {
  it('runs work directly on the standard tier', async () => {
    const gate = createPrivilegeGate({ tier: 'standard' });
    await expect(gate('ch', 'ch', () => 'ok')).resolves.toBe('ok');
  });

  it('enforces rate limits before running work', async () => {
    const limiter = createRateLimiter({ max: 1, windowMs: 60_000 });
    const rateLimited: IpcRejectionInfo[] = [];
    const gate = createPrivilegeGate({
      tier: 'elevated',
      limiter,
      onRateLimited: (info) => rateLimited.push(info),
    });
    await expect(gate('ch', 'ch', () => 1)).resolves.toBe(1);
    await expect(gate('ch', 'ch', () => 2)).rejects.toThrow(/rate limit/);
    expect(rateLimited).toHaveLength(1);
    expect(rateLimited[0].channel).toBe('ch');
  });

  it('requires confirmation on the critical tier and refuses on decline', async () => {
    let confirmations = 0;
    const refused: IpcRejectionInfo[] = [];
    const run = (confirm: () => Promise<boolean>) =>
      createPrivilegeGate({
        tier: 'critical',
        limiter: createRateLimiter({ max: 100, windowMs: 1000 }),
        confirm,
        onRefused: (info) => refused.push(info),
      });
    const accepted = run(() => {
      confirmations += 1;
      return Promise.resolve(true);
    });
    await expect(accepted('ch', 'ch', () => 'done')).resolves.toBe('done');
    expect(confirmations).toBe(1);
    const declined = run(() => Promise.resolve(false));
    await expect(declined('ch', 'ch', () => 'never')).rejects.toThrow(/declined/);
    expect(refused).toHaveLength(1);
    expect(refused[0].reason).toMatch(/declined/);
  });

  it('refuses when the confirm hook throws', async () => {
    const gate = createPrivilegeGate({
      tier: 'critical',
      limiter: createRateLimiter({ max: 100, windowMs: 1000 }),
      confirm: () => Promise.reject(new Error('dialog gone')),
    });
    await expect(gate('ch', 'ch', () => 'never')).rejects.toThrow(
      /confirmation unavailable/,
    );
  });
});
