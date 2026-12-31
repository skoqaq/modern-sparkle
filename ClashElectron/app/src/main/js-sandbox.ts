import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';

export type JsSandboxRequest =
  | {
      kind: 'mixin';
      code: string;
      base: unknown;
      meta?: { name?: string; url?: string };
    }
  | {
      kind: 'parser';
      code: string;
      raw: string;
      url: string;
    };

export interface JsSandboxOutcome {
  ok: boolean;
  result?: unknown;
}

const RESULT_PREFIX = 'CFW_SANDBOX_RESULT:';
const SANDBOX_TIMEOUT_MS = 4500;
const MAX_OUTPUT_BYTES = 16 * 1024 * 1024;

function moduleDir(): string {
  return typeof __dirname === 'string' ? __dirname : '';
}

export function resolveJsSandboxRunner(): string | null {
  const candidates: string[] = [];
  const override = process.env.CFW_JS_SANDBOX_RUNNER;
  if (override) candidates.push(override);
  const resourcesPath = (process as NodeJS.Process & { resourcesPath?: string }).resourcesPath;
  if (resourcesPath) candidates.push(path.join(resourcesPath, 'js-sandbox-runner.cjs'));
  candidates.push(path.resolve(process.cwd(), 'dist', 'main', 'js-sandbox-runner.cjs'));
  const dir = moduleDir();
  if (dir) {
    candidates.push(path.join(dir, 'js-sandbox-runner.cjs'));
    candidates.push(path.resolve(dir, '..', '..', 'dist', 'main', 'js-sandbox-runner.cjs'));
  }
  for (const candidate of candidates) {
    if (candidate && fs.existsSync(candidate)) return candidate;
  }
  return null;
}

/**
 * Execute user mixin/parser JavaScript in a disposable child process.
 *
 * Node's `vm` module is not a security boundary; keeping it only inside a
 * child process with a sanitized environment ensures that escaped code cannot
 * reach the Electron main process, its memory, or loaded IPC state.
 */
export function runJsSandbox(request: JsSandboxRequest): JsSandboxOutcome {
  const runner = resolveJsSandboxRunner();
  if (!runner) return { ok: false };

  const env: NodeJS.ProcessEnv = {
    ELECTRON_RUN_AS_NODE: '1',
  };
  if (process.env.SystemRoot) env.SystemRoot = process.env.SystemRoot;
  if (process.env.PATH) env.PATH = process.env.PATH;
  if (process.env.Path) env.Path = process.env.Path;
  if (process.env.TEMP) env.TEMP = process.env.TEMP;
  if (process.env.TMP) env.TMP = process.env.TMP;

  let stdout = '';
  try {
    const res = spawnSync(process.execPath, [runner], {
      input: JSON.stringify(request),
      encoding: 'utf8',
      timeout: SANDBOX_TIMEOUT_MS,
      maxBuffer: MAX_OUTPUT_BYTES,
      windowsHide: true,
      cwd: os.tmpdir(),
      env,
    });
    if (res.error || res.status !== 0) return { ok: false };
    stdout = typeof res.stdout === 'string' ? res.stdout : '';
  } catch {
    return { ok: false };
  }

  const lines = stdout.split(/\r?\n/);
  for (let i = lines.length - 1; i >= 0; i--) {
    const line = lines[i];
    if (!line.startsWith(RESULT_PREFIX)) continue;
    try {
      const parsed = JSON.parse(line.slice(RESULT_PREFIX.length)) as {
        ok?: boolean;
        result?: unknown;
      };
      if (parsed && parsed.ok) return { ok: true, result: parsed.result };
      return { ok: false };
    } catch {
      return { ok: false };
    }
  }
  return { ok: false };
}
