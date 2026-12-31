import fs from 'node:fs';
import vm from 'node:vm';
import YAML from 'yaml';

type SandboxRequest =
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

const RESULT_PREFIX = 'CFW_SANDBOX_RESULT:';
const SCRIPT_TIMEOUT_MS = 3000;

function finish(payload: unknown): void {
  if (process.stdout) {
    process.stdout.write(`${RESULT_PREFIX}${JSON.stringify(payload)}\n`);
  }
}

function run(request: SandboxRequest): void {
  const context = vm.createContext(
    {},
    {
      name: 'cfw-js-sandbox',
      codeGeneration: { strings: false, wasm: false },
    },
  );

  // Create module/exports/console inside the isolated context so no host
  // function or object is exposed before user code executes.
  vm.runInContext(
    `
    globalThis.console = Object.freeze({
      log: function () {},
      info: function () {},
      warn: function () {},
      error: function () {}
    });
    globalThis.module = { exports: {} };
    globalThis.exports = module.exports;
    `,
    context,
    { timeout: 1000 },
  );

  // The YAML helper is the only host bridge. Arbitrary code escaping the vm
  // boundary still only reaches this disposable child process, never the
  // Electron main process.
  context.__cfwYaml = YAML;
  vm.runInContext('globalThis.__cfwYamlHelper = __cfwYaml; delete globalThis.__cfwYaml;', context, {
    timeout: 1000,
  });

  try {
    new vm.Script(request.code, { filename: `cfw-${request.kind}-script.js` }).runInContext(context, {
      timeout: SCRIPT_TIMEOUT_MS,
    });
  } catch {
    finish({ ok: false, result: null });
    return;
  }

  if (request.kind === 'mixin') {
    context.__cfwArgJson = JSON.stringify(request.base ?? {});
    context.__cfwMetaJson = JSON.stringify(request.meta ?? {});
  } else {
    context.__cfwRaw = request.raw;
    context.__cfwUrl = request.url;
  }

  try {
    const expression =
      request.kind === 'mixin'
        ? `(function () {
            var fn = module.exports && module.exports.parse;
            if (typeof fn !== 'function') return { ok: false, result: null };
            var args = JSON.parse(__cfwArgJson);
            var meta = JSON.parse(__cfwMetaJson);
            var out = fn(args, { yaml: __cfwYamlHelper, console: console }, meta);
            if (out && typeof out.then === 'function') return { ok: false, result: null };
            return { ok: true, result: out };
          })()`
        : `(function () {
            var fn = module.exports && module.exports.parse;
            if (typeof fn !== 'function') return { ok: false, result: null };
            var out = fn(__cfwRaw, { yaml: __cfwYamlHelper, console: console }, { url: __cfwUrl });
            if (out && typeof out.then === 'function') return { ok: false, result: null };
            return { ok: true, result: out };
          })()`;
    const outcome = vm.runInContext(expression, context, { timeout: SCRIPT_TIMEOUT_MS }) as {
      ok?: boolean;
      result?: unknown;
    };
    if (outcome && outcome.ok) {
      finish({ ok: true, result: outcome.result ?? null });
    } else {
      finish({ ok: false, result: null });
    }
  } catch {
    finish({ ok: false, result: null });
  }
}

try {
  const raw = fs.readFileSync(0, 'utf8');
  const request = JSON.parse(raw) as SandboxRequest;
  if (!request || typeof request !== 'object' || typeof request.code !== 'string') {
    finish({ ok: false, result: null });
  } else if (request.kind !== 'mixin' && request.kind !== 'parser') {
    finish({ ok: false, result: null });
  } else {
    run(request);
  }
} catch {
  finish({ ok: false, result: null });
}
