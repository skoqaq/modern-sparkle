import fs from 'node:fs';
import path from 'node:path';
import { spawn, type ChildProcess } from 'node:child_process';
import type { SubconverterStatus } from '@shared/types';

function candidateDirs(): string[] {
  const exeDir = path.dirname(process.execPath);
  return [
    process.env.CFW_SUBCONVERTER_DIR || '',
    path.join(exeDir, 'subconverter'),
    path.join(exeDir, '..', 'subconverter'),
    process.env.LOCALAPPDATA ? path.join(process.env.LOCALAPPDATA, 'CFW-Subconverter') : '',
    process.env.ProgramFiles ? path.join(process.env.ProgramFiles, 'CFW Subconverter') : '',
    '/opt/cfw-subconverter',
  ].filter(Boolean);
}

function findBinary(dir: string): string | null {
  const exe = path.join(dir, process.platform === 'win32' ? 'subconverter.exe' : 'subconverter');
  return fs.existsSync(exe) && fs.existsSync(path.join(dir, 'pref.toml')) ? exe : null;
}

export class SubconverterController {
  private proc: ChildProcess | null = null;
  private activeUrl = '';

  discover(): { dir: string; bin: string } | null {
    for (const dir of candidateDirs()) {
      const bin = findBinary(dir);
      if (bin) return { dir, bin };
    }
    return null;
  }

  status(): SubconverterStatus {
    const found = this.discover();
    return {
      available: Boolean(found),
      running: Boolean(this.proc && this.proc.exitCode === null && !this.proc.killed),
      url: this.activeUrl,
      dir: found?.dir ?? '',
    };
  }

  start(): SubconverterStatus {
    const found = this.discover();
    if (!found) throw new Error('External subconverter not found.');
    if (!this.status().running) {
      this.proc = spawn(found.bin, [], {
        cwd: found.dir,
        windowsHide: true,
        stdio: 'ignore',
      });
      this.activeUrl = 'http://127.0.0.1:25500';
    }
    return this.status();
  }

  stop(): SubconverterStatus {
    if (this.proc) {
      this.proc.kill();
      this.proc = null;
    }
    this.activeUrl = '';
    return this.status();
  }
}
