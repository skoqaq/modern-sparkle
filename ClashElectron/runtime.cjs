const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {execFile, execFileSync, spawn} = require('node:child_process');
const {once} = require('node:events');
const exec = require('node:util').promisify(execFile);
const edition = require('./edition.json');
const name = 'CFWMihomo' + edition;
const modernShell = path.join(process.env.ProgramW6432 || process.env.ProgramFiles || '', 'PowerShell', '7', 'pwsh.exe');
const legacyShell = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
// PowerShell 7 is optional on end user machines, so fall back to the inbox shell.
const shell = fs.existsSync(modernShell) ? modernShell : legacyShell;
const sc = path.join(process.env.SystemRoot,'System32','sc.exe');
const opts = {windowsHide:true, timeout:35000};
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
const quote = value => "'" + String(value).replace(/'/g,"''") + "'";
const core = path.join(process.resourcesPath,'static','files','win','x64','mihomo.exe');
const previous = core + '.previous';
let busy = false;
const service = {
  async state() {
    try {
      const {stdout} = await exec(sc,['query',name],opts);
      const values = [...stdout.matchAll(/^\s*[^:\r\n]+:\s*(\d+)\s+/gm)];
      return Number(values[1]?.[1]) || 0;
    } catch (error) { if (error.code === 1060) return 0; throw error; }
  },
  async change(start) {
    const target = start ? 4 : 1;
    let state = await service.state();
    if (state === target || (!start && !state)) return;
    if (state !== (start ? 2 : 3)) await exec(sc,[start ? 'start':'stop',name],opts);
    for (let i=0;i<100;i++) {
      state = await service.state();
      if (state === target) return;
      if (start && state === 1) throw Error('The service stopped during startup. Check its log.');
      await delay(300);
    }
    throw Error('Windows did not confirm the service state.');
  },
  async install(dir) {
    const {stdout} = await exec(path.join(process.env.SystemRoot,'System32','whoami.exe'),['/user','/fo','csv','/nh'],opts);
    const sid = stdout.match(/S-1-[\d-]+/i)?.[0];
    if (!sid) throw Error('Cannot identify the Windows user.');
    await maintain('Install',{OwnerSid:sid, ConfigDir:dir});
  },
  async remove(dir) {
    await service.change(false);
    if (await service.state()) {
      try {
        await exec(path.join(process.env.SystemRoot,'System32','icacls.exe'),[dir,'/remove:g',`NT SERVICE\\${name}`],opts);
      } catch {}
      await maintain('Remove');
    }
  },
  async update(dir) {
    await service.remove(dir);
    await service.install(dir);
  },
  needsUpdate(dir) {
    try {
      const xmlPath = path.join(process.resourcesPath,'maintenance','MihomoService.xml');
      if (!fs.existsSync(xmlPath)) return false;
      const esc = s => String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;').replace(/'/g,'&apos;');
      const fullDir = path.resolve(dir);
      const expected = `<service><id>${name}</id><name>CFW Mihomo ${edition}</name><description>Mihomo proxy core</description><executable>${esc(core)}</executable><arguments>-d &quot;${esc(fullDir)}&quot;</arguments><workingdirectory>${esc(fullDir)}</workingdirectory><logpath>${esc(fullDir)}\\logs</logpath><log mode="roll"></log><stoptimeout>10 sec</stoptimeout></service>`;
      if (fs.readFileSync(xmlPath,'utf8').trim() !== expected) return true;
      try {
        const qc = execFileSync(sc,['qc',name],{windowsHide:true, timeout:3000, encoding:'utf8'});
        const match = /SERVICE_START_NAME\s*:\s*(.+)/i.exec(qc);
        if (match && match[1].trim().toLowerCase() !== 'localsystem') return true;
      } catch {}
      return false;
    } catch { return false; }
  }
};
async function maintain(action,args={}) {
  if(!fs.existsSync(shell))throw Error('Windows PowerShell is required to manage the service and update the core.');
  const script = path.join(process.resourcesPath,'maintenance','maintenance.ps1');
  // Build PowerShell literals, then encode the complete script so Windows argument parsing cannot split paths.
  const inner = '& ' + quote(script) + ' -Action ' + quote(action) + Object.entries(args).map(([key,value])=>' -'+key+' '+quote(value)).join('');
  const encoded = Buffer.from('try { '+inner+'; exit 0 } catch { Write-Error $_; exit 1 }','utf16le').toString('base64');
  const outer = `$p=Start-Process -ErrorAction Stop -FilePath ${quote(shell)} -Verb RunAs -ArgumentList '-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ${encoded}' -Wait -PassThru; exit $p.ExitCode`;
  try {await exec(shell,['-NoProfile','-NonInteractive','-EncodedCommand',Buffer.from(outer,'utf16le').toString('base64')],{windowsHide:true,timeout:600000})} catch(error){
    let reason='Maintenance failed. Check the maintenance log.';
    try {reason=fs.readFileSync(path.join(path.dirname(script),'last-error.txt'),'utf8').trim()||reason}catch{}
    throw Error(reason);
  }
}
let cachedCore;
async function version(client) {
  try {
    const {data} = await client.get('/version', {timeout:1500});
    if (typeof data?.version === 'string' && data.version.trim() && data.version !== '-') return data.version.trim();
  } catch {}
  try {
    const info = await fs.promises.stat(core);
    const key = [info.size, info.mtimeMs, info.ino].join(':');
    if (cachedCore?.key !== key) {
      const promise = exec(core, ['-v'], {windowsHide:true, timeout:3000}).then(({stdout}) =>
        /^Mihomo(?:\s+Meta)?\s+(\S+)/im.exec(stdout)?.[1] || '');
      cachedCore = {key, promise};
    }
    return await cachedCore.promise;
  } catch { cachedCore = null; return ''; }
}
function terminalExecutable(kind, work) {
  const root = process.env.SystemRoot || 'C:\\Windows';
  const cmd = path.join(root, 'System32', 'cmd.exe');
  const cmdOk = fs.existsSync(cmd);
  const ps = fs.existsSync(modernShell) ? modernShell : (fs.existsSync(legacyShell) ? legacyShell : null);
  const wt = path.join(process.env.LOCALAPPDATA || '', 'Microsoft', 'WindowsApps', 'wt.exe');
  if (kind === 'CMD') {
    if (cmdOk) return {exe: cmd, args: []};
    if (ps) return {exe: ps, args: []};
    throw Error('No available CMD or PowerShell executable.');
  }
  if (kind === 'PowerShell' || kind === 'PowerShell 7') {
    if (ps) return {exe: ps, args: []};
    if (cmdOk) return {exe: cmd, args: []};
    throw Error('No available PowerShell or CMD executable.');
  }
  if (kind === 'Windows Terminal') {
    if (fs.existsSync(wt)) return {exe: wt, args: ['-w', 'new', 'new-tab', '--inheritEnvironment', '-d', work]};
    if (ps) return {exe: ps, args: []};
    if (cmdOk) return {exe: cmd, args: []};
    throw Error('No available terminal executable.');
  }
  throw Error('Unknown terminal.');
}
function openTerminal(data) {
  const port = Number(data.port);
  if (!(port >= 1 && port <= 65535)) throw Error('Set a mixed port before opening a terminal.');
  const work = os.homedir();
  const proxy = 'http://127.0.0.1:' + port;
  const socks = 'socks5://127.0.0.1:' + port;
  const env = Object.assign({}, process.env, {
    http_proxy: proxy, https_proxy: proxy, HTTP_PROXY: proxy, HTTPS_PROXY: proxy,
    all_proxy: socks, ALL_PROXY: socks
  });
  const {exe, args} = terminalExecutable(data.terminal, work);
  spawn(exe, args, {cwd: work, env, detached: true, stdio: 'ignore', windowsHide: false}).unref();
}
async function windows(action, data={}) {
  if (action === 'Terminal' && !data.admin) {
    openTerminal(data);
    return '';
  }
  const script = path.join(process.resourcesPath, 'maintenance', 'general-windows.ps1');
  const request = Buffer.from(JSON.stringify(data)).toString('base64');
  const {stdout} = await exec(shell, ['-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',script,'-Action',action,'-Edition',edition,'-Request',request],{windowsHide:true, timeout:180000});
  return stdout.trim();
}
async function ready(vm,tag,child) {
  const stopped = () => child && (child.exitCode !== null || child.signalCode || vm._mihomoChild !== child);
  // Add probes during the first 200 ms without reducing the total retry
  // delays for slower starts. Each extra request can also take time.
  for (let i=0;i<63;i++) {
    if (stopped()) throw Error('Mihomo stopped during startup. Check its log.');
    try {
      const {data} = await vm.clashAxiosClient.get('/version',{timeout:600});
      if (!stopped() && data.meta && data.version && (!tag || data.version === tag)) return data;
    } catch {}
    await delay(i < 4 ? 50 : 200);
  }
  throw Error('Mihomo did not respond on the configured controller port.');
}
async function stop(vm) {
  if (vm._mihomoChild) {
    const child = vm._mihomoChild;
    if (child.exitCode === null && !child.signalCode) {
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), 10000);
      try {
        await Promise.all([
          once(child, 'exit', {signal:controller.signal}),
          Promise.resolve().then(() => child.kill())
        ]);
      } catch (error) {
        if (controller.signal.aborted) throw Error('Core stop timed out.');
        throw error;
      } finally {
        clearTimeout(timer);
        controller.abort();
      }
    }
    if (vm._mihomoChild === child) vm._mihomoChild = null;
  }
  if (!vm.isLocalMode) await service.change(false);
}
const pendingStarts = new WeakMap();
function start(vm) {
  if (!pendingStarts.has(vm)) {
    pendingStarts.set(vm, launch(vm).finally(() => pendingStarts.delete(vm)));
  }
  return pendingStarts.get(vm);
}
async function launch(vm) {
  const previousChild = vm._mihomoChild;
  if (previousChild && previousChild.exitCode === null && !previousChild.signalCode) {
    throw Error('Mihomo is still running. Stop it before restarting.');
  }
  const log = path.join(vm.clashPath,'logs','mihomo.log');
  if (await service.state()) {
    try {
      await service.change(true);
      vm.setIsLocalMode({isLocal:false});
      vm.setLogFilePath({path:path.join(vm.clashPath,'logs','MihomoService.out.log')});
      await ready(vm);
      return;
    } catch (error) { vm.setIsLocalMode({isLocal:true}); await service.change(false); console.error(error); }
  }
  vm.setIsLocalMode({isLocal:true});
  const fd = fs.openSync(log,'a');
  let child;
  try { child = spawn(core,['-d',vm.clashPath],{windowsHide:true, cwd:path.dirname(core), stdio:['ignore',fd,fd]}); }
  finally {fs.closeSync(fd)}
  // Keep the native process handle outside Vue's reactive object graph.
  Object.defineProperty(vm,'_mihomoChild',{value:child,writable:true,configurable:true});
  try {
    await once(child, 'spawn');
  } catch (error) {
    if (vm._mihomoChild === child) vm._mihomoChild = null;
    throw error;
  }
  vm.setLogFilePath({path:log});
  try {
    await ready(vm, undefined, child);
  } catch (error) {
    if (vm._mihomoChild === child) await stop(vm);
    throw error;
  }
}
async function latest() {
  // Renderer fetch follows the system proxy and supports GitHub CORS.
  const res = await fetch('https://api.github.com/repos/MetaCubeX/mihomo/releases/latest',{signal:AbortSignal.timeout(20000)});
  if(res.status===403||res.status===429){
    const {data}=await require('axios').get('https://github.com/MetaCubeX/mihomo/releases/latest/download/version.txt',{adapter:'http',timeout:20000,maxContentLength:200});
    const tag=String(data).trim();
    if(!/^v\d+\.\d+\.\d+$/.test(tag))throw Error('Invalid release metadata.');
    return tag;
  }
  if (!res.ok) throw Error('GitHub HTTP '+res.status);
  const data=await res.json(), tag=data.tag_name;
  if (!/^v\d+\.\d+\.\d+$/.test(tag) || data.prerelease || !data.assets.some(a=>a.name==='mihomo-windows-amd64-v1-'+tag+'.zip' && /^sha256:[a-f\d]{64}$/.test(a.digest))) throw Error('No verified Windows x64 release.');
  return tag;
}
async function replaceCore(vm,action,tag) {
  if (busy) throw Error('Core maintenance already running.');
  busy=true;
  let replaced=false,stopped=false;
  try {
    if(action==='Update')await maintain('Stage',{Tag:tag});
    await stop(vm);stopped=true;
    await maintain(action==='Update'?'Activate':action,tag?{Tag:tag}:{});
    replaced=true;
    await start(vm);
    await ready(vm,tag);
    if(vm.profiles?.index>=0){const applied=await vm.refreshProfile();if(!applied.success)throw Error(applied.message)}
  } catch (error) {
    if(!stopped)throw error;
    if (replaced && action==='Update') {await stop(vm);await maintain('Rollback')}
    await stop(vm);
    await start(vm);
    if(vm.profiles?.index>=0)await vm.refreshProfile();
    throw error;
  } finally {busy=false}
}
function openExternal(raw) {
  const u = new URL(String(raw || ''));
  if (u.protocol !== 'http:' && u.protocol !== 'https:') {
    throw Error('Blocked unsafe URL scheme: ' + u.protocol);
  }
  return require('electron').shell.openExternal(u.toString());
}
module.exports = {service,ready,stop,start,latest,replaceCore,previous,core,version,windows,openExternal};
