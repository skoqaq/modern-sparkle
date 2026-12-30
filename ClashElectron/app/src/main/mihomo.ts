import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { promisify } from 'node:util';
import YAML from 'yaml';
import { sanitizeYamlText } from '@shared/yaml-sanitize';
import type { ControllerInfo, SettingsMap } from '@shared/types';
import { ServiceController } from './service';

const execFileAsync = promisify(execFile);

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

export function resolveMihomoBinary(resourcesPath?: string): string {
  const envBin = process.env.CFW_MIHOMO_BIN;
  if (envBin && fs.existsSync(envBin)) return envBin;

  const candidates = [
    resourcesPath ? path.join(resourcesPath, 'static', 'files', 'win', 'x64', 'mihomo.exe') : '',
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

export class MihomoController {
  private child: ChildProcess | null = null;
  private controllerHost = '127.0.0.1';
  private controllerPort = 9090;
  private controllerSecret = '';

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
    options?: { overrideControllerPort?: number },
  ): Record<string, unknown> {
    let base: Record<string, unknown> = {};
    if (profilePath && fs.existsSync(profilePath)) {
      const parsed: unknown = YAML.parse(sanitizeYamlText(fs.readFileSync(profilePath)));
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        base = parsed as Record<string, unknown>;
      }
    }

    if (settings.mixinEnable && typeof settings.mixin === 'string') {
      base = mergeYamlMixin(base, settings.mixin);
    }

    const mixedPort =
      typeof settings['mixed-port'] === 'number'
        ? settings['mixed-port']
        : typeof base['mixed-port'] === 'number'
          ? (base['mixed-port'] as number)
          : 7890;

    base['mixed-port'] = mixedPort;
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
    if (options?.overrideControllerPort) {
      base['external-controller'] = `${this.controllerHost}:${options.overrideControllerPort}`;
    } else if (settings.randomControllerPort || !base['external-controller']) {
      base['external-controller'] = `${this.controllerHost}:${this.controllerPort}`;
    }
    if (this.controllerSecret && base.secret === undefined) {
      base.secret = this.controllerSecret;
    }

    fs.mkdirSync(this.clashPath, { recursive: true });
    fs.writeFileSync(path.join(this.clashPath, 'config.yaml'), YAML.stringify(base), 'utf8');
    this.syncControllerFromConfig();
    return base;
  }

  async start(useService: boolean): Promise<void> {
    if (useService) {
      const state = await this.serviceCtl.queryState().catch(() => 'not_installed');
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
    const logFd = fs.openSync(path.join(logsDir, 'mihomo.log'), 'a');
    try {
      this.child = spawn(this.coreBin, ['-d', this.clashPath], {
        windowsHide: true,
        cwd: path.dirname(this.coreBin),
        stdio: ['ignore', logFd, logFd],
      });
    } finally {
      fs.closeSync(logFd);
    }
    await this.waitReady();
  }

  async stop(): Promise<void> {
    if (this.child) {
      const proc = this.child;
      this.child = null;
      if (proc.exitCode === null && !proc.killed) {
        await new Promise<void>((resolve) => {
          const timer = setTimeout(resolve, 4000);
          proc.once('exit', () => {
            clearTimeout(timer);
            resolve();
          });
          proc.kill();
        });
      }
    }
  }

  async waitReady(retries = 60, intervalMs = 150): Promise<string> {
    for (let i = 0; i < retries; i++) {
      if (this.child && this.child.exitCode !== null) {
        throw new Error(`Mihomo exited early with code ${this.child.exitCode}`);
      }
      try {
        const res = await this.request<{ version?: string }>('GET', '/version');
        if (res?.version) return res.version;
      } catch {
        // retry
      }
      await new Promise((r) => setTimeout(r, intervalMs));
    }
    throw new Error('Mihomo controller did not respond in time.');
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
          timeout: 8000,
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
        req.destroy(new Error('Mihomo API request timed out'));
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
        { windowsHide: true, timeout: 30000 },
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
      signal: AbortSignal.timeout(15000),
    });
    if (!res.ok) throw new Error(`GitHub HTTP ${res.status}`);
    const data = (await res.json()) as { tag_name?: string };
    return { latest: data.tag_name ?? '' };
  }

  async applyProfile(profilePath: string | null, settings: SettingsMap): Promise<void> {
    this.renderRuntimeConfig(profilePath, settings);
    await this.request('PUT', '/configs?force=true', {
      path: path.join(this.clashPath, 'config.yaml'),
    });
  }
}
