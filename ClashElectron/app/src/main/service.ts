import { execFile } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { promisify } from 'node:util';
import type { AppEdition, ServiceState } from '@shared/types';

const execFileAsync = promisify(execFile);

export function parseScQueryOutput(stdout: string): ServiceState {
  const values = [...stdout.matchAll(/^\s*[^:\r\n]+:\s*(\d+)\s+/gm)];
  const code = Number(values[1]?.[1] ?? 0);
  switch (code) {
    case 1:
      return 'stopped';
    case 2:
      return 'start_pending';
    case 3:
      return 'stop_pending';
    case 4:
      return 'running';
    default:
      return 'not_installed';
  }
}

export class ServiceController {
  readonly serviceName: string;
  private readonly scExe: string;
  private lastState: ServiceState = 'not_installed';
  private onChange?: (state: ServiceState) => void;

  constructor(
    private readonly edition: AppEdition,
    onChange?: (state: ServiceState) => void,
  ) {
    this.serviceName = `CFWMihomo${edition}`;
    this.scExe = path.join(
      process.env.SystemRoot || 'C:\\Windows',
      'System32',
      'sc.exe',
    );
    this.onChange = onChange;
  }

  get state(): ServiceState {
    return this.lastState;
  }

  private setState(next: ServiceState): ServiceState {
    if (next !== this.lastState) {
      this.lastState = next;
      this.onChange?.(next);
    }
    return next;
  }

  async queryState(): Promise<ServiceState> {
    if (process.platform !== 'win32') {
      return this.setState('not_installed');
    }
    try {
      const { stdout } = await execFileAsync(
        this.scExe,
        ['query', this.serviceName],
        { windowsHide: true, timeout: 10000 },
      );
      return this.setState(parseScQueryOutput(stdout));
    } catch (error) {
      const err = error as { code?: number };
      if (err.code === 1060) {
        return this.setState('not_installed');
      }
      throw error;
    }
  }

  async waitForState(target: ServiceState, retries = 60, intervalMs = 250): Promise<ServiceState> {
    for (let i = 0; i < retries; i++) {
      const cur = await this.queryState();
      if (cur === target) return cur;
      if (target === 'running' && cur === 'stopped') {
        throw new Error('The service stopped during startup.');
      }
      await new Promise((r) => setTimeout(r, intervalMs));
    }
    throw new Error(`Timed out waiting for service state: ${target}`);
  }

  async start(): Promise<void> {
    const cur = await this.queryState();
    if (cur === 'running') return;
    if (cur === 'not_installed') {
      throw new Error('Service is not installed.');
    }
    if (cur !== 'start_pending') {
      await execFileAsync(this.scExe, ['start', this.serviceName], {
        windowsHide: true,
        timeout: 15000,
      });
    }
    await this.waitForState('running');
  }

  async stop(): Promise<void> {
    const cur = await this.queryState();
    if (cur === 'stopped' || cur === 'not_installed') return;
    if (cur !== 'stop_pending') {
      await execFileAsync(this.scExe, ['stop', this.serviceName], {
        windowsHide: true,
        timeout: 15000,
      });
    }
    await this.waitForState('stopped');
  }

  async runMaintenance(
    action: 'install' | 'reinstall' | 'uninstall',
    resourcesPath: string,
    configDir: string,
    corePath: string,
  ): Promise<void> {
    if (process.platform !== 'win32') {
      throw new Error('Service management is only supported on Windows.');
    }
    const script = path.join(resourcesPath, 'maintenance', 'maintenance.ps1');
    if (!fs.existsSync(script)) {
      throw new Error(`maintenance.ps1 not found at ${script}`);
    }
    const psExe = fs.existsSync('C:\\Program Files\\PowerShell\\7\\pwsh.exe')
      ? 'C:\\Program Files\\PowerShell\\7\\pwsh.exe'
      : 'powershell.exe';
    const mappedAction = action === 'uninstall' ? 'remove-service' : action === 'reinstall' ? 'update-service' : 'install-service';
    await execFileAsync(
      psExe,
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        script,
        '-Action',
        mappedAction,
        '-Edition',
        this.edition,
        '-ConfigDir',
        configDir,
        '-CorePath',
        corePath,
      ],
      { windowsHide: false, timeout: 60000 },
    );
    await this.queryState().catch(() => 'not_installed');
  }

  needsUpdate(configDir: string, resourcesPath: string, corePath: string): boolean {
    try {
      const xmlPath = path.join(resourcesPath, 'maintenance', 'MihomoService.xml');
      if (!fs.existsSync(xmlPath)) return false;
      const esc = (s: string) =>
        s
          .replace(/&/g, '&amp;')
          .replace(/</g, '&lt;')
          .replace(/>/g, '&gt;')
          .replace(/"/g, '&quot;')
          .replace(/'/g, '&apos;');
      const fullDir = path.resolve(configDir);
      const expected = `<service><id>${this.serviceName}</id><name>CFW Mihomo ${this.edition}</name><description>Mihomo proxy core</description><executable>${esc(corePath)}</executable><arguments>-d &quot;${esc(fullDir)}&quot;</arguments><workingdirectory>${esc(fullDir)}</workingdirectory><logpath>${esc(fullDir)}\\logs</logpath><log mode="roll"></log><stoptimeout>10 sec</stoptimeout></service>`;
      return fs.readFileSync(xmlPath, 'utf8').trim() !== expected;
    } catch {
      return false;
    }
  }
}
