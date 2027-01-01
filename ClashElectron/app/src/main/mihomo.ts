import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import path from 'node:path';
import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { promisify } from 'node:util';
import YAML from 'yaml';
import { sanitizeYamlText } from '@shared/yaml-sanitize';
import type { ControllerInfo, ServiceState, SettingsMap } from '@shared/types';
import { runJsSandbox } from './js-sandbox';
import { isServiceMissingError, ServiceController } from './service';

const execFileAsync = promisify(execFile);

export const MAX_LOG_BYTES = 8 * 1024 * 1024;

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

export function parseControllerAddress(ec: string): { host: string; port: number } | null {
  const idx = ec.lastIndexOf(':');
  if (idx <= 0) return null;
  const rawHost = ec.slice(0, idx).replace(/^\[|\]$/g, '');
  const port = Number(ec.slice(idx + 1));
  if (!Number.isInteger(port) || port < 1 || port > 65535) return null;
  return { host: rawHost === '' || rawHost === '0.0.0.0' ? rawHost : rawHost, port };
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

export class MihomoController {
  private child: ChildProcess | null = null;
  private controllerHost = '127.0.0.1';
  private controllerPort = 9090;
  private controllerSecret = '';
  private stopping = false;
  private spawnError: Error | null = null;
  onUnexpectedExit?: (code: number | null, signal: NodeJS.Signals | null) => void;

  constructor(
    readonly clashPath: string,
    readonly coreBin: string,
    private readonly serviceCtl: ServiceController,
  ) {
    this.syncControllerFromConfig();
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

    if (settings.tunEnable) {
      const existingTun =
        base.tun && typeof base.tun === 'object' && !Array.isArray(base.tun)
          ? (base.tun as Record<string, unknown>)
          : {};
      const savedTun =
        settings.tun && typeof settings.tun === 'object' && !Array.isArray(settings.tun)
          ? (settings.tun as Record<string, unknown>)
          : {};
      base.tun = {
        stack: 'system',
        'auto-route': true,
        'auto-detect-interface': true,
        ...existingTun,
        ...savedTun,
        enable: true,
      };
      const existingDns =
        base.dns && typeof base.dns === 'object' && !Array.isArray(base.dns)
          ? (base.dns as Record<string, unknown>)
          : {};
      const savedDns =
        settings.dns && typeof settings.dns === 'object' && !Array.isArray(settings.dns)
          ? (settings.dns as Record<string, unknown>)
          : {};
      if (existingDns.enable !== true || Object.keys(savedDns).length > 0) {
        base.dns = {
          'enhanced-mode': 'fake-ip',
          nameserver: ['114.114.114.114', '223.5.5.5', '8.8.8.8'],
          ...existingDns,
          ...savedDns,
          enable: true,
        };
      }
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
    // Remove legacy split ports when overriding mixed-port so random port mode cannot collide.
    if (options?.overrideMixedPort) {
      delete base.port;
      delete base['socks-port'];
      delete base['redir-port'];
      delete base['tproxy-port'];
    }
    if (typeof settings['allow-lan'] === 'boolean') base['allow-lan'] = settings['allow-lan'];
    if (typeof settings.ipv6 === 'boolean') base.ipv6 = settings.ipv6;
    if (typeof settings['log-level'] === 'string') base['log-level'] = settings['log-level'];
    if (typeof settings.mode === 'string') base.mode = settings.mode;
    if (typeof settings.interfaceName === 'string' && settings.interfaceName.trim()) {
      base['interface-name'] = settings.interfaceName.trim();
    }
    const staticHosts = parseYamlMap(settings.staticHost);
    if (staticHosts && Object.keys(staticHosts).length > 0) {
      const existingHosts =
        base.hosts && typeof base.hosts === 'object' && !Array.isArray(base.hosts)
          ? (base.hosts as Record<string, unknown>)
          : {};
      base.hosts = { ...existingHosts, ...staticHosts };
    }
    let externalController =
      options?.overrideControllerPort !== undefined
        ? `${this.controllerHost}:${options.overrideControllerPort}`
        : typeof settings['external-controller'] === 'string' &&
            settings['external-controller'].trim()
          ? settings['external-controller'].trim()
          : null;
    if (!externalController) {
      externalController =
        settings.randomControllerPort || !base['external-controller']
          ? `${this.controllerHost}:${this.controllerPort}`
          : String(base['external-controller']);
    }
    const secretFromSettings = typeof settings.secret === 'string' ? settings.secret : undefined;
    const effectiveSecret =
      secretFromSettings !== undefined
        ? secretFromSettings
        : typeof base.secret === 'string'
          ? base.secret
          : this.controllerSecret;
    // Safety net: never expose an unauthenticated controller on a non-loopback address.
    const parsedEc = parseControllerAddress(externalController);
    if (parsedEc && !isLoopbackHostName(parsedEc.host) && !effectiveSecret) {
      externalController = `127.0.0.1:${parsedEc.port}`;
    }
    base['external-controller'] = externalController;
    if (secretFromSettings !== undefined) {
      base.secret = secretFromSettings;
    } else if (this.controllerSecret && base.secret === undefined) {
      base.secret = this.controllerSecret;
    }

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
    const candidates = [
      path.join(logsDir, 'mihomo.log'),
      path.join(logsDir, 'MihomoService.out.log'),
    ];
    for (const file of candidates) {
      if (!fs.existsSync(file)) continue;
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
        // ignore read error
      }
    }
    return [];
  }

  async start(useService: boolean): Promise<void> {
    if (useService) {
      let state: ServiceState;
      try {
        state = await this.serviceCtl.queryState();
      } catch (error) {
        if (!isServiceMissingError(error)) throw error;
        state = 'not_installed';
      }
      if (state !== 'not_installed') {
        await this.serviceCtl.start();
        await this.waitReady();
        return;
      }
    }

    if (this.child && this.child.exitCode === null && !this.child.killed) {
      await this.waitReady();
      return;
    }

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
      if (this.child !== proc || this.stopping) return;
      this.onUnexpectedExit?.(code, signal);
    });
    await this.waitReady();
  }

  async stop(): Promise<void> {
    if (this.child) {
      const proc = this.child;
      this.child = null;
      this.spawnError = null;
      this.stopping = true;
      try {
        if (proc.exitCode === null && !proc.killed && proc.pid !== undefined) {
          await new Promise<void>((resolve) => {
            const timer = setTimeout(resolve, 4000);
            proc.once('exit', () => {
              clearTimeout(timer);
              resolve();
            });
            proc.kill();
          });
        }
      } finally {
        this.stopping = false;
      }
    }
  }

  async waitReady(retries = 150, expectedTag?: string): Promise<string> {
    for (let i = 0; i < retries; i++) {
      if (this.spawnError) {
        const err = this.spawnError;
        this.spawnError = null;
        throw err;
      }
      if (this.child && this.child.exitCode !== null) {
        throw new Error(`Mihomo exited early with code ${this.child.exitCode}`);
      }
      try {
        const res = await this.request<{ version?: string }>('GET', '/version');
        if (res?.version && (!expectedTag || res.version === expectedTag)) {
          return res.version;
        }
      } catch {
        // retry
      }
      await new Promise((r) => setTimeout(r, i < 4 ? 50 : 200));
    }
    throw new Error('Mihomo did not respond on the configured controller port.');
  }

  async request<T = unknown>(
    method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE',
    endpoint: string,
    body?: unknown,
  ): Promise<T> {
    const payload = body === undefined ? undefined : JSON.stringify(body);
    return new Promise<T>((resolve, reject) => {
      const req = http.request(
        {
          hostname: this.controllerHost,
          port: this.controllerPort,
          path: endpoint,
          method,
          timeout: mihomoRequestTimeoutMs(endpoint),
          headers: {
            ...(this.controllerSecret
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
          res.on('data', (chunk: Buffer) => chunks.push(chunk));
          res.on('end', () => {
            const text = Buffer.concat(chunks).toString('utf8');
            if ((res.statusCode ?? 500) >= 400) {
              reject(new Error(`Mihomo HTTP ${res.statusCode}: ${text}`));
              return;
            }
            if (!text.trim()) {
              resolve(undefined as T);
              return;
            }
            try {
              resolve(JSON.parse(text) as T);
            } catch {
              resolve(text as T);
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
