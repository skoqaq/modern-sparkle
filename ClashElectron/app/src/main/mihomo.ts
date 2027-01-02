import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { promisify } from 'node:util';
import YAML from 'yaml';
import { sanitizeYamlText } from '@shared/yaml-sanitize';
import { serviceLogDir } from './service';
import type { ControllerInfo, ServiceState, SettingsMap } from '@shared/types';
import { runJsSandbox } from './js-sandbox';
import { isServiceMissingError, ServiceController } from './service';

const execFileAsync = promisify(execFile);

export const MAX_LOG_BYTES = 8 * 1024 * 1024;
export const MAX_CONTROLLER_PORT_ATTEMPTS = 5;

export function rotateLogIfNeeded(logPath: string, maxBytes = MAX_LOG_BYTES): void {
  try {
    if (!fs.existsSync(logPath)) return;
    const stat = fs.statSync(logPath);
    if (stat.size >= maxBytes) {
      fs.renameSync(logPath, `${logPath}.1`);
    }
  } catch {
    // best-effort log rotation
  }
}

export function findFreePort(): Promise<number> {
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

export function isLoopbackHostName(host: string): boolean {
  const h = String(host || '')
    .trim()
    .replace(/^\[|\]$/g, '')
    .toLowerCase();
  if (!h || h === 'localhost') return true;
  if (h === '::1') return true;
  if (net.isIP(h)) {
    return h === '127.0.0.1' || h.startsWith('127.');
  }
  return false;
}

export function strongRandomSecret(): string {
  return crypto.randomBytes(32).toString('hex');
}

function isUsableInterfaceAddress(entry: os.NetworkInterfaceInfo | undefined): boolean {
  if (!entry || entry.internal || !entry.address) return false;
  const addr = entry.address.trim().toLowerCase();
  if (!addr) return false;
  if (addr === '0.0.0.0' || addr.startsWith('169.254.')) return false;
  if (addr === '::' || /^fe[89ab][0-9a-f]:/.test(addr)) return false;
  return true;
}

/**
 * Return the OS interface name only when it currently exists and has a
 * non-internal, non-link-local address. A stale saved interface-name (for
 * example a Wi-Fi adapter that is disconnected after switching to Ethernet)
 * makes mihomo bind all outbound traffic and DNS to a dead adapter, surfacing
 * as "dns resolve failed: couldn't find ip" for every proxy node.
 */
export function resolveActiveInterfaceName(name: unknown): string {
  if (typeof name !== 'string') return '';
  const trimmed = name.trim();
  if (!trimmed) return '';
  try {
    const interfaces = os.networkInterfaces();
    const keys = Object.keys(interfaces);
    const key =
      keys.find((candidate) => candidate === trimmed) ??
      keys.find((candidate) => candidate.toLowerCase() === trimmed.toLowerCase());
    if (!key) return '';
    const entries = interfaces[key];
    if (!Array.isArray(entries)) return '';
    if (!entries.some(isUsableInterfaceAddress)) return '';
    return key;
  } catch {
    return '';
  }
}

export class ControllerPortConflictError extends Error {
  readonly code = 'PORT_CONFLICT';
  constructor(readonly port: number) {
    super(`Controller port ${port} is already in use.`);
    this.name = 'ControllerPortConflictError';
  }
}

export class MixedPortConflictError extends Error {
  readonly code = 'MIXED_PORT_CONFLICT';
  constructor(
    readonly port: number,
    message?: string,
  ) {
    super(message ?? `Mixed port ${port} is not owned by the running core.`);
    this.name = 'MixedPortConflictError';
  }
}

/** Parse `netstat -ano -p TCP` output for listeners on 127.0.0.1:<port>. */
export function parseNetstatListenerPids(stdout: string, port: number): number[] {
  const pids = new Set<number>();
  const local = `127.0.0.1:${port}`;
  for (const rawLine of stdout.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!/^TCP\b/i.test(line)) continue;
    const fields = line.split(/\s+/);
    if (fields.length < 5) continue;
    if (fields[1] !== local) continue;
    if (fields[2] !== '0.0.0.0:0') continue;
    // Localized Windows builds can localize the state column; the wildcard
    // foreign endpoint above already identifies a listening socket.
    const pid = Number(fields[4]);
    if (Number.isInteger(pid) && pid > 0) pids.add(pid);
  }
  return [...pids].sort((a, b) => a - b);
}

/** Parse /proc/net/tcp[6] for listening loopback inodes on a port. */
export function parseProcNetTcpListenerInodes(content: string, port: number): string[] {
  const inodes = new Set<string>();
  const portHex = port.toString(16).toUpperCase().padStart(4, '0');
  const loopback = new Set([
    '0100007F', // 127.0.0.1 (little-endian IPv4)
    '00000000000000000000000001000000', // ::1
    '0000000000000000FFFF00000100007F', // ::ffff:127.0.0.1
  ]);
  for (const rawLine of content.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line.startsWith('sl')) continue;
    const fields = line.split(/\s+/);
    if (fields.length < 10) continue;
    const local = fields[1];
    const state = fields[3];
    const inode = fields[9];
    if (state !== '0A') continue;
    const sep = local.lastIndexOf(':');
    if (sep <= 0) continue;
    if (local.slice(sep + 1).toUpperCase() !== portHex) continue;
    if (!loopback.has(local.slice(0, sep).toUpperCase())) continue;
    if (/^\d+$/.test(inode)) inodes.add(inode);
  }
  return [...inodes];
}

function linuxProcessOwnsSocket(pid: number, inodes: Set<string>): boolean {
  if (inodes.size === 0) return false;
  let entries: string[];
  try {
    entries = fs.readdirSync(`/proc/${pid}/fd`);
  } catch {
    return false;
  }
  for (const entry of entries) {
    try {
      const target = fs.readlinkSync(`/proc/${pid}/fd/${entry}`);
      const m = /^socket:\[(\d+)\]$/.exec(target);
      if (m && inodes.has(m[1])) return true;
    } catch {
      // fd raced/closed
    }
  }
  return false;
}

async function linuxListenerPids(port: number): Promise<number[]> {
  const inodes = new Set<string>();
  let readable = false;
  for (const file of ['/proc/net/tcp', '/proc/net/tcp6']) {
    try {
      const text = fs.readFileSync(file, 'utf8');
      readable = true;
      for (const inode of parseProcNetTcpListenerInodes(text, port)) inodes.add(inode);
    } catch {
      // tcp6 may be absent when IPv6 is disabled
    }
  }
  if (!readable) throw new Error('Cannot verify controller listener: /proc/net/tcp is unavailable.');
  if (inodes.size === 0) return [];
  let procEntries: string[];
  try {
    procEntries = fs.readdirSync('/proc');
  } catch {
    throw new Error('Cannot verify controller listener: /proc is unavailable.');
  }
  const pids: number[] = [];
  for (const entry of procEntries) {
    if (!/^\d+$/.test(entry)) continue;
    const pid = Number(entry);
    if (linuxProcessOwnsSocket(pid, inodes)) pids.push(pid);
  }
  return pids.sort((a, b) => a - b);
}

/**
 * Return PIDs owning a listening socket on 127.0.0.1:<port>. Throws when the
 * platform cannot provide an ownership answer so callers fail closed instead of
 * treating an HTTP 200 as peer identity.
 */
export async function listLoopbackListenerPids(port: number): Promise<number[]> {
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error('Invalid loopback port.');
  }
  if (process.platform === 'linux') {
    return linuxListenerPids(port);
  }
  if (process.platform === 'win32') {
    const netstat = path.join(
      process.env.SystemRoot || 'C:\\Windows',
      'System32',
      'netstat.exe',
    );
    try {
      const { stdout } = await execFileAsync(netstat, ['-ano', '-p', 'TCP'], {
        windowsHide: true,
        timeout: 4000,
        maxBuffer: 4 * 1024 * 1024,
      });
      return parseNetstatListenerPids(stdout, port);
    } catch (err) {
      throw new Error(
        `Cannot verify controller listener: ${err instanceof Error ? err.message : String(err)}`,
      );
    }
  }
  throw new Error(`Controller listener ownership verification is unavailable on ${process.platform}.`);
}

/** True when 127.0.0.1:<port> can be bound right now. */
export async function isLoopbackPortFree(port: number, host = '127.0.0.1'): Promise<boolean> {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.unref();
    srv.once('error', (err: NodeJS.ErrnoException) => {
      if (err.code === 'EADDRINUSE' || err.code === 'EACCES') {
        resolve(false);
        return;
      }
      reject(err);
    });
    srv.listen(port, host, () => {
      srv.close(() => resolve(true));
    });
  });
}

export interface ProcessIdentity {
  name: string;
  parentPid: number;
  path: string;
}

export function pathsMatchProcess(a: string, b: string): boolean {
  if (!a || !b) return false;
  const norm = (value: string) => {
    try {
      return fs.realpathSync(value);
    } catch {
      return path.resolve(value);
    }
  };
  const left = norm(a).replace(/\\/g, '/');
  const right = norm(b).replace(/\\/g, '/');
  return process.platform === 'win32'
    ? left.toLowerCase() === right.toLowerCase()
    : left === right;
}

async function queryWindowsProcess(pid: number): Promise<ProcessIdentity | null> {
  const shell = path.join(
    process.env.SystemRoot || 'C:\\Windows',
    'System32',
    'WindowsPowerShell',
    'v1.0',
    'powershell.exe',
  );
  if (!fs.existsSync(shell)) {
    throw new Error('Cannot verify process identity: Windows PowerShell is unavailable.');
  }
  const script =
    `$p = Get-CimInstance Win32_Process -Filter 'ProcessId=${pid}'; ` +
    `if ($p) { [Console]::Out.Write(($p.Name + '|' + $p.ParentProcessId + '|' + $p.ExecutablePath)) }`;
  try {
    const { stdout } = await execFileAsync(shell, ['-NoProfile', '-NonInteractive', '-Command', script], {
      windowsHide: true,
      timeout: 5000,
      maxBuffer: 1024 * 1024,
    });
    const text = String(stdout).trim();
    if (!text) return null;
    const [name, parent, exePath] = text.split('|');
    const parentPid = Number(parent);
    if (!name || !Number.isInteger(parentPid)) return null;
    return { name, parentPid, path: exePath || '' };
  } catch (err) {
    throw new Error(
      `Cannot verify process identity: ${err instanceof Error ? err.message : String(err)}`,
    );
  }
}

export async function queryProcessIdentity(pid: number): Promise<ProcessIdentity | null> {
  if (process.platform === 'linux') {
    try {
      const exe = fs.readlinkSync(`/proc/${pid}/exe`);
      const stat = fs.readFileSync(`/proc/${pid}/stat`, 'utf8');
      const close = stat.lastIndexOf(')');
      const open = stat.indexOf('(');
      const name = open >= 0 && close > open ? stat.slice(open + 1, close) : '';
      const rest = close >= 0 ? stat.slice(close + 1).trim().split(/\s+/) : [];
      const parentPid = Number(rest[1]);
      return { name, parentPid: Number.isInteger(parentPid) ? parentPid : 0, path: exe };
    } catch {
      return null;
    }
  }
  if (process.platform === 'win32') {
    return queryWindowsProcess(pid);
  }
  throw new Error(`Process identity verification is unavailable on ${process.platform}.`);
}

async function getWindowsServicePid(serviceName: string): Promise<number> {
  if (!/^[A-Za-z0-9_.-]+$/.test(serviceName)) return 0;
  const sc = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'sc.exe');
  try {
    const { stdout } = await execFileAsync(sc, ['queryex', serviceName], {
      windowsHide: true,
      timeout: 4000,
    });
    const match = /^\s*PID\s*:\s*(\d+)/im.exec(stdout);
    const pid = match ? Number(match[1]) : 0;
    if (pid > 0) return pid;
  } catch {
    // fall through to CIM
  }
  const shell = path.join(
    process.env.SystemRoot || 'C:\\Windows',
    'System32',
    'WindowsPowerShell',
    'v1.0',
    'powershell.exe',
  );
  if (!fs.existsSync(shell)) return 0;
  try {
    const script = `(Get-CimInstance Win32_Service -Filter "Name='${serviceName}'").ProcessId`;
    const { stdout } = await execFileAsync(shell, ['-NoProfile', '-NonInteractive', '-Command', script], {
      windowsHide: true,
      timeout: 5000,
    });
    const pid = Number(String(stdout).trim());
    return Number.isInteger(pid) && pid > 0 ? pid : 0;
  } catch {
    return 0;
  }
}

export async function verifyProcessMatchesExecutable(
  pid: number,
  expectedPath: string,
  serviceName?: string,
): Promise<boolean> {
  const info = await queryProcessIdentity(pid);
  if (!info) return false;
  if (info.path && pathsMatchProcess(info.path, expectedPath)) return true;
  const expectedName = path.basename(expectedPath);
  if (info.name.toLowerCase() !== expectedName.toLowerCase()) return false;
  if (!serviceName || process.platform !== 'win32') return false;
  const servicePid = await getWindowsServicePid(serviceName);
  if (servicePid <= 0) return false;
  if (pid === servicePid) return true;
  let current = info;
  for (let depth = 0; depth < 6 && current.parentPid > 0; depth++) {
    if (current.parentPid === servicePid) return true;
    const parent = await queryProcessIdentity(current.parentPid);
    if (!parent) return false;
    current = parent;
  }
  return false;
}

export function parseControllerAddress(ec: string): { host: string; port: number } | null {
  const idx = ec.lastIndexOf(':');
  if (idx < 0) return null;
  const rawHost = ec.slice(0, idx).replace(/^\[|\]$/g, '');
  const port = Number(ec.slice(idx + 1));
  if (!Number.isInteger(port) || port < 1 || port > 65535) return null;
  return { host: rawHost, port };
}

export function parseYamlMap(raw?: unknown): Record<string, unknown> | undefined {
  if (typeof raw !== 'string') return undefined;
  const trimmed = sanitizeYamlText(raw).trim();
  if (!trimmed) return undefined;
  try {
    const parsed: unknown = YAML.parse(trimmed);
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
      return parsed as Record<string, unknown>;
    }
  } catch {
    return undefined;
  }
  return undefined;
}

export function mergeYamlMixin(
  baseConfig: Record<string, unknown>,
  mixinText: string,
): Record<string, unknown> {
  const trimmed = sanitizeYamlText(mixinText).trim();
  if (!trimmed) return baseConfig;
  const parsed: unknown = YAML.parse(trimmed);
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return baseConfig;
  }
  const mixin = parsed as Record<string, unknown>;
  const out: Record<string, unknown> = { ...baseConfig };
  for (const [k, v] of Object.entries(mixin)) {
    if (
      v &&
      typeof v === 'object' &&
      !Array.isArray(v) &&
      out[k] &&
      typeof out[k] === 'object' &&
      !Array.isArray(out[k])
    ) {
      out[k] = { ...(out[k] as Record<string, unknown>), ...(v as Record<string, unknown>) };
    } else {
      out[k] = v;
    }
  }
  return out;
}

export function applyJsMixin(
  baseConfig: Record<string, unknown>,
  mixinJs: string,
  meta: { name?: string; url?: string } = {},
): Record<string, unknown> {
  const code = mixinJs.trim();
  if (!code) return baseConfig;
  try {
    const cloned = JSON.parse(JSON.stringify(baseConfig)) as Record<string, unknown>;
    const outcome = runJsSandbox({ kind: 'mixin', code, base: cloned, meta });
    if (!outcome.ok) return baseConfig;
    const res = outcome.result;
    if (res && typeof res === 'object' && !Array.isArray(res)) {
      return res as Record<string, unknown>;
    }
    if (typeof res === 'string' && res.trim()) {
      const parsed: unknown = YAML.parse(sanitizeYamlText(res));
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        return parsed as Record<string, unknown>;
      }
    }
  } catch {
    // ignore faulty user mixin JS and keep base config
  }
  return baseConfig;
}

export function resolveMihomoBinary(resourcesPath?: string): string {
  const envBin = process.env.CFW_MIHOMO_BIN;
  if (envBin && fs.existsSync(envBin)) return envBin;

  const candidates = [
    resourcesPath ? path.join(resourcesPath, 'static', 'files', 'win', 'x64', 'mihomo.exe') : '',
    path.resolve(process.cwd(), '.build', 'runtime-stage', 'resources', 'static', 'files', 'win', 'x64', 'mihomo.exe'),
    path.resolve(process.cwd(), '.build', 'runtime', 'mihomo.exe'),
    path.resolve(
      process.cwd(),
      'ClashModern',
      'app',
      'build',
      'windows',
      'x64',
      'runner',
      'Release',
      'native',
      'mihomo.exe',
    ),
    path.resolve(__dirname, '..', '..', '..', '..', '.build', 'runtime', 'mihomo.exe'),
  ];
  for (const c of candidates) {
    if (c && fs.existsSync(c)) return c;
  }
  return candidates.find(Boolean) || 'mihomo.exe';
}

export function mihomoTimeoutLabel(endpoint: string): string {
  return endpoint.includes('/delay') ? 'delay timeout' : 'controller timeout';
}

/** Renderer IPC may only hit these Mihomo REST paths (query string ignored). */
const IPC_MIHOMO_ALLOW: Array<{
  methods: ReadonlyArray<string>;
  path: RegExp;
}> = [
  { methods: ['GET'], path: /^\/proxies$/ },
  { methods: ['GET'], path: /^\/proxies\/[^/]+\/delay$/ },
  { methods: ['PUT'], path: /^\/proxies\/[^/]+$/ },
  { methods: ['GET'], path: /^\/group\/[^/]+\/delay$/ },
  { methods: ['GET'], path: /^\/providers\/proxies$/ },
  { methods: ['GET'], path: /^\/providers\/proxies\/[^/]+\/healthcheck$/ },
  { methods: ['PUT'], path: /^\/providers\/proxies\/[^/]+$/ },
  { methods: ['GET'], path: /^\/rules$/ },
  { methods: ['GET'], path: /^\/providers\/rules$/ },
  { methods: ['PUT'], path: /^\/providers\/rules\/[^/]+$/ },
  { methods: ['GET'], path: /^\/connections$/ },
  { methods: ['DELETE'], path: /^\/connections(?:\/[^/]+)?$/ },
  { methods: ['GET'], path: /^\/memory$/ },
  { methods: ['GET'], path: /^\/dns\/query$/ },
];

export function assertAllowedMihomoIpc(
  method: string,
  endpoint: string,
): void {
  const raw = String(endpoint || '');
  if (raw.length > 2048 || /[\r\n\0]/.test(raw)) {
    throw new Error('Mihomo IPC path rejected.');
  }
  const pathOnly = raw.split('?')[0];
  if (pathOnly.includes('..') || pathOnly.includes('\\')) {
    throw new Error('Mihomo IPC path rejected.');
  }
  const ok = IPC_MIHOMO_ALLOW.some(
    (rule) => rule.methods.includes(method) && rule.path.test(pathOnly),
  );
  if (!ok) {
    throw new Error(`Mihomo IPC endpoint is not allowed: ${method} ${pathOnly}`);
  }
  if (pathOnly === '/dns/query') {
    const q = new URLSearchParams(raw.includes('?') ? raw.slice(raw.indexOf('?') + 1) : '');
    const name = q.get('name') ?? '';
    const type = q.get('type') ?? 'A';
    if (!/^[A-Za-z0-9._-]{1,253}$/.test(name)) {
      throw new Error('Mihomo IPC DNS name rejected.');
    }
    if (!/^(A|AAAA|CNAME|MX|TXT|NS)$/i.test(type)) {
      throw new Error('Mihomo IPC DNS type rejected.');
    }
  }
}

function mihomoRequestTimeoutMs(endpoint: string): number {
  const floor = 8000;
  if (!endpoint.includes('/delay')) return floor;
  const m = /[?&]timeout=(\d+)/.exec(endpoint);
  const probeMs = m ? Number(m[1]) : NaN;
  const probe = Number.isFinite(probeMs) && probeMs > 0 ? probeMs : 5000;
  const groupFloor = endpoint.includes('/group/') ? 65000 : floor;
  return Math.min(120000, Math.max(groupFloor, probe + 5000));
}

/**
 * Peer-change signatures on an authenticated controller request: a reset or a
 * 401 can mean the verified listener was replaced between checks. Callers must
 * drop cached peer trust so the next request re-verifies listener ownership
 * before another secret is sent.
 */
export function isPeerResetError(message: string): boolean {
  return (
    /HTTP (?:3\d\d|401)\b/.test(message) ||
    /ECONNRESET|EPIPE|socket hang up|ERR_STREAM_DESTROYED/i.test(message)
  );
}

export class MihomoController {
  private child: ChildProcess | null = null;
  private controllerHost = '127.0.0.1';
  private controllerPort = 9090;
  private controllerSecret = '';
  private stopping = false;
  private spawnError: Error | null = null;
  private peerVerified = false;
  private peerVerifiedHost = '';
  private peerVerifiedPort = 0;
  private peerVerifiedSecret = '';
  private randomizedControllerPort = false;
  private randomSessionPort = 0;
  private randomSessionHost = '';
  private configuredMixedPort = 0;
  private randomizedMixedPort = false;
  private serviceModeActive = false;
  private expectedCoreTag = '';
  onUnexpectedExit?: (code: number | null, signal: NodeJS.Signals | null) => void;

  constructor(
    readonly clashPath: string,
    readonly coreBin: string,
    private readonly serviceCtl: ServiceController,
  ) {
    this.syncControllerFromConfig();
  }

  private resetPeerTrust(): void {
    this.peerVerified = false;
    this.peerVerifiedHost = '';
    this.peerVerifiedPort = 0;
    this.peerVerifiedSecret = '';
  }

  private pickRandomPortCandidate(exclude?: number): number {
    for (let i = 0; i < 16; i++) {
      const candidate = crypto.randomInt(49152, 65536);
      if (candidate !== exclude && candidate !== this.randomSessionPort) return candidate;
    }
    return crypto.randomInt(49152, 65536);
  }

  /** Mixed port actually rendered for the running core (may change after a retry). */
  get activeMixedPort(): number {
    return this.configuredMixedPort;
  }

  get info(): ControllerInfo {
    const baseUrl = `http://${this.controllerHost}:${this.controllerPort}`;
    const wsBaseUrl = `ws://${this.controllerHost}:${this.controllerPort}`;
    return {
      host: this.controllerHost,
      port: this.controllerPort,
      secret: this.controllerSecret,
      baseUrl,
      wsBaseUrl,
    };
  }

  private syncControllerFromConfig(): void {
    const cfgPath = path.join(this.clashPath, 'config.yaml');
    if (!fs.existsSync(cfgPath)) return;
    try {
      const parsed = YAML.parse(sanitizeYamlText(fs.readFileSync(cfgPath))) as Record<
        string,
        unknown
      > | null;
      const before = `${this.controllerHost}:${this.controllerPort}:${this.controllerSecret}`;
      const ec = typeof parsed?.['external-controller'] === 'string' ? parsed['external-controller'] : '';
      if (ec) {
        const idx = ec.lastIndexOf(':');
        if (idx > 0) {
          const host = ec.slice(0, idx).replace(/^\[|\]$/g, '');
          const port = Number(ec.slice(idx + 1));
          if (port > 0 && port <= 65535) {
            this.controllerHost = host === '0.0.0.0' || host === '' ? '127.0.0.1' : host;
            this.controllerPort = port;
          }
        }
      }
      if (typeof parsed?.secret === 'string') {
        this.controllerSecret = parsed.secret;
      }
      if (before !== `${this.controllerHost}:${this.controllerPort}:${this.controllerSecret}`) {
        this.resetPeerTrust();
      }
    } catch {
      // ignore invalid config during bootstrap
    }
  }

  renderRuntimeConfig(
    profilePath: string | null,
    settings: SettingsMap,
    options?: {
      overrideControllerPort?: number;
      overrideMixedPort?: number;
      profileMeta?: { name?: string; url?: string };
    },
  ): Record<string, unknown> {
    let base: Record<string, unknown> = {};
    if (profilePath && fs.existsSync(profilePath)) {
      const parsed: unknown = YAML.parse(sanitizeYamlText(fs.readFileSync(profilePath)));
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        base = parsed as Record<string, unknown>;
      }
    }

    if (settings.mixinEnable) {
      if (settings.mixinType === 'js' && typeof settings.mixinJs === 'string') {
        base = applyJsMixin(base, settings.mixinJs, options?.profileMeta);
      } else if (typeof settings.mixin === 'string') {
        base = mergeYamlMixin(base, settings.mixin);
      }
    }

    const savedDns =
      settings.dns && typeof settings.dns === 'object' && !Array.isArray(settings.dns)
        ? (settings.dns as Record<string, unknown>)
        : {};
    // Default DNS fallback applies only when the profile has no usable dns
    // block; an existing profile/subscription dns section is never overwritten,
    // except missing bootstrap resolvers when DNS is enabled so proxy server
    // hostnames can still be resolved.
    const defaultBootstrapDns = ['223.5.5.5', '119.29.29.29'];
    if (!base.dns || typeof base.dns !== 'object' || Array.isArray(base.dns)) {
      base.dns = {
        enable: true,
        nameserver: [...defaultBootstrapDns],
        'proxy-server-nameserver': [...defaultBootstrapDns],
      };
    } else {
      const clonedDns: Record<string, unknown> = { ...(base.dns as Record<string, unknown>) };
      if (clonedDns.enable !== false) {
        if (
          !Array.isArray(clonedDns['proxy-server-nameserver']) ||
          clonedDns['proxy-server-nameserver'].length === 0
        ) {
          clonedDns['proxy-server-nameserver'] = [...defaultBootstrapDns];
        }
        if (
          !Array.isArray(clonedDns['default-nameserver']) ||
          clonedDns['default-nameserver'].length === 0
        ) {
          clonedDns['default-nameserver'] = [...defaultBootstrapDns];
        }
      }
      base.dns = clonedDns;
    }
    const existingDns = base.dns as Record<string, unknown>;

    if (settings.tunEnable) {
      const existingTun =
        base.tun && typeof base.tun === 'object' && !Array.isArray(base.tun)
          ? (base.tun as Record<string, unknown>)
          : {};
      const savedTun =
        settings.tun && typeof settings.tun === 'object' && !Array.isArray(settings.tun)
          ? (settings.tun as Record<string, unknown>)
          : {};
      // Unified TUN defaults (gvisor + fake-ip): only fill missing keys.
      base.tun = {
        stack: 'gvisor',
        'auto-route': true,
        'auto-detect-interface': true,
        'dns-hijack': ['any:53'],
        ...existingTun,
        ...savedTun,
        enable: true,
      };
      base.dns = {
        enable: true,
        'enhanced-mode': 'fake-ip',
        ...existingDns,
        ...savedDns,
      };
    } else if (base.tun && typeof base.tun === 'object' && !Array.isArray(base.tun)) {
      base.tun = { ...(base.tun as Record<string, unknown>), enable: false };
    }

    const mixedPort =
      options?.overrideMixedPort ??
      (typeof settings['mixed-port'] === 'number'
        ? settings['mixed-port']
        : typeof base['mixed-port'] === 'number'
          ? (base['mixed-port'] as number)
          : 7890);

    base['mixed-port'] = mixedPort;
    this.configuredMixedPort = typeof mixedPort === 'number' && mixedPort > 0 ? mixedPort : 0;
    this.randomizedMixedPort = options?.overrideMixedPort !== undefined;
    // Remove legacy split ports when overriding mixed-port so random port mode cannot collide.
    if (options?.overrideMixedPort) {
      delete base.port;
      delete base['socks-port'];
      delete base['redir-port'];
      delete base['tproxy-port'];
    }
    // Never inherit security-sensitive switches from a remote profile.
    base['allow-lan'] = settings['allow-lan'] === true;
    if (typeof settings.ipv6 === 'boolean') base.ipv6 = settings.ipv6;
    if (typeof base.ipv6 === 'boolean' && typeof savedDns.ipv6 !== 'boolean') {
      base.dns = { ...(base.dns as Record<string, unknown>), ipv6: base.ipv6 };
    }
    if (typeof settings['log-level'] === 'string') base['log-level'] = settings['log-level'];
    if (typeof settings.mode === 'string') base.mode = settings.mode;
    if (typeof settings.interfaceName === 'string' && settings.interfaceName.trim()) {
      const activeInterface = resolveActiveInterfaceName(settings.interfaceName);
      if (activeInterface) base['interface-name'] = activeInterface;
      else delete base['interface-name'];
    }
    if (typeof base['interface-name'] === 'string') {
      const activeInterface = resolveActiveInterfaceName(base['interface-name']);
      if (activeInterface) base['interface-name'] = activeInterface;
      else delete base['interface-name'];
    }
    const staticHosts = parseYamlMap(settings.staticHost);
    if (staticHosts && Object.keys(staticHosts).length > 0) {
      const existingHosts =
        base.hosts && typeof base.hosts === 'object' && !Array.isArray(base.hosts)
          ? (base.hosts as Record<string, unknown>)
          : {};
      base.hosts = { ...existingHosts, ...staticHosts };
    }
    // Controller endpoint and secret are owned by the app, never by the profile.
    const explicitEc =
      typeof settings['external-controller'] === 'string' &&
      settings['external-controller'].trim()
        ? settings['external-controller'].trim()
        : '';
    const randomSetting = settings.randomControllerPort;
    let externalController: string;
    if (options?.overrideControllerPort !== undefined) {
      externalController = `${this.controllerHost}:${options.overrideControllerPort}`;
      this.randomizedControllerPort = true;
      this.randomSessionPort = options.overrideControllerPort;
      this.randomSessionHost = this.controllerHost;
    } else if (randomSetting === false) {
      externalController = explicitEc || `${this.controllerHost}:9090`;
      this.randomizedControllerPort = false;
      this.randomSessionPort = 0;
      this.randomSessionHost = '';
    } else if (explicitEc && randomSetting !== true) {
      // Explicit fixed controller endpoint remains compatible (including :9090).
      externalController = explicitEc;
      this.randomizedControllerPort = false;
      this.randomSessionPort = 0;
      this.randomSessionHost = '';
    } else {
      // New installs default to a random loopback controller port.
      if (
        !this.randomizedControllerPort ||
        this.randomSessionPort <= 0 ||
        this.randomSessionHost !== this.controllerHost
      ) {
        this.randomSessionPort = this.pickRandomPortCandidate(options?.overrideMixedPort);
        this.randomSessionHost = this.controllerHost;
      }
      this.randomizedControllerPort = true;
      externalController = `${this.controllerHost}:${this.randomSessionPort}`;
    }
    const secretFromSettings =
      typeof settings.secret === 'string' && settings.secret.trim().length > 0
        ? settings.secret
        : undefined;
    let effectiveSecret =
      secretFromSettings !== undefined ? secretFromSettings : this.controllerSecret;
    if (!effectiveSecret || !effectiveSecret.trim()) {
      effectiveSecret = strongRandomSecret();
      this.controllerSecret = effectiveSecret;
    }
    // Safety net: never expose an unauthenticated or auto-secret controller on a
    // non-loopback address. Explicitly configured non-loopback endpoints with an
    // explicit secret remain compatible.
    // Listener ownership verification only supports loopback; non-loopback
    // controller endpoints would fail startup, so always clamp to 127.0.0.1.
    const parsedEc = parseControllerAddress(externalController);
    if (parsedEc && (parsedEc.host === '' || !isLoopbackHostName(parsedEc.host))) {
      externalController = `127.0.0.1:${parsedEc.port}`;
    }
    base['external-controller'] = externalController;
    base.secret = effectiveSecret;
    // The controller endpoint is owned by the app; a remote profile must not
    // add extra TLS/unix/pipe control surfaces.
    delete base['external-controller-tls'];
    delete base['external-controller-unix'];
    delete base['external-controller-pipe'];

    fs.mkdirSync(this.clashPath, { recursive: true });
    fs.writeFileSync(path.join(this.clashPath, 'config.yaml'), YAML.stringify(base), 'utf8');
    this.syncControllerFromConfig();
    return base;
  }

  async getBinaryVersion(): Promise<string> {
    try {
      const { stdout } = await execFileAsync(this.coreBin, ['-v'], {
        windowsHide: true,
        timeout: 3000,
      });
      return /^Mihomo(?:\s+Meta)?\s+(\S+)/im.exec(stdout)?.[1] ?? '';
    } catch {
      return '';
    }
  }

  readRecentLogs(maxLines: number): string[] {
    if (!Number.isFinite(maxLines) || maxLines <= 0) return [];
    const logsDir = path.join(this.clashPath, 'logs');
    // Service-mode logs live under the ProgramData service tree (readable by
    // normal users via a read-only ACE); local mode logs to the user dir.
    // Prefer whichever candidate is newest so mode switches stay correct.
    const candidates = [
      { file: path.join(serviceLogDir(), 'MihomoService.out.log'), service: true },
      { file: path.join(logsDir, 'mihomo.log'), service: false },
      { file: path.join(logsDir, 'MihomoService.out.log'), service: false },
    ];
    const existing = candidates
      .filter(({ file }) => fs.existsSync(file))
      .map(({ file, service }) => {
        let mtimeMs = 0;
        try {
          mtimeMs = fs.statSync(file).mtimeMs;
        } catch {
          // unreadable entry: keep at the end
        }
        return { file, service, mtimeMs };
      })
      .sort((a, b) => b.mtimeMs - a.mtimeMs);
    let unreadableServiceLog = false;
    for (const { file, service } of existing) {
      try {
        const stat = fs.statSync(file);
        const readSize = Math.min(stat.size, 256 * 1024);
        const fd = fs.openSync(file, 'r');
        const buf = Buffer.alloc(readSize);
        try {
          fs.readSync(fd, buf, 0, readSize, stat.size - readSize);
        } finally {
          fs.closeSync(fd);
        }
        const lines = buf
          .toString('utf8')
          .split(/\r?\n/)
          .map((l) => l.trim())
          .filter(Boolean);
        return lines.slice(-maxLines);
      } catch {
        if (service) unreadableServiceLog = true;
      }
    }
    if (unreadableServiceLog) {
      // Pre-ACL installs may still deny reads; hint instead of failing.
      return ['Service log is not readable. Repair the service to grant read access.'];
    }
    return [];
  }

  private async updateConfigControllerPort(port: number, host: string): Promise<void> {
    const cfgPath = path.join(this.clashPath, 'config.yaml');
    if (fs.existsSync(cfgPath)) {
      const parsed: unknown = YAML.parse(sanitizeYamlText(fs.readFileSync(cfgPath, 'utf8')));
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
        throw new Error('Invalid controller configuration.');
      }
      const next = { ...(parsed as Record<string, unknown>), 'external-controller': `${host}:${port}` };
      fs.writeFileSync(cfgPath, YAML.stringify(next), 'utf8');
    }
    this.controllerHost = host;
    this.controllerPort = port;
    this.resetPeerTrust();
  }

  private async updateConfigMixedPort(port: number): Promise<void> {
    const cfgPath = path.join(this.clashPath, 'config.yaml');
    if (fs.existsSync(cfgPath)) {
      const parsed: unknown = YAML.parse(sanitizeYamlText(fs.readFileSync(cfgPath, 'utf8')));
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
        throw new Error('Invalid mixed port configuration.');
      }
      const next = { ...(parsed as Record<string, unknown>), 'mixed-port': port };
      fs.writeFileSync(cfgPath, YAML.stringify(next), 'utf8');
    }
    this.configuredMixedPort = port;
  }

  private pickRandomMixedPortCandidate(): number {
    for (let i = 0; i < 16; i++) {
      const candidate = crypto.randomInt(49152, 65536);
      if (
        candidate !== this.controllerPort &&
        candidate !== this.randomSessionPort &&
        candidate !== this.configuredMixedPort
      ) {
        return candidate;
      }
    }
    return crypto.randomInt(49152, 65536);
  }

  private async prepareControllerPort(): Promise<void> {
    const host = this.controllerHost;
    if (!isLoopbackHostName(host)) {
      if (!this.randomizedControllerPort) return;
      throw new Error('Controller listener ownership verification requires a loopback address.');
    }
    const bindHost = host === 'localhost' ? '127.0.0.1' : host;
    const free = await isLoopbackPortFree(this.controllerPort, bindHost);
    if (free) {
      if (this.randomizedControllerPort) this.randomSessionPort = this.controllerPort;
      return;
    }
    if (!this.randomizedControllerPort) {
      throw new ControllerPortConflictError(this.controllerPort);
    }
    let next = 0;
    for (let i = 0; i < 8; i++) {
      const candidate = await findFreePort();
      if (candidate !== this.controllerPort) {
        next = candidate;
        break;
      }
    }
    if (!next) throw new Error('Could not allocate a free loopback controller port.');
    await this.updateConfigControllerPort(next, host);
    this.randomSessionPort = next;
  }

  async verifyLoopbackPortOwnership(
    port: number,
    host: string = this.controllerHost,
  ): Promise<{ owned: boolean; conflict: boolean }> {
    if (!isLoopbackHostName(host)) {
      throw new Error('Controller listener ownership verification requires a loopback address.');
    }
    const pids = await listLoopbackListenerPids(port);
    if (this.serviceModeActive && !this.child) {
      if (pids.length === 0) return { owned: false, conflict: false };
      if (pids.length > 1) return { owned: false, conflict: true };
      const matches = await verifyProcessMatchesExecutable(
        pids[0],
        this.coreBin,
        this.serviceCtl.serviceName,
      );
      return matches ? { owned: true, conflict: false } : { owned: false, conflict: true };
    }
    const child = this.child;
    const pid = child?.pid;
    if (!child || pid === undefined) return { owned: false, conflict: false };
    if (child.exitCode !== null || child.signalCode) return { owned: false, conflict: false };
    if (pids.length === 1 && pids[0] === pid) return { owned: true, conflict: false };
    if (pids.length > 0) return { owned: false, conflict: true };
    return { owned: false, conflict: false };
  }

  private async verifyPeerOwnership(): Promise<{ owned: boolean; conflict: boolean }> {
    return this.verifyLoopbackPortOwnership(this.controllerPort);
  }

  async assertMixedPortForSystemProxy(port: number): Promise<void> {
    const pids = await listLoopbackListenerPids(port);
    if (pids.length === 0) {
      throw new MixedPortConflictError(port, `Mixed port ${port} is not listening yet.`);
    }
    const { owned, conflict } = await this.verifyLoopbackPortOwnership(port);
    if (!owned) {
      throw new MixedPortConflictError(
        port,
        conflict
          ? `Mixed port ${port} is owned by another process (PIDs: ${pids.join(', ')}).`
          : `Mixed port ${port} is not owned by the running core.`,
      );
    }
  }

  private spawnLocalProcess(): ChildProcess {
    const logsDir = path.join(this.clashPath, 'logs');
    fs.mkdirSync(logsDir, { recursive: true });
    const logPath = path.join(logsDir, 'mihomo.log');
    rotateLogIfNeeded(logPath);
    const logFd = fs.openSync(logPath, 'a');
    let proc!: ChildProcess;
    try {
      this.spawnError = null;
      proc = spawn(this.coreBin, ['-d', this.clashPath], {
        windowsHide: true,
        cwd: path.dirname(this.coreBin),
        stdio: ['ignore', logFd, logFd],
      });
      this.child = proc;
    } finally {
      fs.closeSync(logFd);
    }
    proc.once('error', (err) => {
      if (this.child === proc) this.spawnError = err;
    });
    proc.once('exit', (code, signal) => {
      if (this.child !== proc) return;
      this.resetPeerTrust();
      if (this.stopping) return;
      this.onUnexpectedExit?.(code, signal);
    });
    return proc;
  }

  private async terminateLocalChild(): Promise<void> {
    const proc = this.child;
    this.child = null;
    this.spawnError = null;
    this.resetPeerTrust();
    if (!proc || proc.exitCode !== null || proc.signalCode || proc.killed || proc.pid === undefined) {
      return;
    }
    this.stopping = true;
    try {
      await new Promise<void>((resolve) => {
        const timer = setTimeout(resolve, 4000);
        proc.once('exit', () => {
          clearTimeout(timer);
          resolve();
        });
        proc.kill();
      });
    } finally {
      this.stopping = false;
    }
  }

  async start(useService: boolean): Promise<void> {
    const knownTag = await this.getBinaryVersion();
    if (knownTag) this.expectedCoreTag = knownTag;
    const expectedTag = knownTag || this.expectedCoreTag || undefined;

    if (useService) {
      let state: ServiceState;
      try {
        state = await this.serviceCtl.queryState();
      } catch (error) {
        if (!isServiceMissingError(error)) throw error;
        state = 'not_installed';
      }
      if (state !== 'not_installed') {
        this.serviceModeActive = true;
        const attempts =
          this.randomizedControllerPort || this.randomizedMixedPort
            ? MAX_CONTROLLER_PORT_ATTEMPTS
            : 1;
        let lastError: unknown;
        for (let attempt = 1; attempt <= attempts; attempt++) {
          await this.prepareControllerPort();
          await this.serviceCtl.start();
          try {
            await this.waitReady(150, expectedTag);
            return;
          } catch (err) {
            lastError = err;
            await this.serviceCtl.stop().catch(() => undefined);
            const errorCode = (err as { code?: string } | null)?.code;
            const controllerConflict =
              err instanceof ControllerPortConflictError || errorCode === 'PORT_CONFLICT';
            const mixedConflict =
              err instanceof MixedPortConflictError || errorCode === 'MIXED_PORT_CONFLICT';
            if (mixedConflict) {
              if (!this.randomizedMixedPort) throw err;
              if (attempt < attempts) {
                await this.updateConfigMixedPort(this.pickRandomMixedPortCandidate());
                continue;
              }
              throw err;
            }
            if (controllerConflict) {
              if (!this.randomizedControllerPort) {
                throw err instanceof ControllerPortConflictError
                  ? err
                  : new ControllerPortConflictError(this.controllerPort);
              }
              if (attempt < attempts) {
                this.randomSessionPort = 0;
                continue;
              }
            }
            throw err;
          }
        }
        throw lastError instanceof Error ? lastError : new Error(String(lastError));
      }
    }

    this.serviceModeActive = false;
    if (this.child && this.child.exitCode === null && !this.child.killed) {
      await this.waitReady(150, expectedTag);
      return;
    }

    const attempts =
      this.randomizedControllerPort || this.randomizedMixedPort
        ? MAX_CONTROLLER_PORT_ATTEMPTS
        : 1;
    let lastError: unknown;
    for (let attempt = 1; attempt <= attempts; attempt++) {
      try {
        await this.prepareControllerPort();
        this.spawnLocalProcess();
        await this.waitReady(150, expectedTag);
        return;
      } catch (err) {
        lastError = err;
        await this.terminateLocalChild();
        const errorCode = (err as { code?: string } | null)?.code;
        const controllerConflict =
          err instanceof ControllerPortConflictError || errorCode === 'PORT_CONFLICT';
        const mixedConflict =
          err instanceof MixedPortConflictError || errorCode === 'MIXED_PORT_CONFLICT';
        if (mixedConflict) {
          if (!this.randomizedMixedPort) throw err;
          if (attempt < attempts) {
            await this.updateConfigMixedPort(this.pickRandomMixedPortCandidate());
            continue;
          }
          throw err;
        }
        if (controllerConflict) {
          if (!this.randomizedControllerPort) {
            throw err instanceof ControllerPortConflictError
              ? err
              : new ControllerPortConflictError(this.controllerPort);
          }
          if (attempt < attempts) {
            this.randomSessionPort = 0;
            continue;
          }
        }
        throw err;
      }
    }
    throw lastError instanceof Error ? lastError : new Error(String(lastError));
  }

  async stop(): Promise<void> {
    this.serviceModeActive = false;
    this.randomSessionPort = 0;
    this.randomSessionHost = '';
    this.resetPeerTrust();
    await this.terminateLocalChild();
  }

  async waitReady(retries = 150, expectedTag?: string): Promise<string> {
    const tag = expectedTag || this.expectedCoreTag || undefined;
    for (let i = 0; i < retries; i++) {
      if (this.spawnError) {
        const err = this.spawnError;
        this.spawnError = null;
        throw err;
      }
      if (this.child && (this.child.exitCode !== null || this.child.signalCode)) {
        throw new Error(
          `Mihomo exited early with code ${this.child.exitCode ?? 'null'}${this.child.signalCode ? ` (${this.child.signalCode})` : ''}`,
        );
      }
      const ownership = await this.verifyPeerOwnership();
      if (ownership.conflict) {
        throw new ControllerPortConflictError(this.controllerPort);
      }
      if (ownership.owned) {
        this.peerVerified = true;
        this.peerVerifiedHost = this.controllerHost;
        this.peerVerifiedPort = this.controllerPort;
        this.peerVerifiedSecret = this.controllerSecret;
        try {
          const res = await this.requestRaw<{ version?: string }>('GET', '/version', undefined, {
            includeSecret: true,
            timeoutMs: 600,
          });
          if (res && typeof res.version === 'string' && res.version.trim()) {
            if (tag && res.version !== tag) {
              this.resetPeerTrust();
              throw new Error(`Mihomo version mismatch: expected ${tag}, got ${res.version}`);
            }
            // A mixed-port bind failure leaves mihomo alive with a healthy
            // controller, so explicitly verify the mixed listener too.
            if (this.configuredMixedPort > 0) {
              const mixed = await this.verifyLoopbackPortOwnership(
                this.configuredMixedPort,
                '127.0.0.1',
              );
              if (mixed.conflict) {
                this.resetPeerTrust();
                throw new MixedPortConflictError(
                  this.configuredMixedPort,
                  `Mixed port ${this.configuredMixedPort} is owned by another process.`,
                );
              }
              if (!mixed.owned) {
                // Not listening yet; keep polling within waitReady's budget.
                await new Promise((r) => setTimeout(r, i < 4 ? 50 : 200));
                continue;
              }
            }
            // Re-verify ownership after the first authenticated exchange so a
            // listener swapped in between the check and the request is caught.
            await this.reverifyOwnershipAfterAuth();
            return res.version;
          }
        } catch (err) {
          this.resetPeerTrust();
          if (
            err instanceof MixedPortConflictError ||
            err instanceof ControllerPortConflictError ||
            (err as { code?: string } | null)?.code === 'PORT_CONFLICT' ||
            (err as { code?: string } | null)?.code === 'MIXED_PORT_CONFLICT'
          ) {
            throw err;
          }
          if (err instanceof Error && /version mismatch/i.test(err.message)) throw err;
          if (err instanceof Error && /HTTP 401\b/i.test(err.message)) {
            throw new Error('Mihomo rejected the controller secret.');
          }
        }
      }
      if (this.child && (this.child.exitCode !== null || this.child.signalCode)) {
        throw new Error(
          `Mihomo exited early with code ${this.child.exitCode ?? 'null'}${this.child.signalCode ? ` (${this.child.signalCode})` : ''}`,
        );
      }
      await new Promise((r) => setTimeout(r, i < 4 ? 50 : 200));
    }
    throw new Error('Mihomo did not respond on the configured controller port.');
  }

  /**
   * Close the residual TOCTOU window: ownership was verified just before the
   * first authenticated request; confirm the same listener still answers
   * afterwards. Anything else clears trust and fails closed.
   */
  private async reverifyOwnershipAfterAuth(): Promise<void> {
    const ownership = await this.verifyPeerOwnership();
    if (ownership.conflict) {
      this.resetPeerTrust();
      throw new ControllerPortConflictError(this.controllerPort);
    }
    if (!ownership.owned) {
      this.resetPeerTrust();
      throw new Error('Mihomo controller peer is not verified.');
    }
  }

  private assertPeerTrusted(): void {
    if (
      !this.peerVerified ||
      this.peerVerifiedHost !== this.controllerHost ||
      this.peerVerifiedPort !== this.controllerPort ||
      this.peerVerifiedSecret !== this.controllerSecret
    ) {
      throw new Error('Mihomo controller peer is not verified.');
    }
    if (this.child && (this.child.exitCode !== null || this.child.signalCode)) {
      this.resetPeerTrust();
      throw new Error('Mihomo controller peer is not verified.');
    }
  }

  async request<T = unknown>(
    method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE',
    endpoint: string,
    body?: unknown,
  ): Promise<T> {
    this.assertPeerTrusted();
    try {
      return await this.requestRaw<T>(method, endpoint, body, { includeSecret: true });
    } catch (err) {
      // A reset or 401 can mean the verified listener was replaced mid-flight;
      // drop cached trust so the next call re-verifies ownership first.
      if (err instanceof Error && isPeerResetError(err.message)) {
        this.resetPeerTrust();
      }
      throw err;
    }
  }

  private requestRaw<T = unknown>(
    method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE',
    endpoint: string,
    body: unknown,
    options: { includeSecret: boolean; timeoutMs?: number },
  ): Promise<T> {
    const payload = body === undefined ? undefined : JSON.stringify(body);
    // Node's http.request never follows redirects, so the Authorization
    // bearer can never be replayed to another origin.
    return new Promise<T>((resolve, reject) => {
      const req = http.request(
        {
          hostname: this.controllerHost,
          port: this.controllerPort,
          path: endpoint,
          method,
          timeout: options.timeoutMs ?? mihomoRequestTimeoutMs(endpoint),
          headers: {
            ...(options.includeSecret && this.controllerSecret
              ? { Authorization: `Bearer ${this.controllerSecret}` }
              : {}),
            ...(payload
              ? {
                  'Content-Type': 'application/json',
                  'Content-Length': Buffer.byteLength(payload),
                }
              : {}),
          },
        },
        (res) => {
          const chunks: Buffer[] = [];
          const maxBodyBytes = 64 * 1024 * 1024;
          let totalBytes = 0;
          let settled = false;
          const finish = (fn: () => void) => {
            if (settled) return;
            settled = true;
            fn();
          };
          const status = res.statusCode ?? 500;
          const pathOnly = endpoint.split('?')[0];
          // Mihomo /memory is an endless chunked stream that prints one JSON
          // object per second; resolve on the first complete object and close.
          const isStreamSample = pathOnly === '/memory';
          const maybeResolveStream = (text: string): boolean => {
            if (!isStreamSample) return false;
            const firstLine = text.split(/\r?\n/).find((line) => line.trim());
            if (!firstLine) return false;
            try {
              const parsed: unknown = JSON.parse(firstLine);
              finish(() => resolve(parsed as T));
              res.destroy();
              return true;
            } catch {
              return false;
            }
          };
          res.on('data', (chunk: Buffer) => {
            totalBytes += chunk.length;
            if (totalBytes > maxBodyBytes) {
              finish(() => reject(new Error('Mihomo response exceeded size limit.')));
              res.destroy();
              return;
            }
            chunks.push(chunk);
            if (isStreamSample) {
              maybeResolveStream(Buffer.concat(chunks).toString('utf8'));
            }
          });
          res.on('error', (err) => finish(() => reject(err)));
          res.on('end', () => {
            if (settled) return;
            const text = Buffer.concat(chunks).toString('utf8');
            if (status >= 300 || status < 200) {
              finish(() => reject(new Error(`Mihomo HTTP ${status}: ${text}`)));
              return;
            }
            if (!text.trim()) {
              finish(() => resolve(undefined as T));
              return;
            }
            try {
              const parsed: unknown = JSON.parse(text);
              finish(() => resolve(parsed as T));
            } catch {
              finish(() => reject(new Error('Mihomo returned an invalid JSON response.')));
            }
          });
        },
      );
      req.on('error', reject);
      req.on('timeout', () => {
        req.destroy(new Error(mihomoTimeoutLabel(endpoint)));
      });
      if (payload) req.write(payload);
      req.end();
    });
  }

  async validate(): Promise<{ ok: boolean; output: string }> {
    try {
      const { stdout, stderr } = await execFileAsync(
        this.coreBin,
        ['-t', '-d', this.clashPath],
        { windowsHide: true, timeout: 60000 },
      );
      return { ok: true, output: `${stdout}\n${stderr}`.trim() };
    } catch (error) {
      const err = error as { stdout?: string; stderr?: string; message?: string };
      return {
        ok: false,
        output: `${err.stdout ?? ''}\n${err.stderr ?? ''}\n${err.message ?? ''}`.trim(),
      };
    }
  }

  async checkLatest(): Promise<{ latest: string }> {
    const res = await fetch('https://api.github.com/repos/MetaCubeX/mihomo/releases/latest', {
      signal: AbortSignal.timeout(20000),
    });
    if (res.status === 403 || res.status === 429) {
      const fallback = await fetch(
        'https://github.com/MetaCubeX/mihomo/releases/latest/download/version.txt',
        { signal: AbortSignal.timeout(20000) },
      );
      if (!fallback.ok) throw new Error(`GitHub HTTP ${fallback.status}`);
      const tag = (await fallback.text()).trim();
      if (!/^v\d+\.\d+\.\d+$/.test(tag)) throw new Error('Invalid release metadata.');
      return { latest: tag };
    }
    if (!res.ok) throw new Error(`GitHub HTTP ${res.status}`);
    const data = (await res.json()) as {
      tag_name?: string;
      prerelease?: boolean;
      assets?: Array<{ name?: string; digest?: string }>;
    };
    const tag = data.tag_name ?? '';
    const isArm64 = process.arch === 'arm64';
    const expectedAsset = isArm64
      ? `mihomo-windows-arm64-${tag}.zip`
      : `mihomo-windows-amd64-v1-${tag}.zip`;
    if (
      !/^v\d+\.\d+\.\d+$/.test(tag) ||
      data.prerelease ||
      !(data.assets ?? []).some(
        (a) => a.name === expectedAsset && /^sha256:[a-f\d]{64}$/.test(a.digest ?? ''),
      )
    ) {
      throw new Error('No verified Windows x64 release.');
    }
    return { latest: tag };
  }

  async applyProfile(
    profilePath: string | null,
    settings: SettingsMap,
    options?: {
      overrideControllerPort?: number;
      overrideMixedPort?: number;
      profileMeta?: { name?: string; url?: string };
    },
  ): Promise<void> {
    const cfgPath = path.join(this.clashPath, 'config.yaml');
    const previous = fs.existsSync(cfgPath) ? fs.readFileSync(cfgPath, 'utf8') : null;
    this.renderRuntimeConfig(profilePath, settings, options);
    try {
      const validation = await this.validate();
      if (!validation.ok) {
        throw new Error(validation.output || 'Invalid configuration.');
      }
      await this.request('PUT', '/configs?force=true', { path: cfgPath });
    } catch (err) {
      // Roll back config.yaml so a rejected profile cannot poison the next startup.
      try {
        if (previous !== null) {
          fs.writeFileSync(cfgPath, previous, 'utf8');
        } else if (fs.existsSync(cfgPath)) {
          fs.unlinkSync(cfgPath);
        }
      } catch {
        // ignore rollback failure
      }
      this.syncControllerFromConfig();
      throw err;
    }
  }
}
