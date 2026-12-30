import { execFile, spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);

const DEFAULT_BYPASS =
  'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>';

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

export async function applySystemProxy(
  enable: boolean,
  port: number,
  bypass?: string,
  proxyType: 'http' | 'pac' = 'http',
  pacUrl?: string,
  specifyProtocol = false,
): Promise<void> {
  if (process.platform !== 'win32') return;
  const regKey = 'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings';
  const regExe = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'reg.exe');

  if (enable && proxyType === 'pac' && pacUrl) {
    await execFileAsync(
      regExe,
      ['add', regKey, '/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '0', '/f'],
      { windowsHide: true },
    );
    await execFileAsync(
      regExe,
      ['add', regKey, '/v', 'AutoConfigURL', '/t', 'REG_SZ', '/d', pacUrl, '/f'],
      { windowsHide: true },
    );
  } else if (enable) {
    const server = formatProxyServer(port, specifyProtocol);
    const override = normalizeBypass(bypass);
    await execFileAsync(
      regExe,
      ['delete', regKey, '/v', 'AutoConfigURL', '/f'],
      { windowsHide: true },
    ).catch(() => undefined);
    await execFileAsync(
      regExe,
      ['add', regKey, '/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '1', '/f'],
      { windowsHide: true },
    );
    await execFileAsync(
      regExe,
      ['add', regKey, '/v', 'ProxyServer', '/t', 'REG_SZ', '/d', server, '/f'],
      { windowsHide: true },
    );
    await execFileAsync(
      regExe,
      ['add', regKey, '/v', 'ProxyOverride', '/t', 'REG_SZ', '/d', override, '/f'],
      { windowsHide: true },
    );
  } else {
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
  }

  const psScript = [
    "$sig = '[DllImport(\"wininet.dll\", SetLastError=true)] public static extern bool InternetSetOption(IntPtr h, int o, IntPtr b, int l);';",
    "$t = Add-Type -MemberDefinition $sig -Name 'WinInetNotify' -Namespace 'CFW' -PassThru;",
    '$null = $t::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0);',
    '$null = $t::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0);',
  ].join(' ');
  const psExe = fs.existsSync('C:\\Program Files\\PowerShell\\7\\pwsh.exe')
    ? 'C:\\Program Files\\PowerShell\\7\\pwsh.exe'
    : 'powershell.exe';
  await execFileAsync(psExe, ['-NoProfile', '-NonInteractive', '-Command', psScript], {
    windowsHide: true,
    timeout: 8000,
  }).catch(() => undefined);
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

export function openTerminalWithProxy(port: number): void {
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
  if (process.platform === 'win32') {
    const pwshPath = 'C:\\Program Files\\PowerShell\\7\\pwsh.exe';
    if (fs.existsSync(pwshPath)) {
      spawn('cmd.exe', ['/c', 'start', '', pwshPath, '-NoExit'], {
        cwd: os.homedir(),
        env,
        detached: true,
        stdio: 'ignore',
        windowsHide: true,
      }).unref();
      return;
    }
    spawn('cmd.exe', ['/c', 'start', 'cmd.exe'], {
      cwd: os.homedir(),
      env,
      detached: true,
      stdio: 'ignore',
      windowsHide: true,
    }).unref();
    return;
  }
  spawn('sh', [], { cwd: os.homedir(), env, detached: true, stdio: 'ignore' }).unref();
}

export function launchUwpLoopback(resourcesPath?: string): void {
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
  spawn(exe, [], { detached: true, stdio: 'ignore' }).unref();
}
