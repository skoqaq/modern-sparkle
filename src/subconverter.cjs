const fs = require('node:fs');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const { spawn } = require('node:child_process');
const http = require('node:http');

let proc = null;
let currentPort = 0;
let currentWorkDir = '';

function assetDir() {
  const candidates = [
    process.env.CFW_SUBCONVERTER_DIR || '',
    path.join(process.resourcesPath || '', 'subconverter'),
    path.join(path.dirname(process.execPath || ''), 'subconverter'),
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

function stop() {
  if (proc) {
    try {
      if (proc.exitCode === null && !proc.killed) proc.kill();
    } catch {}
    proc = null;
  }
  currentPort = 0;
  if (currentWorkDir) {
    try { fs.rmSync(currentWorkDir, { recursive: true, force: true }); } catch {}
    currentWorkDir = '';
  }
  return status();
}

async function start(userDataDir) {
  const cur = status();
  if (cur.running) return cur;

  const src = assetDir();
  if (!src) throw Error('Bundled subconverter assets are unavailable.');

  const work = path.join(userDataDir || os.tmpdir(), 'subconverter-run');
  fs.rmSync(work, { recursive: true, force: true });
  fs.cpSync(src, work, { recursive: true });

  const port = await freePort();
  const prefPath = path.join(work, 'pref.toml');
  let pref = fs.readFileSync(prefPath, 'utf8');
  pref = pref.replace(/^port\s*=\s*\d+/m, `port = ${port}`);
  pref = pref.replace(/^listen\s*=\s*".*"/m, 'listen = "127.0.0.1"');
  fs.writeFileSync(prefPath, pref, 'utf8');

  const webDir = path.join(work, 'web');
  if (fs.existsSync(webDir)) {
    const cfg = `window.__SUB_WEB_CONFIG__ = { VITE_SUBCONVERTER_DEFAULT_BACKEND: "http://127.0.0.1:${port}/sub?", VITE_MYURLS_API: "", VITE_CONFIG_UPLOAD_API: "" };\n`;
    fs.writeFileSync(path.join(webDir, 'config.js'), cfg, 'utf8');
  }

  const child = spawn(path.join(work, 'subconverter.exe'), [], {
    cwd: work,
    windowsHide: true,
    stdio: 'ignore'
  });
  proc = child;
  currentPort = port;
  currentWorkDir = work;
  child.once('exit', () => {
    if (proc === child) {
      proc = null;
      currentPort = 0;
    }
  });

  for (let i = 0; i < 30; i++) {
    if (child.exitCode !== null) throw Error(`subconverter exited early (${child.exitCode}).`);
    if (await pingVersion(port)) return status();
    await new Promise((r) => setTimeout(r, 150));
  }
  stop();
  throw Error('subconverter startup timed out.');
}

if (typeof window !== 'undefined') {
  window.addEventListener('beforeunload', stop);
}
process.on('exit', stop);

module.exports = { available, status, start, stop };
