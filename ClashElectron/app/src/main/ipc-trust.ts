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

/**
 * Privilege tiers for IPC handlers, layered on top of sender trust:
 *
 * - `standard`: sender trust only (read-only / low-impact operations).
 * - `elevated`: sender trust + per-channel rate limiting + audit log. Limits
 *   the blast radius of a compromised renderer scripting bulk destructive
 *   calls (quit loops, mass profile deletion, repeated core restarts...).
 * - `critical`: elevated limits + a native confirm dialog shown by the main
 *   process before executing. This is the second authorization layer: even a
 *   fully compromised trusted renderer cannot run system-level actions
 *   (service install/uninstall, TAP adapter install, core replacement,
 *   controller re-pointing) without a human clicking Continue in a native
 *   dialog that web content cannot style, suppress, or synthesize clicks on.
 */
export type PrivilegeTier = 'standard' | 'elevated' | 'critical';

export interface RateLimitOptions {
  max: number;
  windowMs: number;
}

export interface RateLimiter {
  /** Returns true when the call is allowed, false when the window is exhausted. */
  tryCall(key: string, now?: number): boolean;
  reset(key?: string): void;
}

export function createRateLimiter(options: RateLimitOptions): RateLimiter {
  const buckets = new Map<string, { windowStart: number; count: number }>();
  return {
    tryCall(key, now = Date.now()) {
      const bucket = buckets.get(key);
      if (!bucket || now - bucket.windowStart >= options.windowMs) {
        buckets.set(key, { windowStart: now, count: 1 });
        return true;
      }
      bucket.count += 1;
      return bucket.count <= options.max;
    },
    reset(key) {
      if (key === undefined) buckets.clear();
      else buckets.delete(key);
    },
  };
}

export interface PrivilegeGateOptions {
  tier: PrivilegeTier;
  /** Called with a fully-formed key before elevated/critical work runs. */
  limiter?: RateLimiter;
  /** Human-in-the-loop confirmation; when it resolves false the call is refused. */
  confirm?: () => Promise<boolean>;
  onRateLimited?: (info: IpcRejectionInfo) => void;
  onRefused?: (info: IpcRejectionInfo) => void;
  onAudit?: (channel: string) => void;
}

function makePrivilegeError(reason: string): Error {
  return new Error(`Privileged IPC refused: ${reason}`);
}

/**
 * Wraps a trusted handler body with tier enforcement. Rate-limit and
 * confirmation failures throw synchronously (before the handler body runs)
 * so the renderer sees a rejected invoke and no side effects occur.
 */
export function createPrivilegeGate(options: PrivilegeGateOptions) {
  return async function gate<T>(
    channel: string,
    limiterKey: string,
    work: () => T | Promise<T>,
  ): Promise<T> {
    if (options.tier !== 'standard') {
      const allowed = options.limiter?.tryCall(limiterKey) ?? true;
      if (!allowed) {
        options.onRateLimited?.({ channel, reason: 'rate limit exceeded' });
        throw makePrivilegeError(`rate limit exceeded on ${channel}`);
      }
      if (options.tier === 'critical' && options.confirm) {
        let confirmed = false;
        try {
          confirmed = await options.confirm();
        } catch (err) {
          options.onRefused?.({ channel, reason: `confirm dialog failed: ${String(err)}` });
          throw makePrivilegeError(`confirmation unavailable for ${channel}`);
        }
        if (!confirmed) {
          options.onRefused?.({ channel, reason: 'user declined confirmation' });
          throw makePrivilegeError(`user declined confirmation for ${channel}`);
        }
      }
      options.onAudit?.(channel);
    }
    return work();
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
