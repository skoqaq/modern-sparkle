const test = require('node:test');
const assert = require('node:assert/strict');
const {EventEmitter} = require('node:events');
const fs = require('node:fs');
const Module = require('node:module');
const os = require('node:os');
const path = require('node:path');

function loadIsolatedRuntime(execFileImpl, spawnImpl) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-svc-'));
  fs.mkdirSync(path.join(dir, 'logs'), {recursive: true});
  const runtimePath = path.join(dir, 'runtime.cjs');
  fs.copyFileSync(path.join(__dirname, '..', 'runtime.cjs'), runtimePath);
  fs.writeFileSync(path.join(dir, 'edition.json'), JSON.stringify('Classic'));

  const originalLoad = Module._load;
  const originalResources = process.resourcesPath;
  process.resourcesPath = dir;
  Module._load = function (request, parent, isMain) {
    if (request === 'node:child_process') {
      return {execFile: execFileImpl, spawn: spawnImpl};
    }
    return originalLoad.apply(this, arguments);
  };
  let mod;
  try {
    delete require.cache[runtimePath];
    mod = require(runtimePath);
  } finally {
    Module._load = originalLoad;
    process.resourcesPath = originalResources;
  }
  return {
    dir,
    runtime: mod,
    cleanup: () => fs.rmSync(dir, {recursive: true, force: true}),
  };
}

function scOutput(state) {
  return [
    'SERVICE_NAME: CFWMihomoClassic',
    '        TYPE               : 10  WIN32_OWN_PROCESS',
    `        STATE              : ${state}  ${state === 4 ? 'RUNNING' : 'STOPPED'}`,
    '        WIN32_EXIT_CODE    : 0  (0x0)',
    '        SERVICE_EXIT_CODE  : 0  (0x0)',
  ].join('\r\n');
}

test('start sets isLocalMode=false and log path before ready() resolves', async () => {
  let scmState = 1;
  const events = [];
  const execFile = (_cmd, args, _opts, cb) => {
    if (typeof _opts === 'function') cb = _opts;
    if (args[0] === 'query') {
      return cb(null, {stdout: scOutput(scmState), stderr: ''});
    }
    if (args[0] === 'start') {
      scmState = 4;
      events.push('sc:start');
      return cb(null, {stdout: '', stderr: ''});
    }
    if (args[0] === 'stop') {
      scmState = 1;
      events.push('sc:stop');
      return cb(null, {stdout: '', stderr: ''});
    }
    cb(Error('unexpected command: ' + args.join(' ')));
  };
  const spawn = () => {
    throw Error('local spawn should not be called when service starts');
  };

  const {dir, runtime, cleanup} = loadIsolatedRuntime(execFile, spawn);
  try {
    const vm = {
      clashPath: dir,
      isLocalMode: true,
      setIsLocalMode({isLocal}) {
        this.isLocalMode = isLocal;
        events.push(`isLocal:${isLocal}`);
      },
      setLogFilePath({path: p}) {
        events.push(`log:${path.basename(p)}`);
      },
      clashAxiosClient: {
        async get() {
          events.push(`ready:isLocal=${vm.isLocalMode}`);
          return {data: {meta: true, version: '1.19.36'}};
        },
      },
    };
    await runtime.start(vm);
    assert.equal(vm.isLocalMode, false);
    assert.deepEqual(events, [
      'sc:start',
      'isLocal:false',
      'log:MihomoService.out.log',
      'ready:isLocal=false',
    ]);
  } finally {
    cleanup();
  }
});

test('start reverts isLocalMode=true when ready() fails in service mode', async () => {
  let scmState = 1;
  const events = [];
  const originalSetTimeout = global.setTimeout;
  global.setTimeout = (callback, ms, ...rest) => {
    if (ms <= 200) {
      queueMicrotask(() => callback(...rest));
      return 0;
    }
    return originalSetTimeout(callback, ms, ...rest);
  };
  const execFile = (_cmd, args, _opts, cb) => {
    if (typeof _opts === 'function') cb = _opts;
    if (args[0] === 'query') {
      return cb(null, {stdout: scOutput(scmState), stderr: ''});
    }
    if (args[0] === 'start') {
      scmState = 4;
      events.push('sc:start');
      return cb(null, {stdout: '', stderr: ''});
    }
    if (args[0] === 'stop') {
      scmState = 1;
      events.push('sc:stop');
      return cb(null, {stdout: '', stderr: ''});
    }
    cb(Error('unexpected command: ' + args.join(' ')));
  };
  const spawn = () => {
    events.push('local:spawn');
    const child = new EventEmitter();
    child.exitCode = null;
    child.signalCode = null;
    child.kill = () => {
      child.exitCode = 0;
      child.emit('exit', 0);
    };
    process.nextTick(() => child.emit('spawn'));
    return child;
  };

  const originalConsoleError = console.error;
  console.error = () => {};
  const {dir, runtime, cleanup} = loadIsolatedRuntime(execFile, spawn);
  try {
    const vm = {
      clashPath: dir,
      isLocalMode: true,
      setIsLocalMode({isLocal}) {
        this.isLocalMode = isLocal;
        events.push(`isLocal:${isLocal}`);
      },
      setLogFilePath({path: p}) {
        events.push(`log:${path.basename(p)}`);
      },
      clashAxiosClient: {
        async get() {
          throw Error('not ready');
        },
      },
    };
    await assert.rejects(runtime.start(vm), /did not respond/);
    assert.equal(vm.isLocalMode, true);
    assert.ok(events.indexOf('isLocal:false') < events.indexOf('isLocal:true'));
    assert.ok(events.indexOf('isLocal:true') < events.indexOf('sc:stop'));
    assert.ok(events.includes('local:spawn'));
  } finally {
    global.setTimeout = originalSetTimeout;
    console.error = originalConsoleError;
    cleanup();
  }
});
