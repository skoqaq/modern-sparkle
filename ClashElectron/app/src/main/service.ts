import { execFile } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { promisify } from 'node:util';
import type { AppEdition, ServiceState } from '@shared/types';

const execFileAsync = promisify(execFile);

export function serviceLogDir(): string {
  const programData = process.env.ProgramData || 'C:\\ProgramData';
  return path.win32.join(
    programData,
    'ModernSparkle',
    'ClashElectron',
    'Service',
    'Logs',
  );
}

export function isServiceMissingError(error: unknown): boolean {
  const err = error as { code?: number | string; status?: number };
  return err.code === 1060 || err.status === 1060;
}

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

function collapseScText(value: unknown): string {
  return String(value ?? '')
    .replace(/\s+/g, ' ')
    .trim();
}

export function formatServiceCommandError(
  action: string,
  serviceName: string,
  error: unknown,
): string {
  const err = error as {
    status?: number;
    code?: string | number;
    stdout?: string;
    stderr?: string;
    message?: string;
  };
  const status = err.status ?? (typeof err.code === 'number' ? err.code : undefined);
  const detail = [collapseScText(err.stderr), collapseScText(err.stdout)].filter(Boolean).join(' | ');
  const prefix = `sc.exe ${action} ${serviceName} failed`;
  if (status !== undefined) {
    return detail ? `${prefix} (${status}): ${detail}` : `${prefix} (${status})`;
  }
  return detail ? `${prefix}: ${detail}` : `${prefix}: ${collapseScText(err.message) || 'unknown error'}`;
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
        throw new Error('The service stopped during startup. Check its log.');
      }
      if (target === 'running' && cur === 'not_installed') {
        throw new Error('Service is not installed.');
      }
      await new Promise((r) => setTimeout(r, intervalMs));
    }
    throw new Error('Windows did not confirm the service state.');
  }

  async start(): Promise<void> {
    const cur = await this.queryState();
    if (cur === 'running') return;
    if (cur === 'not_installed') {
      throw new Error('Service is not installed.');
    }
    if (cur !== 'start_pending') {
      try {
        await execFileAsync(this.scExe, ['start', this.serviceName], {
          windowsHide: true,
          timeout: 30000,
        });
      } catch (error) {
        // `sc start` can report 1053/1056 even though SCM accepted the start or
        // the service is already transitioning. Trust the service state before
        // treating it as a failure and falling back to a duplicate local core.
        const after = await this.queryState().catch(() => null);
        if (after !== 'running' && after !== 'start_pending') {
          throw new Error(formatServiceCommandError('start', this.serviceName, error));
        }
      }
    }
    await this.waitForState('running');
  }

  async stop(): Promise<void> {
    const cur = await this.queryState();
    if (cur === 'stopped' || cur === 'not_installed') return;
    if (cur !== 'stop_pending') {
      try {
        await execFileAsync(this.scExe, ['stop', this.serviceName], {
          windowsHide: true,
          timeout: 15000,
        });
      } catch (error) {
        throw new Error(formatServiceCommandError('stop', this.serviceName, error));
      }
    }
    await this.waitForState('stopped');
  }

  private async runElevatedMaintenance(
    maintAction: 'Install' | 'Remove' | 'Stage' | 'Activate' | 'Rollback',
    resourcesPath: string,
    args: Record<string, string> = {},
  ): Promise<void> {
    if (process.platform !== 'win32') {
      throw new Error('Maintenance operations are only supported on Windows.');
    }
    const script = path.join(resourcesPath, 'maintenance', 'maintenance.ps1');
    if (!fs.existsSync(script)) {
      throw new Error(`maintenance.ps1 not found at ${script}`);
    }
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
    const psExe = fs.existsSync(modernShell) ? modernShell : legacyShell;
    const quote = (value: string) => `'${String(value).replace(/'/g, "''")}'`;

    try {
      const errFile = path.join(path.dirname(script), 'last-error.txt');
      fs.rmSync(errFile, { force: true });
    } catch {
      // ignore missing stale error file
    }

    const inner =
      `& ${quote(script)} -Action ${quote(maintAction)}` +
      Object.entries(args)
        .map(([k, v]) => ` -${k} ${quote(v)}`)
        .join('');
    const encoded = Buffer.from(
      `try { ${inner}; exit 0 } catch { Write-Error $_; exit 1 }`,
      'utf16le',
    ).toString('base64');
    const outer = `$p=Start-Process -ErrorAction Stop -FilePath ${quote(psExe)} -Verb RunAs -ArgumentList '-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ${encoded}' -Wait -PassThru; exit $p.ExitCode`;
    try {
      await execFileAsync(
        psExe,
        [
          '-NoProfile',
          '-NonInteractive',
          '-EncodedCommand',
          Buffer.from(outer, 'utf16le').toString('base64'),
        ],
        { windowsHide: true, timeout: 600000 },
      );
    } catch {
      let reason = 'Maintenance failed. Check the maintenance log.';
      try {
        const errFile = path.join(path.dirname(script), 'last-error.txt');
        const msg = fs.readFileSync(errFile, 'utf8').trim();
        if (msg) reason = msg;
      } catch {
        // ignore missing error file
      }
      throw new Error(reason);
    }
  }

  async runCoreMaintenance(
    action: 'Stage' | 'Activate' | 'Rollback',
    resourcesPath: string,
    tag?: string,
  ): Promise<void> {
    await this.runElevatedMaintenance(action, resourcesPath, tag ? { Tag: tag } : {});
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

    const getUserSid = async (): Promise<string> => {
      const whoami = path.join(
        process.env.SystemRoot || 'C:\\Windows',
        'System32',
        'whoami.exe',
      );
      const { stdout } = await execFileAsync(whoami, ['/user', '/fo', 'csv', '/nh'], {
        windowsHide: true,
        timeout: 10000,
      });
      const sid = stdout.match(/S-1-[\d-]+/i)?.[0];
      if (!sid) throw new Error('Cannot identify the Windows user.');
      return sid;
    };

    const removeAcl = async (): Promise<void> => {
      const icacls = path.join(
        process.env.SystemRoot || 'C:\\Windows',
        'System32',
        'icacls.exe',
      );
      await execFileAsync(icacls, [configDir, '/remove:g', `NT SERVICE\\${this.serviceName}`], {
        windowsHide: true,
        timeout: 10000,
      }).catch(() => undefined);
    };

    void corePath;
    if (action === 'uninstall') {
      await this.stop().catch(() => undefined);
      await removeAcl();
      await this.runElevatedMaintenance('Remove', resourcesPath);
    } else if (action === 'reinstall') {
      await this.stop().catch(() => undefined);
      await removeAcl();
      await this.runElevatedMaintenance('Remove', resourcesPath);
      const sid = await getUserSid();
      await this.runElevatedMaintenance('Install', resourcesPath, {
        OwnerSid: sid,
        ConfigDir: configDir,
      });
    } else {
      const sid = await getUserSid();
      await this.runElevatedMaintenance('Install', resourcesPath, {
        OwnerSid: sid,
        ConfigDir: configDir,
      });
    }
    await this.queryState().catch(() => 'not_installed');
  }

  async needsUpdate(configDir: string, resourcesPath: string, corePath: string): Promise<boolean> {
    try {
      const xmlPath = path.join(resourcesPath, 'maintenance', 'MihomoService.xml');
      let xmlContent: string;
      try {
        xmlContent = await fs.promises.readFile(xmlPath, 'utf8');
      } catch {
        return false;
      }
      const esc = (s: string) =>
        s
          .replace(/&/g, '&amp;')
          .replace(/</g, '&lt;')
          .replace(/>/g, '&gt;')
          .replace(/"/g, '&quot;')
          .replace(/'/g, '&apos;');
      const fullDir = path.resolve(configDir);
      const logDir = serviceLogDir();
      const expected = `<service><id>${this.serviceName}</id><name>CFW Mihomo ${this.edition}</name><description>Mihomo proxy core</description><executable>${esc(corePath)}</executable><arguments>-d &quot;${esc(fullDir)}&quot;</arguments><workingdirectory>${esc(fullDir)}</workingdirectory><logpath>${esc(logDir)}</logpath><log mode="roll"></log><stoptimeout>10 sec</stoptimeout></service>`;
      if (xmlContent.trim() !== expected) return true;
      try {
        const { stdout: qc } = await execFileAsync(this.scExe, ['qc', this.serviceName], {
          windowsHide: true,
          timeout: 3000,
          encoding: 'utf8',
        });
        const match = /SERVICE_START_NAME\s*:\s*(.+)/i.exec(qc);
        if (match && match[1].trim().toLowerCase() !== 'localsystem') return true;
      } catch {
        // ignore query error
      }
      return false;
    } catch {
      return false;
    }
  }
}
