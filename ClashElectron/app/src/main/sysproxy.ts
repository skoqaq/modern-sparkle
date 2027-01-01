import { execFile, spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { promisify } from 'node:util';
import type { TapConfig, TerminalKind } from '@shared/ipc';

const execFileAsync = promisify(execFile);

const DEFAULT_BYPASS =
  'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>';

function resolvePowerShell(): string {
  const modernShell = path.join(
    process.env.ProgramW6432 || process.env.ProgramFiles || '',
    'PowerShell',
    '7',
    'pwsh.exe',
  );
  const legacyShell = path.join(
    process.env.SystemRoot || 'C:\\Windows',
    'System32',
    'WindowsPowerShell',
    'v1.0',
    'powershell.exe',
  );
  return fs.existsSync(modernShell) ? modernShell : legacyShell;
}

function resolveGeneralScript(resourcesPath?: string): string {
  const candidates = [
    resourcesPath ? path.join(resourcesPath, 'maintenance', 'general-windows.ps1') : '',
    path.resolve(__dirname, '..', '..', '..', 'general-windows.ps1'),
  ].filter(Boolean);
  const script = candidates.find((p) => fs.existsSync(p));
  if (!script) {
    throw new Error('general-windows.ps1 not found.');
  }
  return script;
}

export function normalizeBypass(raw?: string): string {
  const cleaned = (raw ?? '')
    .split(/[\r\n;,]+/)
    .map((s) => s.trim())
    .filter(Boolean);
  if (cleaned.length === 0) return DEFAULT_BYPASS;
  return cleaned.join(';');
}

export function formatProxyServer(port: number, specifyProtocol = false): string {
  const addr = `127.0.0.1:${port}`;
  if (specifyProtocol) {
    return `http=${addr};https=${addr};socks=${addr}`;
  }
  return addr;
}

interface RegValueSnapshot {
  type: string;
  value: string;
}

async function queryRegValue(
  regExe: string,
  regKey: string,
  name: string,
): Promise<RegValueSnapshot | null> {
  try {
    const { stdout } = await execFileAsync(regExe, ['query', regKey, '/v', name], {
      windowsHide: true,
    });
    for (const line of stdout.split(/\r?\n/)) {
      const m = /^\s*(\S+)\s+(REG_[A-Z_]+)\s+(.*)$/.exec(line);
      if (m && m[1].toLowerCase() === name.toLowerCase()) {
        return { type: m[2], value: m[3] };
      }
    }
  } catch {
    return null;
  }
  return null;
}

async function restoreRegValue(
  regExe: string,
  regKey: string,
  name: string,
  prev: RegValueSnapshot | null,
): Promise<void> {
  if (prev === null) {
    await execFileAsync(regExe, ['delete', regKey, '/v', name, '/f'], {
      windowsHide: true,
    }).catch(() => undefined);
    return;
  }
  const value = prev.type === 'REG_DWORD' ? String(Number(prev.value)) : prev.value;
  await execFileAsync(
    regExe,
    ['add', regKey, '/v', name, '/t', prev.type, '/d', value, '/f'],
    { windowsHide: true },
  ).catch(() => undefined);
}

async function notifyWinInet(): Promise<void> {
  const psScript = [
    "$sig = '[DllImport(\"wininet.dll\", SetLastError=true)] public static extern bool InternetSetOption(IntPtr h, int o, IntPtr b, int l);';",
    "$t = Add-Type -MemberDefinition $sig -Name 'WinInetNotify' -Namespace 'CFW' -PassThru;",
    "if (-not $t::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)) { throw 'InternetSetOption(SETTINGS_CHANGED) failed.' };",
    "if (-not $t::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)) { throw 'InternetSetOption(REFRESH) failed.' };",
  ].join(' ');
  const psExe = resolvePowerShell();
  await execFileAsync(psExe, ['-NoProfile', '-NonInteractive', '-Command', psScript], {
    windowsHide: true,
    timeout: 8000,
  });
}

interface ProxyRegistryBackup {
  ProxyEnable: RegValueSnapshot | null;
  ProxyServer: RegValueSnapshot | null;
  ProxyOverride: RegValueSnapshot | null;
  AutoConfigURL: RegValueSnapshot | null;
}

export interface AppliedProxyFingerprint {
  ProxyEnable: string;
  ProxyServer: string;
  ProxyOverride: string;
  AutoConfigURL: string;
}

function appliedProxyPath(backupPath?: string): string | undefined {
  if (!backupPath) return undefined;
  return backupPath.endsWith('.json')
    ? backupPath.replace(/\.json$/i, '-last-applied.json')
    : `${backupPath}-last-applied.json`;
}

function loadAppliedFingerprint(backupPath?: string): AppliedProxyFingerprint | null {
  const p = appliedProxyPath(backupPath);
  if (!p) return null;
  try {
    if (!fs.existsSync(p)) return null;
    const parsed = JSON.parse(fs.readFileSync(p, 'utf8')) as AppliedProxyFingerprint;
    return parsed && typeof parsed === 'object' ? parsed : null;
  } catch {
    return null;
  }
}

function saveAppliedFingerprint(backupPath: string | undefined, fp: AppliedProxyFingerprint): void {
  const p = appliedProxyPath(backupPath);
  if (!p) return;
  try {
    fs.mkdirSync(path.dirname(p), { recursive: true });
    fs.writeFileSync(p, JSON.stringify(fp), 'utf8');
  } catch {
    // ignore persistence failure
  }
}

function clearAppliedFingerprint(backupPath?: string): void {
  const p = appliedProxyPath(backupPath);
  if (!p) return;
  try {
    fs.rmSync(p, { force: true });
  } catch {
    // ignore
  }
}

export function snapshotFingerprint(
  enable: RegValueSnapshot | null,
  server: RegValueSnapshot | null,
  override: RegValueSnapshot | null,
  autoConfig: RegValueSnapshot | null,
): AppliedProxyFingerprint {
  return {
    ProxyEnable: enable?.value ?? '',
    ProxyServer: server?.value ?? '',
    ProxyOverride: override?.value ?? '',
    AutoConfigURL: autoConfig?.value ?? '',
  };
}

export function fingerprintsMatch(
  current: AppliedProxyFingerprint,
  expected: AppliedProxyFingerprint,
): boolean {
  return (
    current.ProxyEnable === expected.ProxyEnable &&
    current.ProxyServer === expected.ProxyServer &&
    current.ProxyOverride === expected.ProxyOverride &&
    current.AutoConfigURL === expected.AutoConfigURL
  );
}

let memoryProxyBackup: ProxyRegistryBackup | null = null;

function loadProxyBackup(backupPath?: string): ProxyRegistryBackup | null {
  if (backupPath) {
    try {
      if (fs.existsSync(backupPath)) {
        const parsed = JSON.parse(fs.readFileSync(backupPath, 'utf8')) as ProxyRegistryBackup;
        if (parsed && typeof parsed === 'object') return parsed;
      }
    } catch {
      // fall through to memory snapshot
    }
  }
  return memoryProxyBackup;
}

function saveProxyBackup(backupPath: string | undefined, backup: ProxyRegistryBackup): void {
  memoryProxyBackup = backup;
  if (!backupPath) return;
  try {
    fs.mkdirSync(path.dirname(backupPath), { recursive: true });
    fs.writeFileSync(backupPath, JSON.stringify(backup), 'utf8');
  } catch {
    // memory snapshot still allows restoring within this process
  }
}

function clearProxyBackup(backupPath?: string): void {
  memoryProxyBackup = null;
  if (!backupPath) return;
  try {
    fs.rmSync(backupPath, { force: true });
  } catch {
    // ignore cleanup failure
  }
}

export async function applySystemProxy(
  enable: boolean,
  port: number,
  bypass?: string,
  proxyType: 'http' | 'pac' = 'http',
  pacUrl?: string,
  specifyProtocol = false,
  backupPath?: string,
): Promise<void> {
  const trimmedPacUrl = pacUrl?.trim() ?? '';
  if (enable && proxyType === 'pac' && !trimmedPacUrl) {
    throw new Error('PAC URL is required when proxyType is pac.');
  }
  if (enable && proxyType !== 'pac' && (!Number.isInteger(port) || port < 1 || port > 65535)) {
    throw new Error(`Invalid proxy port: ${port}`);
  }
  if (process.platform !== 'win32') return;
  const regKey = 'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings';
  const regExe = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'reg.exe');

  if (enable) {
    const prevProxyEnable = await queryRegValue(regExe, regKey, 'ProxyEnable');
    const prevAutoConfig = await queryRegValue(regExe, regKey, 'AutoConfigURL');
    const prevProxyServer = await queryRegValue(regExe, regKey, 'ProxyServer');
    const prevProxyOverride = await queryRegValue(regExe, regKey, 'ProxyOverride');
    const existingBackup = loadProxyBackup(backupPath);
    const touched: Array<{ name: string; prev: RegValueSnapshot | null }> = [];

    try {
      if (proxyType === 'pac') {
        touched.push({ name: 'ProxyEnable', prev: prevProxyEnable });
        await execFileAsync(
          regExe,
          ['add', regKey, '/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '0', '/f'],
          { windowsHide: true },
        );
        touched.push({ name: 'AutoConfigURL', prev: prevAutoConfig });
        await execFileAsync(
          regExe,
          ['add', regKey, '/v', 'AutoConfigURL', '/t', 'REG_SZ', '/d', trimmedPacUrl, '/f'],
          { windowsHide: true },
        );
      } else {
        const server = formatProxyServer(port, specifyProtocol);
        const override = normalizeBypass(bypass);
        if (prevAutoConfig !== null) {
          touched.push({ name: 'AutoConfigURL', prev: prevAutoConfig });
          await execFileAsync(
            regExe,
            ['delete', regKey, '/v', 'AutoConfigURL', '/f'],
            { windowsHide: true },
          );
        }
        touched.push({ name: 'ProxyEnable', prev: prevProxyEnable });
        await execFileAsync(
          regExe,
          ['add', regKey, '/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '1', '/f'],
          { windowsHide: true },
        );
        touched.push({ name: 'ProxyServer', prev: prevProxyServer });
        await execFileAsync(
          regExe,
          ['add', regKey, '/v', 'ProxyServer', '/t', 'REG_SZ', '/d', server, '/f'],
          { windowsHide: true },
        );
        touched.push({ name: 'ProxyOverride', prev: prevProxyOverride });
        await execFileAsync(
          regExe,
          ['add', regKey, '/v', 'ProxyOverride', '/t', 'REG_SZ', '/d', override, '/f'],
          { windowsHide: true },
        );
      }
      await notifyWinInet();
      if (!existingBackup) {
        saveProxyBackup(backupPath, {
          ProxyEnable: prevProxyEnable,
          ProxyServer: prevProxyServer,
          ProxyOverride: prevProxyOverride,
          AutoConfigURL: prevAutoConfig,
        });
      }
      const appliedEnable = await queryRegValue(regExe, regKey, 'ProxyEnable');
      const appliedServer = await queryRegValue(regExe, regKey, 'ProxyServer');
      const appliedOverride = await queryRegValue(regExe, regKey, 'ProxyOverride');
      const appliedAuto = await queryRegValue(regExe, regKey, 'AutoConfigURL');
      saveAppliedFingerprint(
        backupPath,
        snapshotFingerprint(appliedEnable, appliedServer, appliedOverride, appliedAuto),
      );
    } catch (err) {
      for (let i = touched.length - 1; i >= 0; i--) {
        await restoreRegValue(regExe, regKey, touched[i].name, touched[i].prev);
      }
      await notifyWinInet().catch(() => undefined);
      throw err;
    }
    return;
  }

  const applied = loadAppliedFingerprint(backupPath);
  if (applied) {
    const currentEnable = await queryRegValue(regExe, regKey, 'ProxyEnable');
    const currentServer = await queryRegValue(regExe, regKey, 'ProxyServer');
    const currentOverride = await queryRegValue(regExe, regKey, 'ProxyOverride');
    const currentAuto = await queryRegValue(regExe, regKey, 'AutoConfigURL');
    const current = snapshotFingerprint(
      currentEnable,
      currentServer,
      currentOverride,
      currentAuto,
    );
    if (!fingerprintsMatch(current, applied)) {
      clearProxyBackup(backupPath);
      clearAppliedFingerprint(backupPath);
      return;
    }
  }

  const backup = loadProxyBackup(backupPath);
  if (backup) {
    for (const name of ['ProxyEnable', 'ProxyServer', 'ProxyOverride', 'AutoConfigURL'] as const) {
      await restoreRegValue(regExe, regKey, name, backup[name] ?? null);
    }
    clearProxyBackup(backupPath);
    clearAppliedFingerprint(backupPath);
    await notifyWinInet().catch(() => undefined);
    return;
  }

  await execFileAsync(
    regExe,
    ['add', regKey, '/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '0', '/f'],
    { windowsHide: true },
  );
  await execFileAsync(
    regExe,
    ['delete', regKey, '/v', 'AutoConfigURL', '/f'],
    { windowsHide: true },
  ).catch(() => undefined);
  await notifyWinInet().catch(() => undefined);
}

export function getLanIps(): string[] {
  const ifaces = os.networkInterfaces();
  const out: string[] = [];
  for (const entries of Object.values(ifaces)) {
    if (!entries) continue;
    for (const info of entries) {
      if (info.family === 'IPv4' && !info.internal && info.address) {
        out.push(info.address);
      }
    }
  }
  return [...new Set(out)];
}

export async function runWindowsHelper(
  action: 'FirewallStatus' | 'FirewallAdd' | 'FirewallRemove' | 'TapInstall' | 'TapRemove' | 'Terminal',
  edition: 'Classic' | 'MIUIX',
  resourcesPath?: string,
  data?: Record<string, unknown>,
): Promise<string> {
  if (process.platform !== 'win32') return '';
  const script = resolveGeneralScript(resourcesPath);
  const psExe = resolvePowerShell();
  const args = [
    '-NoProfile',
    '-NonInteractive',
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    script,
    '-Action',
    action,
    '-Edition',
    edition,
  ];
  if (data && Object.keys(data).length > 0) {
    args.push('-Request', Buffer.from(JSON.stringify(data), 'utf8').toString('base64'));
  }
  const { stdout } = await execFileAsync(psExe, args, {
    windowsHide: true,
    timeout: 180000,
  });
  return stdout.trim();
}

export async function openTerminalWithProxy(
  port: number,
  options: { terminal?: TerminalKind; admin?: boolean } = {},
  edition: 'Classic' | 'MIUIX' = 'MIUIX',
  resourcesPath?: string,
): Promise<void> {
  if (!(port >= 1 && port <= 65535)) {
    throw new Error('Set a mixed port before opening a terminal.');
  }
  const terminal: TerminalKind = options.terminal || 'PowerShell';
  if (process.platform === 'win32' && options.admin) {
    await runWindowsHelper('Terminal', edition, resourcesPath, {
      terminal,
      port,
      admin: true,
    });
    return;
  }

  const httpProxy = `http://127.0.0.1:${port}`;
  const socksProxy = `socks5://127.0.0.1:${port}`;
  const env = {
    ...process.env,
    http_proxy: httpProxy,
    https_proxy: httpProxy,
    HTTP_PROXY: httpProxy,
    HTTPS_PROXY: httpProxy,
    all_proxy: socksProxy,
    ALL_PROXY: socksProxy,
  };
  const work = os.homedir();
  if (process.platform === 'win32') {
    const root = process.env.SystemRoot || 'C:\\Windows';
    const cmdExe = path.join(root, 'System32', 'cmd.exe');
    const psExe = resolvePowerShell();
    const wtExe = path.join(process.env.LOCALAPPDATA || '', 'Microsoft', 'WindowsApps', 'wt.exe');

    if (terminal === 'CMD' && fs.existsSync(cmdExe)) {
      spawn(cmdExe, [], { cwd: work, env, detached: true, stdio: 'ignore', windowsHide: false }).unref();
      return;
    }
    if (terminal === 'Windows Terminal' && fs.existsSync(wtExe)) {
      spawn(wtExe, ['-w', 'new', 'new-tab', '--inheritEnvironment', '-d', work], {
        cwd: work,
        env,
        detached: true,
        stdio: 'ignore',
        windowsHide: false,
      }).unref();
      return;
    }
    if (fs.existsSync(psExe)) {
      spawn(psExe, [], { cwd: work, env, detached: true, stdio: 'ignore', windowsHide: false }).unref();
      return;
    }
    spawn(cmdExe, [], { cwd: work, env, detached: true, stdio: 'ignore', windowsHide: false }).unref();
    return;
  }
  spawn('sh', [], { cwd: work, env, detached: true, stdio: 'ignore' }).unref();
}

export async function launchUwpLoopback(resourcesPath?: string): Promise<void> {
  const candidates = [
    resourcesPath
      ? path.join(resourcesPath, 'static', 'files', 'win', 'common', 'EnableLoopback.exe')
      : '',
    path.resolve(__dirname, '..', '..', '..', 'static', 'files', 'win', 'common', 'EnableLoopback.exe'),
  ].filter(Boolean);
  const exe = candidates.find((p) => fs.existsSync(p));
  if (!exe) {
    throw new Error('EnableLoopback.exe not found in application resources.');
  }
  const { code } = await new Promise<{ code: number | null }>((resolve, reject) => {
    const child = spawn(exe, [], { detached: true, stdio: 'ignore' });
    child.once('error', reject);
    child.once('spawn', () => {
      child.unref();
      resolve({ code: 0 });
    });
  }).catch(() => ({ code: -1 }));
  if (code === -1) {
    throw new Error('EnableLoopback.exe failed to start.');
  }
}

export async function runFirewallScript(
  action: 'FirewallStatus' | 'FirewallAdd' | 'FirewallRemove',
  edition: 'Classic' | 'MIUIX',
  resourcesPath?: string,
): Promise<boolean> {
  const stdout = await runWindowsHelper(action, edition, resourcesPath);
  if (action === 'FirewallStatus') {
    return stdout.toLowerCase() === 'true';
  }
  return action === 'FirewallAdd';
}

export async function runTapScript(
  action: 'install' | 'remove',
  config: TapConfig,
  edition: 'Classic' | 'MIUIX',
  resourcesPath?: string,
): Promise<void> {
  await runWindowsHelper(action === 'install' ? 'TapInstall' : 'TapRemove', edition, resourcesPath, {
    ip: config.ip || '10.0.0.1',
    subnet: config.subnet || '255.255.255.0',
    gateway: config.gateway || '10.0.0.0',
  });
}
