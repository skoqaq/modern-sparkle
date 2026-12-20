const fs = require('node:fs');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const { spawn } = require('node:child_process');
const http = require('node:http');

let proc = null;
let currentPort = 0;
let currentWorkDir = '';
let starting;

function assetDir() {
  const candidates = [
    process.env.CFW_SUBCONVERTER_DIR || '',
    path.join(process.resourcesPath || '', 'subconverter'),
    path.join(path.dirname(process.execPath), 'subconverter'),
    path.join(path.dirname(process.execPath), '..', 'subconverter'),
    process.env.LOCALAPPDATA ? path.join(process.env.LOCALAPPDATA, 'CFW-Subconverter') : '',
    process.env.ProgramFiles ? path.join(process.env.ProgramFiles, 'CFW Subconverter') : '',
    path.resolve(__dirname, '..', '..', 'subconverter')
  ];
  for (const dir of candidates) {
    if (dir && fs.existsSync(path.join(dir, 'pref.toml')) && fs.existsSync(path.join(dir, 'subconverter.exe'))) {
      return dir;
    }
  }
  return '';
}

function available() {
  return Boolean(assetDir());
}

function freePort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.unref();
    srv.on('error', reject);
    srv.listen(0, '127.0.0.1', () => {
      const { port } = srv.address();
      srv.close(() => resolve(port));
    });
  });
}

function pingVersion(port) {
  return new Promise((resolve) => {
    const req = http.get(`http://127.0.0.1:${port}/version`, { timeout: 600 }, (res) => {
      res.resume();
      resolve(res.statusCode === 200);
    });
    req.on('error', () => resolve(false));
    req.on('timeout', () => { req.destroy(); resolve(false); });
  });
}

function status() {
  const running = Boolean(proc && proc.exitCode === null && !proc.killed && currentPort > 0);
  return {
    available: available(),
    running,
    port: running ? currentPort : 0,
    url: running ? `http://127.0.0.1:${currentPort}/` : '',
    backend: running ? `http://127.0.0.1:${currentPort}/sub?` : ''
  };
}

function cleanWorkDir(dir) {
  if (!dir) return;
  try { fs.rmSync(dir, { recursive: true, force: true }); } catch {}
}

function stop() {
  if (proc && proc.exitCode === null && !proc.killed) {
    try { proc.kill(); } catch {}
  }
  proc = null;
  currentPort = 0;
  cleanWorkDir(currentWorkDir);
  currentWorkDir = '';
  return status();
}

function start(userDataDir) {
  if (!starting) starting = launch(userDataDir).finally(() => { starting = null; });
  return starting;
}

async function launch(userDataDir) {
  const cur = status();
  if (cur.running) return cur;

  const src = assetDir();
  if (!src) throw Error('Subconverter assets are unavailable.');

  // Classic and MIUIX can share the same home and run at the same time.
  const work = fs.mkdtempSync(path.join(userDataDir || os.tmpdir(), 'cfw-subconverter-'));
  currentWorkDir = work;
  try {
    const port = await freePort();
    if (currentWorkDir !== work) throw Error('Subconverter startup cancelled.');
    prepareCopy(src, work, port);
    return await startWorker(work, port);
  } catch (error) {
    if (currentWorkDir === work) stop();
    throw error;
  }
}

function prepareCopy(src, work, port) {
  fs.cpSync(fs.realpathSync(src), work, { recursive: true, dereference: true });
  const prefPath = path.join(work, 'pref.toml');
  let pref = fs.readFileSync(prefPath, 'utf8');
  const portKey = /^[ \t]*port[ \t]*=[ \t]*\d+/m;
  const listenKey = /^[ \t]*listen[ \t]*=[ \t]*("[^"\r\n]*"|'[^'\r\n]*')/m;
  if (!portKey.test(pref) || !listenKey.test(pref)) throw Error('pref.toml requires listen and port entries.');
  pref = pref.replace(portKey, `port = ${port}`);
  pref = pref.replace(listenKey, 'listen = "127.0.0.1"');
  fs.writeFileSync(prefPath, pref, 'utf8');

  const webDir = path.join(work, 'web');
  if (fs.existsSync(webDir)) {
    const cfg = `window.__SUB_WEB_CONFIG__ = { VITE_SUBCONVERTER_DEFAULT_BACKEND: "http://127.0.0.1:${port}/sub?", VITE_MYURLS_API: "", VITE_CONFIG_UPLOAD_API: "" };\n`;
    fs.writeFileSync(path.join(webDir, 'config.js'), cfg, 'utf8');
  }
}

async function startWorker(work, port) {
  const child = spawn(path.join(work, 'subconverter.exe'), [], {
    cwd: work,
    windowsHide: true,
    stdio: 'ignore'
  });
  proc = child;
  let spawnError;
  child.once('error', error => { spawnError = error; });
  child.once('close', () => {
    if (proc === child) {
      proc = null;
      currentPort = 0;
      currentWorkDir = '';
    }
    cleanWorkDir(work);
  });

  for (let i = 0; i < 30; i++) {
    const ready = await pingVersion(port);
    if (spawnError) throw spawnError;
    if (child.exitCode !== null || child.signalCode) throw Error(`subconverter exited early (${child.exitCode ?? child.signalCode}).`);
    if (proc !== child) throw Error('Subconverter startup cancelled.');
    if (ready) {
      currentPort = port;
      return status();
    }
    await new Promise((r) => setTimeout(r, 150));
  }
  throw Error('subconverter startup timed out.');
}

if (typeof window !== 'undefined') {
  window.addEventListener('beforeunload', stop);
}
process.on('exit', stop);

module.exports = { available, status, start, stop };
