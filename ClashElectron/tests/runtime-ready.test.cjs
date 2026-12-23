const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

// The edition file is generated during packaging, so load an isolated copy of
// the runtime with the same generated input used by the Classic edition.
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ready-'));
fs.copyFileSync(path.join(__dirname, '..', 'runtime.cjs'), path.join(dir, 'runtime.cjs'));
fs.writeFileSync(path.join(dir, 'edition.json'), JSON.stringify('Classic'));
const resourcesPath = process.resourcesPath;
process.resourcesPath = dir;
const {ready} = require(path.join(dir, 'runtime.cjs'));
process.resourcesPath = resourcesPath;
test.after(() => fs.rmSync(dir, {recursive: true, force: true}));

test('ready retries quickly first and preserves the slow-start retry window', async () => {
  const original = global.setTimeout;
  const delays = [];
  global.setTimeout = (callback, ms) => {
    delays.push(ms);
    queueMicrotask(callback);
  };
  try {
    let calls = 0;
    const vm = {clashAxiosClient: {get: async () => {
      calls++;
      throw Error('not ready');
    }}};
    await assert.rejects(ready(vm), /did not respond/);
    assert.equal(calls, 63);
    assert.deepEqual(delays.slice(0, 5), [50, 50, 50, 50, 200]);
    assert.equal(delays.filter(ms => ms === 200).length, 59);
  } finally {
    global.setTimeout = original;
  }
});

test('ready requires the requested core version and detects a stopped child', async () => {
  const original = global.setTimeout;
  global.setTimeout = callback => queueMicrotask(callback);
  try {
    const child = {exitCode: null, signalCode: null};
    let calls = 0;
    const vm = {
      _mihomoChild: child,
      clashAxiosClient: {get: async () => ({
        data: {meta: true, version: ++calls === 1 ? 'old' : 'new'},
      })},
    };
    assert.equal((await ready(vm, 'new', child)).version, 'new');
    assert.equal(calls, 2);
    child.exitCode = 1;
    await assert.rejects(ready(vm, undefined, child), /stopped during startup/);
  } finally {
    global.setTimeout = original;
  }
});
