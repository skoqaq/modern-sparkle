import path from 'node:path';
import { fileURLToPath } from 'node:url';

export interface IpcFrame {
  url?: string;
  parent?: IpcFrame | null;
  top?: IpcFrame | null;
}

export interface IpcWebContents {
  mainFrame?: IpcFrame | null;
  isDestroyed?: () => boolean;
}

export interface TrustedIpcEvent {
  sender?: unknown;
  senderFrame?: IpcFrame | null;
}

export interface IpcRejectionInfo {
  channel: string;
  reason: string;
  senderUrl?: string;
  frameUrl?: string;
}

export interface AppUrlPolicyOptions {
  rendererIndexPath: string;
  devServerUrl?: string;
}

interface DevServerOrigin {
  protocol: string;
  hostname: string;
  port: string;
}

function normalizePathForCompare(filePath: string): string {
  const resolved = path.resolve(filePath);
  return process.platform === 'win32' ? resolved.toLowerCase() : resolved;
}

export function parseDevServerOrigin(raw: string | undefined): DevServerOrigin | null {
  if (!raw) return null;
  try {
    const parsed = new URL(raw);
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return null;
    if (!parsed.hostname) return null;
    if (parsed.username || parsed.password) return null;
    return {
      protocol: parsed.protocol,
      hostname: parsed.hostname.toLowerCase(),
      port: parsed.port || (parsed.protocol === 'https:' ? '443' : '80'),
    };
  } catch {
    return null;
  }
}

export function createAppUrlPolicy(
  options: AppUrlPolicyOptions,
): (url: string | undefined) => boolean {
  const expectedRendererPath = normalizePathForCompare(options.rendererIndexPath);
  const dev = parseDevServerOrigin(options.devServerUrl);
  return (raw: string | undefined): boolean => {
    if (!raw || typeof raw !== 'string') return false;
    let parsed: URL;
    try {
      parsed = new URL(raw);
    } catch {
      return false;
    }
    if (parsed.protocol === 'file:') {
      if (parsed.username || parsed.password) return false;
      try {
        const resolved = path.resolve(fileURLToPath(parsed));
        return normalizePathForCompare(resolved) === expectedRendererPath;
      } catch {
        return false;
      }
    }
    if (!dev) return false;
    if (parsed.protocol !== dev.protocol) return false;
    if (parsed.hostname.toLowerCase() !== dev.hostname) return false;
    if (parsed.username || parsed.password) return false;
    const port = parsed.port || (parsed.protocol === 'https:' ? '443' : '80');
    return port === dev.port;
  };
}

export function sanitizeUrlForLog(raw: string | undefined): string | undefined {
  if (!raw) return undefined;
  try {
    const parsed = new URL(raw);
    const base =
      parsed.protocol === 'file:'
        ? `${parsed.protocol}//${parsed.pathname}`
        : `${parsed.protocol}//${parsed.host}${parsed.pathname}`;
    return base.slice(0, 256);
  } catch {
    return '<invalid-url>';
  }
}

export interface AssertTrustedOptions {
  channel: string;
  trustedWebContents: IpcWebContents | null | undefined;
  isAppUrl: (url: string | undefined) => boolean;
  onRejected?: (info: IpcRejectionInfo) => void;
}

export function assertTrustedIpcSender(
  event: TrustedIpcEvent | undefined,
  options: AssertTrustedOptions,
): void {
  const senderUrl = (event?.sender as IpcWebContents | undefined)?.mainFrame?.url;
  const frameUrl = event?.senderFrame?.url;
  function reject(reason: string): never {
    try {
      options.onRejected?.({
        channel: options.channel,
        reason,
        senderUrl: sanitizeUrlForLog(senderUrl),
        frameUrl: sanitizeUrlForLog(frameUrl),
      });
    } catch {
      // audit logging must not replace the security rejection
    }
    throw new Error(`Blocked untrusted IPC sender on ${options.channel}: ${reason}`);
  }

  const trusted = options.trustedWebContents;
  if (!trusted) reject('trusted window is not available');
  if (trusted.isDestroyed?.()) reject('trusted window is destroyed');

  const sender = event?.sender as IpcWebContents | undefined;
  if (!sender || sender !== trusted) reject('sender is not the trusted main window');

  const frame = event?.senderFrame;
  if (!frame) reject('missing sender frame');

  const senderMainFrame = sender.mainFrame;
  const trustedMainFrame = trusted.mainFrame;
  if (!senderMainFrame && !trustedMainFrame) reject('trusted main frame is unavailable');
  if (frame !== senderMainFrame && frame !== trustedMainFrame) {
    reject('sender frame is not the main frame');
  }
  if (frame.parent) reject('subframes are not allowed');
  if (frame.top && frame.top !== frame) reject('subframes are not allowed');
  if (!options.isAppUrl(frame.url)) reject('frame URL is not the app renderer');
}

export interface IpcMainRegistrar {
  handle(
    channel: string,
    listener: (event: TrustedIpcEvent, ...args: any[]) => unknown,
  ): void;
}

export interface TrustedIpcRegistrarOptions {
  ipcMain: IpcMainRegistrar;
  getTrustedWebContents: () => IpcWebContents | null | undefined;
  isAppUrl: (url: string | undefined) => boolean;
  onRejected?: (info: IpcRejectionInfo) => void;
  onAccepted?: (channel: string) => void;
}

export type TrustedIpcHandler = (
  channel: string,
  listener: (event: TrustedIpcEvent, ...args: any[]) => unknown,
) => void;

export function createTrustedIpcHandler(options: TrustedIpcRegistrarOptions): TrustedIpcHandler {
  return (channel, listener) => {
    options.ipcMain.handle(channel, (event, ...args) => {
      assertTrustedIpcSender(event, {
        channel,
        trustedWebContents: options.getTrustedWebContents(),
        isAppUrl: options.isAppUrl,
        onRejected: options.onRejected,
      });
      options.onAccepted?.(channel);
      return listener(event, ...args);
    });
  };
}

export function buildContentSecurityPolicy(options: { devServerUrl?: string } = {}): string {
  const dev = parseDevServerOrigin(options.devServerUrl);
  const connectSrc = ["'self'", 'http://127.0.0.1:*', 'ws://127.0.0.1:*'];
  if (dev) {
    const host = dev.port === '80' || dev.port === '443' ? dev.hostname : `${dev.hostname}:${dev.port}`;
    const origin = `${dev.protocol}//${dev.hostname}${dev.port === '80' || dev.port === '443' ? '' : `:${dev.port}`}`;
    const wsProtocol = dev.protocol === 'https:' ? 'wss:' : 'ws:';
    const wsOrigin = `${wsProtocol}//${host}`;
    connectSrc.push(origin, wsOrigin);
  }
  return [
    "default-src 'self'",
    "script-src 'self'",
    "style-src 'self' 'unsafe-inline'",
    "img-src 'self' data: blob:",
    "font-src 'self' data:",
    `connect-src ${connectSrc.join(' ')}`,
    "object-src 'none'",
    "base-uri 'self'",
    "frame-src 'none'",
    "child-src 'none'",
    "form-action 'none'",
  ].join('; ');
}
