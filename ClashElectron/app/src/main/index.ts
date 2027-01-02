import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  app,
  BrowserWindow,
  dialog,
  globalShortcut,
  ipcMain,
  Menu,
  type MenuItemConstructorOptions,
  nativeTheme,
  powerMonitor,
  screen,
  type Session,
  shell,
  type WebContents,
} from 'electron';
import {
  IPC,
  assertAppQuitForce,
  assertAppVersionTag,
  assertBackupExportOptions,
  assertBackupImportOptions,
  assertControllerPatch,
  assertConvertTarget,
  assertCoreReadLogs,
  assertExternalUrl,
  assertFirewallEnable,
  assertImportPath,
  assertLocale,
  assertMihomoRequestArgs,
  assertOpenPathTarget,
  assertProfileContent,
  assertProfileFilename,
  assertProfileIndex,
  assertProfileMetaPatch,
  assertServiceAction,
  assertSetSettingArgs,
  assertSettingsPatch,
  assertString,
  assertSubscriptionUrl,
  assertTapActionArgs,
  assertTerminalOptions,
  assertWindowAction,
  type BackupExportOptions,
  type BackupImportOptions,
  type ServiceAction,
  type TapConfig,
  type TerminalKind,
  type WindowAction,
} from '@shared/ipc';
import type {
  AppEdition,
  Locale,
  MihomoProxyItem,
  ProfileCatalog,
  ProfileItem,
  ProxyMode,
  ProxyType,
  RuntimeSnapshot,
  ServiceState,
  SettingsMap,
  ThemeMode,
} from '@shared/types';
import { exportBackup, importBackup } from './backup';
import {
  assertAllowedMihomoIpc,
  findFreePort,
  isLoopbackHostName,
  MihomoController,
  resolveMihomoBinary,
  rotateLogIfNeeded,
} from './mihomo';
import { PacServer } from './pac';
import { parseProfileCron, profileRefreshDue } from './profile-refresh';
import {
  deleteProfile,
  downloadProfile,
  duplicateProfile,
  ensureMihomoProfilesAlias,
  importLocalProfile,
  readCatalog,
  readProfileTimes,
  readProfileContent,
  CorruptSettingsError,
  readSettings,
  reorderProfiles,
  saveProfileSelected,
  updateProfileMeta,
  writeCatalog,
  writeProfileContent,
  writeSettings,
  type DownloadOptions,
} from './profiles';
import { isServiceMissingError, ServiceController } from './service';
import { SubconverterController } from './subconverter';
import {
  applySystemProxy,
  getLanIps,
  launchUwpLoopback,
  openTerminalWithProxy,
  runFirewallScript,
  runTapScript,
} from './sysproxy';
import { canEnableTun as tunServiceAllows } from './tun-gate';
import { scheduleTunFailureWatch, type TunFailureWatch } from './tun-failure';
import { CFW_TRAY_TOOLTIP, resolveTrayIconPath } from './tray-icon';
import { trayBadgeStateKey, writeStatusTrayIcon } from './tray-badge';
import { AppTray, type TrayProxyGroup, type TrayRenderState } from './tray';
import {
  buildContentSecurityPolicy,
  createAppUrlPolicy,
  createPrivilegeGate,
  createRateLimiter,
  createTrustedIpcHandler,
} from './ipc-trust';

function parseArg(flag: string): string | undefined {
  const idx = process.argv.indexOf(flag);
  if (idx >= 0 && process.argv[idx + 1]) return process.argv[idx + 1];
  const prefix = `${flag}=`;
  const hit = process.argv.find((a) => a.startsWith(prefix));
  return hit ? hit.slice(prefix.length) : undefined;
}

function hasFlag(flag: string): boolean {
  return process.argv.includes(flag);
}

function readPackagedEdition(): AppEdition {
  try {
    const editionPath = path.resolve(__dirname, '..', '..', 'edition.json');
    if (fs.existsSync(editionPath)) {
      const parsed = JSON.parse(fs.readFileSync(editionPath, 'utf8'));
      if (parsed === 'Classic' || parsed === 'MIUIX') return parsed;
    }
  } catch {
    // ignore missing or malformed edition.json
  }
  return 'MIUIX';
}

const editionArg = parseArg('--edition') || process.env.CFW_EDITION;
const edition: AppEdition =
  editionArg === 'Classic' || editionArg === 'MIUIX' ? editionArg : readPackagedEdition();
const brandTitle = `CFW Mihomo ${edition}`;

const forceRandomPorts =
  hasFlag('--random-port') ||
  process.env.CFW_RANDOM_PORT === '1' ||
  process.env.CFW_RANDOM_PORT === 'true';

const portableDataDir = app.isPackaged
  ? path.join(path.dirname(process.execPath), 'data')
  : '';
const isIsolatedHome = Boolean(
  parseArg('--home') ||
    process.env.CFW_CLASH_HOME ||
    (portableDataDir && fs.existsSync(portableDataDir)),
);
const clashPath = path.resolve(
  parseArg('--home') ||
    process.env.CFW_CLASH_HOME ||
    (portableDataDir && fs.existsSync(portableDataDir)
      ? portableDataDir
      : path.join(os.homedir(), '.config', 'clash')),
);
const profilesPath = path.join(clashPath, 'profiles');
const sysProxyBackupPath = path.join(clashPath, 'sysproxy-backup.json');

if (!app.commandLine.hasSwitch('user-data-dir')) {
  app.setPath('userData', path.join(app.getPath('appData'), brandTitle));
  app.setAsDefaultProtocolClient('clash');
}
if (process.platform === 'win32') {
  app.setAppUserModelId(`local.moelab.cfwmihomo.${edition.toLowerCase()}`);
}

function appendAppLog(msg: string): void {
  try {
    const dir = path.join(clashPath, 'logs');
    fs.mkdirSync(dir, { recursive: true });
    const logPath = path.join(dir, 'app.log');
    rotateLogIfNeeded(logPath);
    fs.appendFileSync(
      logPath,
      `[${new Date().toISOString()}] ${msg}\n`,
      'utf8',
    );
  } catch {
    // ignore logging failure
  }
}

process.on('uncaughtException', (err) => {
  appendAppLog(`UNCAUGHT_EXCEPTION: ${err?.stack || err}`);
});
process.on('unhandledRejection', (reason) => {
  appendAppLog(`UNHANDLED_REJECTION: ${String(reason)}`);
});

let savedSettings: SettingsMap = {};
try {
  savedSettings = readSettings(clashPath);
} catch (err) {
  if (err instanceof CorruptSettingsError) {
    appendAppLog(`SETTINGS: ${err.message}`);
  } else {
    throw err;
  }
}
let mainWindow: BrowserWindow | null = null;
let isQuitting = false;
let quitCleanupStarted = false;
let quitAfterCleanup = false;
let coreMaintenanceBusy = false;
let pendingProtocolUrl = '';
const startedAt = Date.now();
const resourcesPath = (process as NodeJS.Process & { resourcesPath?: string }).resourcesPath || '';
const subconvCtl = new SubconverterController(resourcesPath);
let autoUpdateTimer: ReturnType<typeof setInterval> | null = null;
const lastAutoUpdated = new Map<string, number>();

function resolveThemeMode(raw: unknown): ThemeMode {
  if (raw === 'dark' || raw === 'light' || raw === 'red' || raw === 'system') return raw;
  return 'light';
}

function resolveIsDark(mode: ThemeMode): boolean {
  if (mode === 'system') return nativeTheme.shouldUseDarkColors;
  return mode === 'dark';
}

function resolveWindowBg(mode: ThemeMode, isDark: boolean): string {
  if (mode === 'red') return '#f8b74f';
  if (isDark) return edition === 'MIUIX' ? '#000000' : '#2c2a38';
  return edition === 'MIUIX' ? '#f7f7f7' : '#ffffff';
}

const initialThemeMode = resolveThemeMode(savedSettings.theme);

let serviceStateGeneration = 0;

const serviceCtl = new ServiceController(edition, (nextState) => {
  serviceStateGeneration++;
  snapshot.serviceState = nextState;
  snapshot.mode = nextState === 'running' ? 'service' : 'local';
  broadcastSnapshot();
});

const coreBin = resolveMihomoBinary(resourcesPath);
const mihomo = new MihomoController(clashPath, coreBin, serviceCtl);
mihomo.onUnexpectedExit = (code, signal) => {
  appendAppLog(`CORE_EXIT: code=${code ?? 'null'} signal=${signal ?? 'null'}`);
  const wasConnected = snapshot.connected;
  snapshot.connected = false;
  snapshot.lastAlert = {
    code: 'core',
    summary: snapshot.locale === 'zh-CN' ? '内核进程意外退出' : 'Core process exited unexpectedly',
    detail: `code=${code ?? 'null'} signal=${signal ?? 'null'}`,
    timestamp: Date.now(),
  };
  broadcastSnapshot();
  refreshTrayQuick();
  if (wasConnected && snapshot.systemProxy) {
    void disableSystemProxyAfterCoreFailure('exit');
  }
};

const snapshot: RuntimeSnapshot = {
  edition,
  locale: savedSettings.language === 'en' ? 'en' : 'zh-CN',
  version: app.getVersion(),
  coreVersion: 'Mihomo',
  connected: false,
  coreStarting: true,
  lastAlert: null,
  mode: 'local',
  proxyMode:
    savedSettings.mode === 'global' || savedSettings.mode === 'direct'
      ? savedSettings.mode
      : 'rule',
  proxyType: savedSettings.proxyType === 'pac' ? 'pac' : 'http',
  serviceState: 'not_installed',
  serviceNeedUpdate: false,
  coreCanRollback: fs.existsSync(`${coreBin}.previous`),
  isIsolatedHome,
  clashPath,
  profilesPath,
  port: typeof savedSettings['mixed-port'] === 'number' ? savedSettings['mixed-port'] : 7890,
  randomPort: Boolean(savedSettings.randomPort),
  allowLan: Boolean(savedSettings['allow-lan']),
  ipv6: Boolean(savedSettings.ipv6),
  logLevel: typeof savedSettings['log-level'] === 'string' ? savedSettings['log-level'] : 'info',
  systemProxy: Boolean(savedSettings.systemProxy),
  tunEnable: Boolean(savedSettings.tunEnable),
  mixinEnable: Boolean(savedSettings.mixinEnable),
  autoLaunch: Boolean(savedSettings.autoLaunch),
  closeToTray: savedSettings.closeToTray !== false,
  silentStart: Boolean(savedSettings.silentStart),
  lightweightMode: Boolean(savedSettings.lightweightMode),
  themeMode: initialThemeMode,
  dark: resolveIsDark(initialThemeMode),
  uploadRate: 0,
  downloadRate: 0,
  uptimeSeconds: 0,
};

function applySettingsToSnapshot(): void {
  const s = readSettings(clashPath);
  snapshot.locale = s.language === 'en' ? 'en' : 'zh-CN';
  snapshot.proxyMode =
    s.mode === 'global' || s.mode === 'direct' ? s.mode : 'rule';
  snapshot.proxyType = s.proxyType === 'pac' ? 'pac' : 'http';
  snapshot.port = typeof s['mixed-port'] === 'number' ? s['mixed-port'] : 7890;
  snapshot.randomPort = Boolean(s.randomPort);
  snapshot.allowLan = Boolean(s['allow-lan']);
  snapshot.ipv6 = Boolean(s.ipv6);
  snapshot.logLevel = typeof s['log-level'] === 'string' ? s['log-level'] : 'info';
  snapshot.systemProxy = Boolean(s.systemProxy);
  snapshot.tunEnable = Boolean(s.tunEnable);
  snapshot.mixinEnable = Boolean(s.mixinEnable);
  snapshot.autoLaunch = Boolean(s.autoLaunch);
  snapshot.closeToTray = s.closeToTray !== false;
  snapshot.silentStart = Boolean(s.silentStart);
  snapshot.lightweightMode = Boolean(s.lightweightMode);
  snapshot.themeMode = resolveThemeMode(s.theme);
  snapshot.dark = resolveIsDark(snapshot.themeMode);
}

let activeSessionMixedPort: number | undefined;
let activeSessionControllerPort: number | undefined;

const pacServer = new PacServer(() => {
  const s = readSettings(clashPath);
  return {
    port: snapshot.port,
    bypass: typeof s.bypass === 'string' ? s.bypass : undefined,
    pacScript: typeof s.pacScript === 'string' ? s.pacScript : undefined,
  };
});

async function syncSystemProxy(enable: boolean): Promise<void> {
  if (isIsolatedHome) {
    appendAppLog(`SYSPROXY_SKIP isolated home (enable=${enable})`);
    return;
  }
  if (enable && snapshot.proxyType !== 'pac') {
    try {
      await mihomo.assertMixedPortForSystemProxy(snapshot.port);
      if (snapshot.lastAlert?.code === 'port') snapshot.lastAlert = null;
    } catch (err) {
      snapshot.lastAlert = {
        code: 'port',
        summary:
          snapshot.locale === 'zh-CN'
            ? `端口 ${snapshot.port} 冲突或未监听`
            : `Port ${snapshot.port} is conflicted or not listening`,
        detail: err instanceof Error ? err.message : String(err),
        timestamp: Date.now(),
      };
      refreshTrayQuick();
      broadcastSnapshot();
      throw err;
    }
  }
  const s = readSettings(clashPath);
  const bypass = typeof s.bypass === 'string' ? s.bypass : undefined;
  const specifyProtocol = Boolean(s.specifyProtocol);
  let pacUrl = '';
  if (enable && snapshot.proxyType === 'pac') {
    pacUrl = await pacServer.start();
  } else if (!enable) {
    pacServer.stop();
  }
  await applySystemProxy(
    enable,
    snapshot.port,
    bypass,
    snapshot.proxyType,
    pacUrl,
    specifyProtocol,
    sysProxyBackupPath,
  );
}

// Windows keeps routing apps through the IE/WinINET proxy even when mihomo has
// stopped, which makes the whole machine look offline. Turn the system proxy
// off whenever the core cannot serve it.
async function disableSystemProxyAfterCoreFailure(reason: string): Promise<void> {
  if (process.platform !== 'win32' || !snapshot.systemProxy) return;
  try {
    await syncSystemProxy(false);
  } catch (err) {
    appendAppLog(`SYSPROXY_CLEAR_ERR (${reason}): ${err}`);
    return;
  }
  snapshot.systemProxy = false;
  writeSettings(clashPath, { systemProxy: false });
  refreshTrayQuick();
  broadcastSnapshot();
}

function maybeBreakConnections(kind: 'profile' | 'mode'): void {
  const s = readSettings(clashPath);
  const enabled =
    kind === 'profile' ? Boolean(s.breakOnProfileChange) : Boolean(s.breakOnModeChange);
  if (enabled) {
    void mihomo.request('DELETE', '/connections').catch(() => undefined);
  }
}

async function breakConnectionsForProxy(groupName: string): Promise<void> {
  const s = readSettings(clashPath);
  const mode =
    typeof s.breakConnectionsMode === 'string'
      ? s.breakConnectionsMode
      : s.breakConnections
        ? 'all'
        : 'none';
  if (mode === 'all') {
    await mihomo.request('DELETE', '/connections').catch(() => undefined);
    return;
  }
  if (mode === 'chain') {
    try {
      const res = await mihomo.request<{
        connections?: Array<{ id: string; chains?: string[] }>;
      }>('GET', '/connections');
      const targets = (res?.connections ?? []).filter((c) =>
        Array.isArray(c.chains) && c.chains.includes(groupName),
      );
      await Promise.all(
        targets.map((c) =>
          mihomo.request('DELETE', `/connections/${encodeURIComponent(c.id)}`).catch(() => undefined),
        ),
      );
    } catch {
      // ignore
    }
  }
}

const appAssetRoot = path.resolve(__dirname, '..', '..');
const cfwLocalTray = path.join(appAssetRoot, 'assets', 'cfw-tray-local');
const trayIconCandidates = [
  path.join(cfwLocalTray, 'tray', 'win', 'tray_normal.ico'),
  path.join(cfwLocalTray, 'tray_normal.ico'),
  path.join(appAssetRoot, 'assets', 'app.ico'),
  path.resolve(__dirname, '..', '..', '..', 'app.ico'),
];

function normalizeTrayProxyGroupsStyle(settings: SettingsMap): 'flat' | 'submenu' | 'hide' {
  const raw = settings.trayProxyGroupsStyle ?? settings.trayProxiesStyle;
  if (raw === 'submenu') return 'submenu';
  if (raw === 'hide' || raw === 'hidden') return 'hide';
  if (raw === 'flat' || raw === 'default' || raw === undefined || raw === '') return 'flat';
  return 'flat';
}

async function buildTrayState(includeGroups: boolean): Promise<TrayRenderState> {
  const s = readSettings(clashPath);
  const proxyGroupsStyle = normalizeTrayProxyGroupsStyle(s);
  let groups: TrayProxyGroup[] = [];
  if (includeGroups && snapshot.connected && proxyGroupsStyle !== 'hide') {
    try {
      const res = await mihomo.request<{ proxies?: Record<string, MihomoProxyItem> }>('GET', '/proxies');
      const proxies = res?.proxies ?? {};
      const globalOrder = proxies.GLOBAL?.all ?? [];
      const orderIdx = new Map<string, number>();
      globalOrder.forEach((n, i) => orderIdx.set(n, i));
      groups = Object.values(proxies)
        .filter((p) => p.type === 'Selector' && Array.isArray(p.all) && p.all.length > 0)
        .sort((a, b) => {
          if (a.name === 'GLOBAL') return -1;
          if (b.name === 'GLOBAL') return 1;
          const ia = orderIdx.has(a.name) ? orderIdx.get(a.name)! : Number.MAX_SAFE_INTEGER;
          const ib = orderIdx.has(b.name) ? orderIdx.get(b.name)! : Number.MAX_SAFE_INTEGER;
          return ia !== ib ? ia - ib : a.name.localeCompare(b.name);
        })
        .map((p) => ({ name: p.name, now: p.now ?? '', all: p.all ?? [] }));
    } catch {
      groups = [];
    }
  }
  const badgeState = {
    connected: snapshot.connected,
    hasError: (!snapshot.connected && !snapshot.coreStarting) || Boolean(snapshot.lastAlert),
    systemProxy: snapshot.systemProxy,
    tunEnable: snapshot.tunEnable,
    mode: snapshot.proxyMode,
  };
  let generatedStatusIconPath: string | undefined;
  try {
    generatedStatusIconPath = writeStatusTrayIcon(clashPath, badgeState);
  } catch {
    generatedStatusIconPath = undefined;
  }
  return {
    locale: snapshot.locale,
    mode: snapshot.proxyMode,
    systemProxy: snapshot.systemProxy,
    tunEnable: snapshot.tunEnable,
    mixinEnable: snapshot.mixinEnable,
    connected: snapshot.connected,
    proxyGroupsStyle,
    groups,
    iconPath: resolveTrayIconPath({
      clashPath,
      bundled: trayIconCandidates,
      systemProxy: snapshot.systemProxy,
      iconDefault: s.iconDefault,
      iconSystemProxy: s.iconSystemProxy,
      appAssetRoot,
      useModeIcons: s.useModeIcons === true,
      mode: snapshot.proxyMode,
      connected: snapshot.connected,
      generatedStatusIconPath,
    }),
    iconStateKey: trayBadgeStateKey(badgeState),
    toolTip: CFW_TRAY_TOOLTIP,
  };
}

let trayRefreshGen = 0;
let trayHidden = false;

function refreshTrayQuick(): void {
  if (trayHidden) return;
  const gen = ++trayRefreshGen;
  const applyTray = (st: TrayRenderState): void => {
    if (gen !== trayRefreshGen || trayHidden) return;
    if (!tray.getStatus().created) {
      tray.init(trayIconCandidates, brandTitle, st);
    } else {
      tray.refresh(st);
    }
  };
  void buildTrayState(false)
    .then(applyTray)
    .catch((err) => appendAppLog(`TRAY_REFRESH_ERR: ${err}`));
  const s = readSettings(clashPath);
  const style = normalizeTrayProxyGroupsStyle(s);
  if (snapshot.connected && style !== 'hide') {
    void buildTrayState(true)
      .then(applyTray)
      .catch((err) => appendAppLog(`TRAY_GROUPS_ERR: ${err}`));
  }
}

function syncTrayVisibility(hide: boolean): void {
  trayHidden = hide;
  if (hide) {
    trayRefreshGen++;
    tray.dispose();
  } else if (!tray.getStatus().created) {
    refreshTrayQuick();
  }
}

function broadcastSnapshot(): void {
  snapshot.uptimeSeconds = Math.floor((Date.now() - startedAt) / 1000);
  snapshot.coreCanRollback = fs.existsSync(`${coreBin}.previous`);
  if (mainWindow && !mainWindow.isDestroyed()) {
    mainWindow.setBackgroundColor(resolveWindowBg(snapshot.themeMode, snapshot.dark));
    mainWindow.webContents.send(IPC.snapshotChanged, { ...snapshot });
  }
}

function showOrCreateWindow(): void {
  if (!mainWindow || mainWindow.isDestroyed()) {
    createWindow(true);
    return;
  }
  if (mainWindow.isMinimized()) mainWindow.restore();
  mainWindow.show();
  mainWindow.focus();
}

function toggleWindow(): void {
  if (!mainWindow || mainWindow.isDestroyed()) {
    createWindow(true);
    return;
  }
  if (mainWindow.isVisible() && !mainWindow.isMinimized()) {
    mainWindow.hide();
  } else {
    showOrCreateWindow();
  }
}

function moveWindowToNearestMonitor(): void {
  if (!mainWindow || mainWindow.isDestroyed()) {
    createWindow(true);
    return;
  }
  const bounds = mainWindow.getBounds();
  const display = screen.getDisplayMatching(bounds);
  const wa = display.workArea;
  const x = Math.max(wa.x, Math.min(bounds.x, wa.x + wa.width - bounds.width));
  const y = Math.max(wa.y, Math.min(bounds.y, wa.y + wa.height - bounds.height));
  mainWindow.setBounds({ x, y, width: bounds.width, height: bounds.height });
  showOrCreateWindow();
}

let exitCleanup: Promise<void> | null = null;
let tunFailureWatch: TunFailureWatch | null = null;

function readMihomoLogTail(maxLines = 120): string[] {
  try {
    const logPath = path.join(clashPath, 'logs', 'mihomo.log');
    const text = fs.readFileSync(logPath, 'utf8');
    return text
      .split(/\r?\n/)
      .filter((line) => line.length > 0)
      .slice(-maxLines);
  } catch {
    return [];
  }
}

function cancelTunFailureWatch(): void {
  tunFailureWatch?.cancel();
  tunFailureWatch = null;
}

async function shutdownRuntime(): Promise<void> {
  if (autoUpdateTimer) clearInterval(autoUpdateTimer);
  globalShortcut.unregisterAll();
  pacServer.stop();
  tray.dispose();
  subconvCtl.stop();
  if (process.platform === 'win32' && snapshot.systemProxy) {
    try {
      await syncSystemProxy(false);
    } catch (err) {
      appendAppLog(`SYSPROXY_EXIT_ERR: ${err}`);
    }
  }
  await mihomo.stop().catch(() => undefined);
  if (!isIsolatedHome && serviceCtl.state === 'running') {
    await serviceCtl.stop().catch(() => undefined);
  }
}

function runExitCleanup(): Promise<void> {
  if (!exitCleanup) exitCleanup = shutdownRuntime();
  return exitCleanup;
}

async function relaunchApp(): Promise<void> {
  isQuitting = true;
  await runExitCleanup();
  // Relaunch inherits current normal-user token (no UAC); SCM service owns LocalSystem mihomo.exe.
  app.relaunch();
  app.exit(0);
}

function canEnableTun(): boolean {
  return tunServiceAllows({
    isolatedHome: isIsolatedHome,
    mode: snapshot.mode,
    serviceState: snapshot.serviceState,
  });
}

async function applyTunEnable(enable: boolean): Promise<boolean> {
  cancelTunFailureWatch();
  if (enable && !canEnableTun()) {
    snapshot.tunEnable = false;
    writeSettings(clashPath, { tunEnable: false });
    appendAppLog('TUN: refused without Service Mode running.');
    refreshTrayQuick();
    broadcastSnapshot();
    return false;
  }
  const prev = snapshot.tunEnable;
  snapshot.tunEnable = enable;
  writeSettings(clashPath, { tunEnable: enable });
  try {
    await reapplyActiveProfile();
  } catch (err) {
    snapshot.tunEnable = prev;
    writeSettings(clashPath, { tunEnable: prev });
    refreshTrayQuick();
    broadcastSnapshot();
    throw err;
  }
  if (enable && process.platform === 'win32') {
    tunFailureWatch = scheduleTunFailureWatch(8000, () => readMihomoLogTail(), (line) => {
      cancelTunFailureWatch();
      snapshot.lastAlert = {
        code: 'tun',
        summary:
          snapshot.locale === 'zh-CN' ? 'TUN 启动失败，已自动关闭' : 'TUN failed to start and was reverted',
        detail: line.trim().slice(0, 300),
        timestamp: Date.now(),
      };
      void applyTunEnable(false)
        .catch(() => undefined)
        .then(() => {
          appendAppLog(`TUN: startup failed, reverted (${line.trim().slice(0, 200)})`);
          refreshTrayQuick();
          broadcastSnapshot();
        });
    });
  }
  refreshTrayQuick();
  broadcastSnapshot();
  return true;
}

const tray = new AppTray({
  onToggleWindow: toggleWindow,
  onShowWindow: showOrCreateWindow,
  onMode: (mode: ProxyMode) => {
    snapshot.proxyMode = mode;
    writeSettings(clashPath, { mode });
    void mihomo.request('PATCH', '/configs', { mode }).catch(() => undefined);
    maybeBreakConnections('mode');
    refreshTrayQuick();
    broadcastSnapshot();
  },
  onToggleProxy: () => {
    const next = !snapshot.systemProxy;
    snapshot.systemProxy = next;
    writeSettings(clashPath, { systemProxy: next });
    refreshTrayQuick();
    broadcastSnapshot();
    void syncSystemProxy(next).catch((e) => {
      appendAppLog(`SYSPROXY: ${e}`);
      snapshot.systemProxy = !next;
      writeSettings(clashPath, { systemProxy: !next });
      refreshTrayQuick();
      broadcastSnapshot();
    });
  },
  onToggleTun: () => {
    void applyTunEnable(!snapshot.tunEnable).catch((err) => {
      appendAppLog(`TUN: ${err}`);
    });
  },
  onToggleMixin: () => {
    const prev = snapshot.mixinEnable;
    snapshot.mixinEnable = !prev;
    writeSettings(clashPath, { mixinEnable: snapshot.mixinEnable });
    void reapplyActiveProfile()
      .catch((err) => {
        snapshot.mixinEnable = prev;
        writeSettings(clashPath, { mixinEnable: prev });
        appendAppLog(`MIXIN: ${err}`);
      })
      .finally(() => {
        refreshTrayQuick();
        broadcastSnapshot();
      });
  },
  onSelectProxy: (groupName: string, proxyName: string) => {
    void mihomo
      .request('PUT', `/proxies/${encodeURIComponent(groupName)}`, { name: proxyName })
      .then(() => {
        saveProfileSelected(profilesPath, groupName, proxyName);
        refreshTrayQuick();
        return breakConnectionsForProxy(groupName);
      })
      .catch(() => undefined);
  },
  onCloseAllConnections: () => {
    void mihomo.request('DELETE', '/connections').catch(() => undefined);
  },
  onToggleDevTools: () => {
    mainWindow?.webContents.toggleDevTools();
  },
  onMoveToNearestMonitor: moveWindowToNearestMonitor,
  onRestart: () => {
    void relaunchApp();
  },
  onForceQuit: () => {
    isQuitting = true;
    void runExitCleanup().finally(() => process.exit(0));
  },
  onQuit: () => {
    isQuitting = true;
    app.quit();
  },
});

function registerHotkeys(): void {
  globalShortcut.unregisterAll();
  const s = readSettings(clashPath);
  const hk = (s.hotkeys as Record<string, string> | undefined) ?? {};
  const bind = (acc: string | undefined, fn: () => void) => {
    const trimmed = typeof acc === 'string' ? acc.trim() : '';
    if (!trimmed) return;
    try {
      globalShortcut.register(trimmed, fn);
    } catch (e) {
      appendAppLog(`HOTKEY_ERR (${trimmed}): ${e}`);
    }
  };
  bind(hk.toggleWindow, toggleWindow);
  bind(hk.toggleProxy, () => {
    const next = !snapshot.systemProxy;
    snapshot.systemProxy = next;
    writeSettings(clashPath, { systemProxy: next });
    refreshTrayQuick();
    broadcastSnapshot();
    void syncSystemProxy(next).catch((e) => {
      appendAppLog(`SYSPROXY: ${e}`);
      snapshot.systemProxy = !next;
      writeSettings(clashPath, { systemProxy: !next });
      refreshTrayQuick();
      broadcastSnapshot();
    });
  });
  bind(hk.toggleTun, () => {
    applyTunEnable(!snapshot.tunEnable);
  });
  bind(hk.toggleMixin, () => {
    snapshot.mixinEnable = !snapshot.mixinEnable;
    writeSettings(clashPath, { mixinEnable: snapshot.mixinEnable });
    void reapplyActiveProfile().catch(() => undefined);
    refreshTrayQuick();
    broadcastSnapshot();
  });
  bind(hk.modeRule, () => {
    snapshot.proxyMode = 'rule';
    writeSettings(clashPath, { mode: 'rule' });
    void mihomo.request('PATCH', '/configs', { mode: 'rule' }).catch(() => undefined);
    maybeBreakConnections('mode');
    refreshTrayQuick();
    broadcastSnapshot();
  });
  bind(hk.modeGlobal, () => {
    snapshot.proxyMode = 'global';
    writeSettings(clashPath, { mode: 'global' });
    void mihomo.request('PATCH', '/configs', { mode: 'global' }).catch(() => undefined);
    maybeBreakConnections('mode');
    refreshTrayQuick();
    broadcastSnapshot();
  });
  bind(hk.modeDirect, () => {
    snapshot.proxyMode = 'direct';
    writeSettings(clashPath, { mode: 'direct' });
    void mihomo.request('PATCH', '/configs', { mode: 'direct' }).catch(() => undefined);
    maybeBreakConnections('mode');
    refreshTrayQuick();
    broadcastSnapshot();
  });
  bind(hk.modeScript, () => {
    appendAppLog('HOTKEY modeScript: Mihomo core does not support legacy script mode.');
  });
  bind(hk.runTrayScript, () => {
    appendAppLog('HOTKEY runTrayScript triggered.');
  });
}

function buildDownloadOptions(profileHeadersRaw?: string): DownloadOptions {
  const s = readSettings(clashPath);
  return {
    parsersYaml: typeof s.parsers === 'string' ? s.parsers : undefined,
    globalHeadersYaml: typeof s.profileHeaders === 'string' ? s.profileHeaders : undefined,
    profileHeadersRaw,
    unsafeUrlsYaml: typeof s.unsafeUrls === 'string' ? s.unsafeUrls : undefined,
    localProxyPort: snapshot.connected ? snapshot.port : 0,
  };
}

function startAutoUpdateLoop(): void {
  if (autoUpdateTimer) clearInterval(autoUpdateTimer);
  autoUpdateTimer = setInterval(async () => {
    const catalog = readCatalog(profilesPath);
    const now = new Date();
    let started = 0;
    for (let i = 0; i < catalog.files.length; i++) {
      if (started >= 4) break;
      const f = catalog.files[i];
      if (!f.url) continue;
      const rule = typeof f.cron === 'string' ? f.cron.trim() : '';
      if (rule && !parseProfileCron(rule)) {
        appendAppLog(`refresh: invalid cron for ${f.time}: ${rule}`);
        continue;
      }
      if (!f.interval && !rule) continue;
      let mtimeMs = startedAt;
      try {
        mtimeMs = fs.statSync(path.join(profilesPath, f.time)).mtimeMs;
      } catch {
        continue;
      }
      if (!profileRefreshDue(f, mtimeMs, now)) continue;
      const backoffKey = f.time;
      const last = lastAutoUpdated.get(backoffKey) ?? 0;
      if (now.getTime() - last < 60_000) continue;
      lastAutoUpdated.set(backoffKey, now.getTime());
      started++;
      await downloadProfile(f.url, profilesPath, f.time, buildDownloadOptions(f.headers)).catch((e) =>
        appendAppLog(`AUTO_UPDATE_ERR (${f.name}): ${e}`),
      );
    }
  }, 60 * 1000);
}

async function seedDefaultMmdb(): Promise<void> {
  try {
    const target = path.join(clashPath, 'Country.mmdb');
    try {
      await fs.promises.access(target);
      return;
    } catch {
      // target does not exist yet
    }
    const src = path.join(resourcesPath, 'static', 'files', 'default', 'Country.mmdb');
    if (src) {
      try {
        await fs.promises.access(src);
      } catch {
        return;
      }
      await fs.promises.mkdir(clashPath, { recursive: true });
      await fs.promises.copyFile(src, target);
    }
  } catch (e) {
    appendAppLog(`SEED_MMDB_ERR: ${e}`);
  }
}

async function restoreProfileSelected(activeItem?: ProfileItem): Promise<void> {
  if (!activeItem?.selected || activeItem.selected.length === 0) return;
  for (const sel of activeItem.selected) {
    if (!sel?.name || !sel?.now) continue;
    await mihomo
      .request('PUT', `/proxies/${encodeURIComponent(sel.name)}`, { name: sel.now })
      .catch(() => undefined);
  }
}

async function startLocalCoreWithRetry(attempts = 3): Promise<void> {
  let lastError: unknown;
  for (let attempt = 1; attempt <= attempts; attempt++) {
    try {
      await mihomo.start(false);
      return;
    } catch (err) {
      lastError = err;
      appendAppLog(`CORE_LOCAL_START_ERR (attempt ${attempt}/${attempts}): ${err}`);
      await mihomo.stop().catch(() => undefined);
      if (attempt < attempts) {
        await new Promise((resolve) => setTimeout(resolve, attempt * 400));
      }
    }
  }
  throw lastError instanceof Error ? lastError : new Error(String(lastError));
}

async function startActiveCore(): Promise<void> {
  await seedDefaultMmdb();
  const catalog = readCatalog(profilesPath);
  const activeItem =
    catalog.index >= 0 && catalog.files[catalog.index] ? catalog.files[catalog.index] : undefined;
  const activeProfile = activeItem ? path.join(profilesPath, activeItem.time) : null;
  const settings = readSettings(clashPath);

  // Auto-generate a controller secret on first run so the local API is authenticated.
  if (!settings.secret && !mihomo.info.secret) {
    settings.secret = crypto.randomBytes(16).toString('hex');
    writeSettings(clashPath, { secret: settings.secret });
  }

  if (forceRandomPorts || snapshot.randomPort) {
    const rPort = await findFreePort();
    snapshot.port = rPort;
    activeSessionMixedPort = rPort;
    if (!forceRandomPorts) {
      settings['mixed-port'] = rPort;
    }
  } else {
    activeSessionMixedPort = undefined;
  }

  let overrideControllerPort: number | undefined;
  if (forceRandomPorts || settings.randomControllerPort) {
    for (let attempt = 0; attempt < 5; attempt++) {
      const candidate = await findFreePort();
      if (candidate !== activeSessionMixedPort) {
        overrideControllerPort = candidate;
        break;
      }
    }
    if (overrideControllerPort === undefined) overrideControllerPort = await findFreePort();
    activeSessionControllerPort = overrideControllerPort;
  } else {
    activeSessionControllerPort = undefined;
  }

  mihomo.renderRuntimeConfig(activeProfile, settings, {
    overrideControllerPort,
    overrideMixedPort: activeSessionMixedPort,
    profileMeta: activeItem ? { name: activeItem.name, url: activeItem.url } : undefined,
  });

  let state: ServiceState = 'not_installed';
  let probeFailed = false;
  if (!isIsolatedHome) {
    try {
      state = await serviceCtl.queryState();
    } catch (err) {
      appendAppLog(`SERVICE_STATE_PROBE_ERR: ${err}`);
      if (isServiceMissingError(err)) state = 'not_installed';
      else probeFailed = true;
    }
  }
  serviceStateGeneration++;
  if (probeFailed) snapshot.serviceState = 'probe_failed';
  snapshot.serviceNeedUpdate = isIsolatedHome
    ? false
    : await serviceCtl.needsUpdate(clashPath, resourcesPath, coreBin);

  try {
    if (!probeFailed && !isIsolatedHome && state !== 'not_installed') {
      try {
        await mihomo.start(true);
        serviceStateGeneration++;
        snapshot.serviceState = 'running';
        snapshot.mode = 'service';
        snapshot.serviceNeedUpdate = await serviceCtl.needsUpdate(clashPath, resourcesPath, coreBin);
      } catch (svcErr) {
        appendAppLog(`SERVICE_START_ERR (falling back to local): ${svcErr}`);
        await serviceCtl.stop().catch((stopErr) => {
          appendAppLog(`SERVICE_STOP_ERR: ${stopErr}`);
        });
        await startLocalCoreWithRetry();
        snapshot.serviceState = await serviceCtl.queryState().catch(() => 'stopped' as const);
        snapshot.mode = 'local';
      }
    } else {
      await startLocalCoreWithRetry();
      snapshot.mode = 'local';
    }
    // A port-conflict retry may have reallocated controller/mixed ports inside
    // MihomoController; keep the session and persisted settings in sync.
    if (activeSessionControllerPort !== undefined) {
      activeSessionControllerPort = mihomo.info.port;
    }
    if (activeSessionMixedPort !== undefined && mihomo.activeMixedPort > 0) {
      activeSessionMixedPort = mihomo.activeMixedPort;
      snapshot.port = activeSessionMixedPort;
      if (!forceRandomPorts) {
        settings['mixed-port'] = activeSessionMixedPort;
        writeSettings(clashPath, { 'mixed-port': activeSessionMixedPort });
      }
    }
    const ver = await mihomo.request<{ version?: string }>('GET', '/version');
    snapshot.connected = true;
    snapshot.coreStarting = false;
    if (snapshot.lastAlert?.code === 'core') snapshot.lastAlert = null;
    snapshot.coreVersion = ver?.version ? `Mihomo ${ver.version}` : 'Mihomo';
    await restoreProfileSelected(activeItem);
    // Re-point the OS system proxy to the (possibly randomized) active port.
    if (snapshot.systemProxy) {
      try {
        await syncSystemProxy(true);
      } catch (e) {
        appendAppLog(`SYSPROXY_START_ERR: ${e}`);
        await disableSystemProxyAfterCoreFailure('start-sync');
      }
    }
  } catch (e) {
    snapshot.connected = false;
    snapshot.coreStarting = false;
    const msg = e instanceof Error ? e.message : String(e);
    snapshot.lastAlert = {
      code: msg.toLowerCase().includes('port') ? 'port' : 'core',
      summary: snapshot.locale === 'zh-CN' ? '核心启动失败' : 'Failed to start core',
      detail: msg,
      timestamp: Date.now(),
    };
    const binVer = await mihomo.getBinaryVersion();
    if (binVer) snapshot.coreVersion = `Mihomo ${binVer}`;
    appendAppLog(`CORE_START_ERR: ${e}`);
    await disableSystemProxyAfterCoreFailure('start');
  }
  refreshTrayQuick();
  broadcastSnapshot();
}

async function reapplyActiveProfile(): Promise<void> {
  const catalog = readCatalog(profilesPath);
  const activeItem =
    catalog.index >= 0 && catalog.files[catalog.index] ? catalog.files[catalog.index] : undefined;
  const activeProfile = activeItem ? path.join(profilesPath, activeItem.time) : null;
  const settings = readSettings(clashPath);
  await mihomo.applyProfile(activeProfile, settings, {
    overrideMixedPort: activeSessionMixedPort,
    overrideControllerPort: activeSessionControllerPort,
    profileMeta: activeItem ? { name: activeItem.name, url: activeItem.url } : undefined,
  });
  await restoreProfileSelected(activeItem);
  snapshot.connected = true;
  refreshTrayQuick();
  broadcastSnapshot();
}

function extractProtocolInstallUrl(argv: string[]): string {
  for (const arg of argv) {
    if (!arg || !arg.toLowerCase().startsWith('clash://')) continue;
    try {
      const parsed = new URL(arg);
      if (parsed.hostname === 'install-config' || parsed.pathname.includes('install-config')) {
        const subUrl = parsed.searchParams.get('url');
        if (subUrl && (subUrl.startsWith('http://') || subUrl.startsWith('https://'))) {
          return subUrl;
        }
      }
    } catch {
      // ignore invalid protocol url
    }
  }
  return '';
}

function dispatchProtocolUrl(url: string): void {
  if (!url) return;
  showOrCreateWindow();
  if (mainWindow && !mainWindow.isDestroyed()) {
    mainWindow.webContents.send(IPC.protocolInstall, url);
  } else {
    pendingProtocolUrl = url;
  }
}

const rendererIndexPath = path.resolve(__dirname, '../renderer/index.html');
const configuredSessions = new WeakSet<Session>();
const CLIPBOARD_PERMISSIONS = new Set(['clipboard-read', 'clipboard-sanitized-write']);
const devServerUrl = app.isPackaged ? undefined : process.env.VITE_DEV_SERVER_URL;
const isAppUrl = createAppUrlPolicy({
  rendererIndexPath,
  devServerUrl,
});

function isAppWebContents(wc: WebContents | null | undefined): boolean {
  return isAppUrl(wc?.mainFrame?.url);
}

function createWindow(forceShow = false): void {
  mainWindow = new BrowserWindow({
    width: 850,
    height: 603,
    minWidth: 850,
    minHeight: 603,
    useContentSize: true,
    frame: false,
    titleBarStyle: 'hidden',
    show: false,
    icon: trayIconCandidates.find((p) => fs.existsSync(p)),
    backgroundColor: resolveWindowBg(snapshot.themeMode, snapshot.dark),
    webPreferences: {
      preload: path.join(__dirname, '../preload/index.cjs'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
    },
  });

  const ses = mainWindow.webContents.session;
  if (ses && !configuredSessions.has(ses)) {
    configuredSessions.add(ses);
    const csp = buildContentSecurityPolicy({ devServerUrl });
    ses.webRequest?.onHeadersReceived((details, callback) => {
      const responseHeaders: Record<string, string[]> = {};
      for (const [key, value] of Object.entries(details.responseHeaders ?? {})) {
        if (key.toLowerCase() === 'content-security-policy') continue;
        responseHeaders[key] = value;
      }
      if (!details.resourceType || details.resourceType === 'mainFrame') {
        responseHeaders['Content-Security-Policy'] = [csp];
      }
      callback({ responseHeaders });
    });
    ses.setPermissionCheckHandler((webContents, permission) => (
      CLIPBOARD_PERMISSIONS.has(permission) && isAppWebContents(webContents)
    ));
    ses.setPermissionRequestHandler((webContents, permission, callback) => {
      callback(CLIPBOARD_PERMISSIONS.has(permission) && isAppWebContents(webContents));
    });
  }

  mainWindow.webContents.on('will-navigate', (ev, url) => {
    if (!isAppUrl(url)) ev.preventDefault();
  });
  mainWindow.webContents.on('will-frame-navigate', (details) => {
    const mainFrame = mainWindow?.webContents.mainFrame;
    if (
      details.isMainFrame === false ||
      (details.frame && mainFrame && details.frame !== mainFrame) ||
      !isAppUrl(details.url)
    ) {
      details.preventDefault();
    }
  });
  mainWindow.webContents.on('will-attach-webview', (ev) => {
    ev.preventDefault();
  });
  mainWindow.webContents.setWindowOpenHandler(({ url }) => {
    try {
      const parsed = new URL(url);
      if (parsed.protocol === 'http:' || parsed.protocol === 'https:') {
        void shell.openExternal(parsed.toString());
      }
    } catch {
      // ignore malformed popup URLs
    }
    return { action: 'deny' };
  });

  mainWindow.webContents.on('context-menu', (_ev, params) => {
    if (!isAppWebContents(mainWindow?.webContents)) return;
    const hasSelection = Boolean(params?.selectionText && params.selectionText.trim());
    const isEditable = Boolean(params?.isEditable);
    if (!isEditable && !hasSelection) return;
    const zh = snapshot.locale === 'zh-CN';
    const flags = params?.editFlags;
    const template: MenuItemConstructorOptions[] = isEditable
      ? [
          { label: zh ? '剪切' : 'Cut', role: 'cut', enabled: Boolean(flags?.canCut) },
          { label: zh ? '复制' : 'Copy', role: 'copy', enabled: Boolean(flags?.canCopy) },
          { label: zh ? '粘贴' : 'Paste', role: 'paste', enabled: Boolean(flags?.canPaste) },
          { type: 'separator' },
          { label: zh ? '全选' : 'Select All', role: 'selectAll', enabled: Boolean(flags?.canSelectAll) },
        ]
      : [
          { label: zh ? '复制' : 'Copy', role: 'copy', enabled: true },
        ];
    Menu.buildFromTemplate(template).popup({ window: mainWindow ?? undefined });
  });

  mainWindow.on('close', (ev) => {
    if (!isQuitting && snapshot.closeToTray) {
      ev.preventDefault();
      if (snapshot.lightweightMode) {
        mainWindow?.destroy();
        mainWindow = null;
      } else {
        mainWindow?.hide();
      }
    }
  });

  mainWindow.once('ready-to-show', () => {
    if (forceShow || !snapshot.silentStart) {
      mainWindow?.show();
    }
    if (pendingProtocolUrl) {
      const url = pendingProtocolUrl;
      pendingProtocolUrl = '';
      mainWindow?.webContents.send(IPC.protocolInstall, url);
    }
  });
  void mainWindow.loadFile(path.join(__dirname, '../renderer/index.html'));
}

let serviceStatusRefreshPromise: Promise<void> | null = null;

function refreshServiceStatusInBackground(): Promise<void> {
  if (isIsolatedHome || serviceStatusRefreshPromise) return serviceStatusRefreshPromise ?? Promise.resolve();
  const gen = serviceStateGeneration;
  const prevState = snapshot.serviceState;
  const prevNeedUpdate = snapshot.serviceNeedUpdate;
  serviceStatusRefreshPromise = (async () => {
    try {
      const [nextState, nextNeedUpdate] = await Promise.all([
        serviceCtl.queryState().catch((err) => {
          appendAppLog(`SERVICE_STATE_PROBE_ERR: ${err}`);
          return null;
        }),
        serviceCtl.needsUpdate(clashPath, resourcesPath, coreBin).catch((err) => {
          appendAppLog(`SERVICE_UPDATE_PROBE_ERR: ${err}`);
          return null;
        }),
      ]);
      // Skip applying stale values if a foreground service action updated state mid-flight.
      if (
        serviceStateGeneration !== gen ||
        snapshot.serviceState !== prevState ||
        snapshot.serviceNeedUpdate !== prevNeedUpdate
      ) {
        return;
      }
      if (nextState !== null) snapshot.serviceState = nextState;
      if (nextNeedUpdate !== null) snapshot.serviceNeedUpdate = nextNeedUpdate;
      if (
        prevState === 'running' &&
        nextState !== null &&
        nextState !== 'running' &&
        snapshot.connected
      ) {
        snapshot.connected = false;
        refreshTrayQuick();
        if (snapshot.systemProxy) {
          void disableSystemProxyAfterCoreFailure('service-stop');
        }
      }
      if (snapshot.serviceState !== prevState || snapshot.serviceNeedUpdate !== prevNeedUpdate) {
        broadcastSnapshot();
      }
    } finally {
      serviceStatusRefreshPromise = null;
    }
  })();
  return serviceStatusRefreshPromise;
}

const SENSITIVE_IPC_CHANNELS = new Set<string>([
  IPC.appQuit,
  IPC.appRelaunch,
  IPC.controllerUpdate,
  IPC.coreUpdate,
  IPC.coreRollback,
  IPC.profilesImportPath,
  IPC.profilesExport,
  IPC.profilesOpenExternal,
  IPC.profilesShowInFolder,
  IPC.backupExport,
  IPC.backupImport,
  IPC.serviceAction,
  IPC.tapAction,
  IPC.openPath,
  IPC.openExternal,
  IPC.openTerminal,
  IPC.openLoopback,
]);

// ---------------------------------------------------------------------------
// Privileged IPC authorization (layer 2, beyond sender trust).
//
// Elevated tier: per-channel fixed-window rate limiting (8 calls / 15 s) so a
// compromised renderer cannot script bulk destructive actions.
// Critical tier: tighter limits (3 calls / 30 s) plus a native confirm dialog
// rendered by the main process. Renderer content cannot suppress or fake the
// confirmation, so system-level actions always need a real human gesture.
// ---------------------------------------------------------------------------

const elevatedLimiter = createRateLimiter({ max: 8, windowMs: 15_000 });
const criticalLimiter = createRateLimiter({ max: 3, windowMs: 30_000 });

function logPrivilegeEvent(kind: 'IPC_RATELIMITED' | 'IPC_REFUSED', info: { channel: string; reason: string }): void {
  appendAppLog(`${kind} channel=${info.channel} reason=${info.reason}`);
}

function makeElevatedGate() {
  return createPrivilegeGate({
    tier: 'elevated',
    limiter: elevatedLimiter,
    onRateLimited: (info) => logPrivilegeEvent('IPC_RATELIMITED', info),
    onRefused: (info) => logPrivilegeEvent('IPC_REFUSED', info),
    onAudit: (channel) => {
      if (SENSITIVE_IPC_CHANNELS.has(channel)) appendAppLog(`IPC_AUDIT channel=${channel}`);
    },
  });
}

interface CriticalConfirmSpec {
  title: string;
  en: string;
  zh: string;
}

async function confirmPrivilegedAction(spec: CriticalConfirmSpec): Promise<boolean> {
  const zh = snapshot.locale === 'zh-CN';
  const box = {
    type: 'warning' as const,
    buttons: [zh ? '取消' : 'Cancel', zh ? '继续' : 'Continue'],
    defaultId: 0,
    cancelId: 0,
    title: spec.title,
    message: zh ? spec.zh : spec.en,
  };
  const choice =
    mainWindow && !mainWindow.isDestroyed()
      ? await dialog.showMessageBox(mainWindow, box)
      : await dialog.showMessageBox(box);
  return choice.response === 1;
}

function makeCriticalGate(spec: CriticalConfirmSpec) {
  return createPrivilegeGate({
    tier: 'critical',
    limiter: criticalLimiter,
    confirm: () => confirmPrivilegedAction(spec),
    onRateLimited: (info) => logPrivilegeEvent('IPC_RATELIMITED', info),
    onRefused: (info) => logPrivilegeEvent('IPC_REFUSED', info),
    onAudit: (channel) => appendAppLog(`IPC_AUDIT channel=${channel}`),
  });
}

// Renderer trust boundary: every ipcMain.handle registration in this file
// MUST go through `handleTrusted` (createTrustedIpcHandler). There are no
// ipcMain.on/once listeners; main->renderer events (webContents.send) target
// the trusted main window only. See docs/security/electron-ipc.md for the
// compromised-renderer threat model and remaining blast radius.
function registerIpc(): void {
  const handleTrusted = createTrustedIpcHandler({
    ipcMain,
    getTrustedWebContents: () =>
      mainWindow && !mainWindow.isDestroyed() ? mainWindow.webContents : null,
    isAppUrl,
    onRejected: (info) => {
      appendAppLog(
        `IPC_REJECTED channel=${info.channel} reason=${info.reason} sender=${info.senderUrl ?? 'unknown'} frame=${info.frameUrl ?? 'unknown'}`,
      );
    },
    onAccepted: (channel) => {
      if (SENSITIVE_IPC_CHANNELS.has(channel)) {
        appendAppLog(`IPC_AUDIT channel=${channel}`);
      }
    },
  });

  const elevatedGate = makeElevatedGate();

  handleTrusted(IPC.getSnapshot, () => {
    if (!isIsolatedHome) {
      void refreshServiceStatusInBackground();
    }
    snapshot.uptimeSeconds = Math.floor((Date.now() - startedAt) / 1000);
    snapshot.coreCanRollback = fs.existsSync(`${coreBin}.previous`);
    return { ...snapshot };
  });

  handleTrusted(IPC.setLocale, (_e, locale: Locale) => {
    const safeLocale = assertLocale(locale);
    snapshot.locale = safeLocale;
    writeSettings(clashPath, { language: safeLocale });
    refreshTrayQuick();
    broadcastSnapshot();
  });

async function confirmAllowLanEnable(): Promise<boolean> {
  const box = {
    type: 'warning' as const,
    buttons: ['Cancel', 'Allow'],
    defaultId: 0,
    cancelId: 0,
    title: 'Allow LAN',
    message: 'Allow LAN exposes the mixed port on non-loopback interfaces. Continue?',
  };
  const choice =
    mainWindow && !mainWindow.isDestroyed()
      ? await dialog.showMessageBox(mainWindow, box)
      : await dialog.showMessageBox(box);
  return choice.response === 1;
}

  handleTrusted(IPC.setSetting, async (_e, key: string, value: unknown) => {
    const parsed = assertSetSettingArgs(key, value);
    key = parsed.key;
    value = parsed.value;
    if (key === 'allowLan') {
      const next = Boolean(value);
      if (next && !snapshot.allowLan && !(await confirmAllowLanEnable())) {
        return { ...snapshot };
      }
      const prevAllowLan = snapshot.allowLan;
      snapshot.allowLan = next;
      writeSettings(clashPath, { 'allow-lan': snapshot.allowLan });
      try {
        await mihomo.request('PATCH', '/configs', { 'allow-lan': snapshot.allowLan });
      } catch (err) {
        snapshot.allowLan = prevAllowLan;
        writeSettings(clashPath, { 'allow-lan': prevAllowLan });
        throw err;
      }
    } else if (key === 'ipv6') {
      const prevIpv6 = snapshot.ipv6;
      snapshot.ipv6 = Boolean(value);
      writeSettings(clashPath, { ipv6: snapshot.ipv6 });
      try {
        await mihomo.request('PATCH', '/configs', { ipv6: snapshot.ipv6 });
      } catch (err) {
        snapshot.ipv6 = prevIpv6;
        writeSettings(clashPath, { ipv6: prevIpv6 });
        throw err;
      }
    } else if (key === 'systemProxy') {
      const nextVal = Boolean(value);
      const prev = snapshot.systemProxy;
      snapshot.systemProxy = nextVal;
      try {
        await syncSystemProxy(nextVal);
        writeSettings(clashPath, { systemProxy: nextVal });
      } catch (err) {
        snapshot.systemProxy = prev;
        writeSettings(clashPath, { systemProxy: prev });
        throw err;
      }
    } else if (key === 'proxyType' && (value === 'http' || value === 'pac')) {
      snapshot.proxyType = value as ProxyType;
      writeSettings(clashPath, { proxyType: snapshot.proxyType });
      if (snapshot.systemProxy) await syncSystemProxy(true);
    } else if (key === 'randomPort') {
      const prevRandom = snapshot.randomPort;
      const prevPort = snapshot.port;
      const prevSessionPort = activeSessionMixedPort;
      const prevSysProxy = snapshot.systemProxy;
      snapshot.randomPort = Boolean(value);
      writeSettings(clashPath, { randomPort: snapshot.randomPort });
      try {
        if (snapshot.randomPort) {
          const rPort = await findFreePort();
          snapshot.port = rPort;
          activeSessionMixedPort = rPort;
        } else {
          activeSessionMixedPort = undefined;
          const s = readSettings(clashPath);
          if (typeof s['mixed-port'] === 'number') snapshot.port = s['mixed-port'];
        }
        await reapplyActiveProfile();
        if (snapshot.systemProxy) await syncSystemProxy(true);
      } catch (err) {
        snapshot.randomPort = prevRandom;
        snapshot.port = prevPort;
        activeSessionMixedPort = prevSessionPort;
        writeSettings(clashPath, { randomPort: prevRandom });
        if (prevSysProxy) await syncSystemProxy(true).catch(() => undefined);
        throw err;
      }
    } else if (key === 'closeToTray') {
      snapshot.closeToTray = Boolean(value);
      writeSettings(clashPath, { closeToTray: snapshot.closeToTray });
    } else if (key === 'silentStart') {
      snapshot.silentStart = Boolean(value);
      writeSettings(clashPath, { silentStart: snapshot.silentStart });
    } else if (key === 'lightweightMode') {
      snapshot.lightweightMode = Boolean(value);
      writeSettings(clashPath, { lightweightMode: snapshot.lightweightMode });
    } else if (key === 'tunEnable') {
      await applyTunEnable(Boolean(value));
    } else if (key === 'mixinEnable') {
      const prevMixin = snapshot.mixinEnable;
      snapshot.mixinEnable = Boolean(value);
      writeSettings(clashPath, { mixinEnable: snapshot.mixinEnable });
      try {
        await reapplyActiveProfile();
      } catch (err) {
        snapshot.mixinEnable = prevMixin;
        writeSettings(clashPath, { mixinEnable: prevMixin });
        throw err;
      }
    } else if (key === 'autoLaunch') {
      snapshot.autoLaunch = Boolean(value);
      writeSettings(clashPath, { autoLaunch: snapshot.autoLaunch });
      if (process.platform === 'win32' || process.platform === 'darwin') {
        app.setLoginItemSettings({ openAtLogin: snapshot.autoLaunch });
      }
    } else if (key === 'themeMode') {
      snapshot.themeMode = resolveThemeMode(value);
      snapshot.dark = resolveIsDark(snapshot.themeMode);
      writeSettings(clashPath, { theme: snapshot.themeMode });
    } else if (key === 'dark') {
      snapshot.dark = Boolean(value);
      snapshot.themeMode = snapshot.dark ? 'dark' : 'light';
      writeSettings(clashPath, { theme: snapshot.themeMode });
    } else if (key === 'port' && typeof value === 'number') {
      const prevPort = snapshot.port;
      const prevSessionPort = activeSessionMixedPort;
      snapshot.port = value;
      activeSessionMixedPort = value;
      writeSettings(clashPath, { 'mixed-port': value });
      try {
        await mihomo.request('PATCH', '/configs', { 'mixed-port': value });
        if (snapshot.systemProxy) await syncSystemProxy(true);
      } catch (err) {
        snapshot.port = prevPort;
        activeSessionMixedPort = prevSessionPort;
        writeSettings(clashPath, { 'mixed-port': prevPort });
        throw err;
      }
    } else if (key === 'logLevel' && typeof value === 'string') {
      const prev = snapshot.logLevel;
      snapshot.logLevel = value;
      writeSettings(clashPath, { 'log-level': value });
      try {
        await mihomo.request('PATCH', '/configs', { 'log-level': value });
      } catch (err) {
        snapshot.logLevel = prev;
        writeSettings(clashPath, { 'log-level': prev });
        throw err;
      }
    } else if (key === 'mode' && (value === 'rule' || value === 'global' || value === 'direct')) {
      const prevMode = snapshot.proxyMode;
      snapshot.proxyMode = value;
      writeSettings(clashPath, { mode: value });
      try {
        await mihomo.request('PATCH', '/configs', { mode: value });
        maybeBreakConnections('mode');
      } catch (err) {
        snapshot.proxyMode = prevMode;
        writeSettings(clashPath, { mode: prevMode });
        throw err;
      }
    } else if (key === 'hideTrayIcon') {
      const hide = Boolean(value);
      writeSettings(clashPath, { hideTrayIcon: hide });
      syncTrayVisibility(hide);
    }
    refreshTrayQuick();
    broadcastSnapshot();
  });

  handleTrusted(IPC.settingsRead, () => readSettings(clashPath));
  handleTrusted(IPC.settingsReset, async () => {
    return elevatedGate(IPC.settingsReset, IPC.settingsReset, async () => {
    const defaults: SettingsMap = {
      language: snapshot.locale,
      theme: 'light',
      'mixed-port': snapshot.port,
      'allow-lan': false,
      ipv6: false,
      'log-level': 'info',
      mode: 'rule',
      proxyType: 'http',
      systemProxy: false,
      tunEnable: false,
      mixinEnable: false,
      autoLaunch: false,
      closeToTray: true,
      silentStart: false,
      lightweightMode: false,
      randomPort: false,
      randomControllerPort: true,
      hideTrayIcon: false,
      trayProxyGroupsStyle: 'flat',
      bypass: '',
      pacScript: '',
      customCSS: '',
      customFont: '',
      mixin: '',
      mixinType: 'yaml',
      mixinJs: '',
      parsers: '',
      hotkeys: {},
      breakConnectionsMode: 'none',
      editorFontSize: 13,
      logPreloadLines: 100,
    };
    const fp = path.join(clashPath, 'cfw-settings.yaml');
    if (fs.existsSync(fp)) fs.unlinkSync(fp);
    const next = writeSettings(clashPath, defaults);
    snapshot.themeMode = 'light';
    snapshot.dark = false;
    snapshot.allowLan = false;
    snapshot.ipv6 = false;
    snapshot.logLevel = 'info';
    snapshot.proxyMode = 'rule';
    snapshot.proxyType = 'http';
    snapshot.systemProxy = false;
    await syncSystemProxy(false).catch((err) => {
      appendAppLog(`SYSPROXY_RESET_ERR: ${err}`);
    });
    snapshot.tunEnable = false;
    snapshot.mixinEnable = false;
    snapshot.autoLaunch = false;
    snapshot.closeToTray = true;
    snapshot.silentStart = false;
    snapshot.lightweightMode = false;
    snapshot.randomPort = false;
    syncTrayVisibility(false);
    registerHotkeys();
    refreshTrayQuick();
    broadcastSnapshot();
    return next;
    });
  });

  handleTrusted(IPC.appQuit, async (_e, force = false) => {
    const forceQuit = assertAppQuitForce(force);
    await elevatedGate(IPC.appQuit, IPC.appQuit, () => {
      isQuitting = true;
      if (forceQuit) {
        return runExitCleanup().then(() => {
          app.exit(0);
        });
      }
      app.quit();
    });
  });

  handleTrusted(IPC.appRelaunch, async () => {
    await elevatedGate(IPC.appRelaunch, IPC.appRelaunch, () => relaunchApp());
  });

  handleTrusted(IPC.settingsPatch, async (_e, patch: SettingsMap) => {
    patch = assertSettingsPatch(patch);
    if (patch.secret !== undefined) {
      throw new Error('Change the controller secret through controller settings.');
    }
    const lanPatch = patch['allow-lan'] ?? patch.allowLan;
    if (lanPatch !== undefined) {
      const nextLan = Boolean(lanPatch);
      if (nextLan && !snapshot.allowLan && !(await confirmAllowLanEnable())) {
        return readSettings(clashPath);
      }
      snapshot.allowLan = nextLan;
      patch['allow-lan'] = nextLan;
      delete patch.allowLan;
      await mihomo.request('PATCH', '/configs', { 'allow-lan': nextLan }).catch(() => undefined);
    }
    const next = writeSettings(clashPath, patch);
    if (patch.theme !== undefined) {
      snapshot.themeMode = resolveThemeMode(patch.theme);
      snapshot.dark = resolveIsDark(snapshot.themeMode);
    }
    if (patch.language === 'en' || patch.language === 'zh-CN') snapshot.locale = patch.language;
    if (typeof patch['mixed-port'] === 'number') snapshot.port = patch['mixed-port'];
    if (
      (patch.bypass !== undefined ||
        patch.pacScript !== undefined ||
        patch.specifyProtocol !== undefined) &&
      snapshot.systemProxy
    ) {
      await syncSystemProxy(true).catch(() => undefined);
    }
    if (patch.hideTrayIcon !== undefined) {
      syncTrayVisibility(Boolean(patch.hideTrayIcon));
    }
    if (
      patch.trayProxyGroupsStyle !== undefined ||
      patch.iconDefault !== undefined ||
      patch.iconSystemProxy !== undefined ||
      patch.useModeIcons !== undefined
    ) {
      refreshTrayQuick();
    }
    if (patch.hotkeys !== undefined) registerHotkeys();
    if (
      patch.mixin !== undefined ||
      patch.mixinJs !== undefined ||
      patch.mixinType !== undefined ||
      patch.mixinEnable !== undefined ||
      patch.interfaceName !== undefined ||
      patch.staticHost !== undefined
    ) {
      await reapplyActiveProfile().catch(() => undefined);
    }
    if ((patch.tun !== undefined || patch.dns !== undefined) && snapshot.tunEnable) {
      await reapplyActiveProfile().catch(() => undefined);
    }
    broadcastSnapshot();
    return next;
  });

  handleTrusted(IPC.getControllerInfo, () => mihomo.info);
  handleTrusted(
    IPC.controllerUpdate,
    async (_e, patch: { host: string; port: number; secret: string }) => {
      if (coreMaintenanceBusy) throw new Error('Core maintenance already running.');
      const cfgPath = path.join(clashPath, 'config.yaml');
      const safePatch = assertControllerPatch(patch);
      const host = safePatch.host || '127.0.0.1';
      const secret = safePatch.secret;
      const port = safePatch.port;
      if (!isLoopbackHostName(host)) {
        throw new Error('Controller host must be a loopback address.');
      }
      const criticalGate = makeCriticalGate({
        title: 'Update controller',
        en: `Re-point the Mihomo controller to ${host}:${port} and restart the core?`,
        zh: `将 Mihomo 控制器切换到 ${host}:${port} 并重启内核？`,
      });
      return criticalGate(IPC.controllerUpdate, IPC.controllerUpdate, async () => {
        coreMaintenanceBusy = true;
        try {
          writeSettings(clashPath, {
            'external-controller': `${host}:${port}`,
            secret,
            randomControllerPort: false,
          });
          if (fs.existsSync(cfgPath)) {
            const cur = fs.readFileSync(cfgPath, 'utf8');
            const next = cur
              .replace(/^external-controller:.*$/m, `external-controller: ${host}:${port}`)
              .replace(/^secret:.*$/m, `secret: ${JSON.stringify(secret)}`);
            fs.writeFileSync(cfgPath, next, 'utf8');
          }
          await mihomo.stop();
          if (!isIsolatedHome && snapshot.mode === 'service') {
            await serviceCtl.stop().catch(() => undefined);
          }
          await startActiveCore();
          return mihomo.info;
        } finally {
          coreMaintenanceBusy = false;
        }
      });
    },
  );

  handleTrusted(
    IPC.mihomoRequest,
    (_e, method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE', endpoint: string, body?: unknown) => {
      const safe = assertMihomoRequestArgs(method, endpoint);
      assertAllowedMihomoIpc(safe.method, safe.endpoint);
      return mihomo.request(safe.method, safe.endpoint, body);
    },
  );

  handleTrusted(IPC.coreRestart, async () => {
    if (coreMaintenanceBusy) throw new Error('Core maintenance already running.');
    await elevatedGate(IPC.coreRestart, IPC.coreRestart, async () => {
      coreMaintenanceBusy = true;
      try {
        await mihomo.stop();
        if (!isIsolatedHome && snapshot.mode === 'service') {
          await serviceCtl.stop().catch(() => undefined);
        }
        await startActiveCore();
      } finally {
        coreMaintenanceBusy = false;
      }
    });
  });
  handleTrusted(IPC.coreValidate, () => mihomo.validate());
  handleTrusted(IPC.coreFlushFakeIp, () => mihomo.request('POST', '/cache/fakeip/flush'));
  handleTrusted(IPC.coreFlushDns, () => mihomo.request('POST', '/cache/dns/flush'));
  handleTrusted(IPC.coreUpdateGeo, () => mihomo.request('POST', '/configs/geo'));
  handleTrusted(IPC.coreCheckLatest, () => mihomo.checkLatest());
  handleTrusted(IPC.coreReadLogs, (_e, maxLines: number) =>
    mihomo.readRecentLogs(assertCoreReadLogs(maxLines)),
  );

  handleTrusted(IPC.coreUpdate, async (_e, tag: string) => {
    const safeTag = assertAppVersionTag(tag);
    if (coreMaintenanceBusy) throw new Error('Core maintenance already running.');
    const criticalGate = makeCriticalGate({
      title: 'Update core',
      en: `Download and activate Mihomo core ${safeTag}? The running core will be stopped and restarted.`,
      zh: `下载并激活 Mihomo 内核 ${safeTag}？运行中的内核将被停止并重启。`,
    });
    return criticalGate(IPC.coreUpdate, `${IPC.coreUpdate}:${safeTag}`, async () => {
      coreMaintenanceBusy = true;
    let stopped = false;
    let activated = false;
    try {
      await serviceCtl.runCoreMaintenance('Stage', resourcesPath, safeTag);
      await mihomo.stop();
      if (!isIsolatedHome && snapshot.mode === 'service') {
        await serviceCtl.stop().catch(() => undefined);
      }
      stopped = true;
      await serviceCtl.runCoreMaintenance('Activate', resourcesPath, safeTag);
      activated = true;
      await startActiveCore();
      const ver = await mihomo.waitReady(63, safeTag);
      snapshot.coreVersion = `Mihomo ${ver}`;
      broadcastSnapshot();
      return { version: ver };
    } catch (err) {
      if (stopped) {
        if (activated) {
          await mihomo.stop().catch(() => undefined);
          if (!isIsolatedHome && snapshot.mode === 'service') {
            await serviceCtl.stop().catch(() => undefined);
          }
          await serviceCtl.runCoreMaintenance('Rollback', resourcesPath).catch(() => undefined);
        }
        await startActiveCore().catch(() => undefined);
      }
      throw err;
    } finally {
      coreMaintenanceBusy = false;
    }
    });
  });

  handleTrusted(IPC.coreRollback, async () => {
    if (coreMaintenanceBusy) throw new Error('Core maintenance already running.');
    const prevBin = `${mihomo.coreBin}.previous`;
    if (!fs.existsSync(prevBin)) {
      throw new Error('No previous core is available.');
    }
    const criticalGate = makeCriticalGate({
      title: 'Rollback core',
      en: 'Roll the Mihomo core back to the previous binary? The running core will be stopped and restarted.',
      zh: '将 Mihomo 内核回滚到上一个版本？运行中的内核将被停止并重启。',
    });
    return criticalGate(IPC.coreRollback, IPC.coreRollback, async () => {
      coreMaintenanceBusy = true;
    try {
      const maintScript = path.join(resourcesPath, 'maintenance', 'maintenance.ps1');
      await mihomo.stop();
      if (!isIsolatedHome && snapshot.mode === 'service') {
        await serviceCtl.stop().catch(() => undefined);
      }
      if (process.platform === 'win32' && !isIsolatedHome && fs.existsSync(maintScript)) {
        await serviceCtl.runCoreMaintenance('Rollback', resourcesPath);
      } else {
        const displaced = `${mihomo.coreBin}.displaced`;
        if (fs.existsSync(displaced)) fs.unlinkSync(displaced);
        fs.renameSync(mihomo.coreBin, displaced);
        try {
          fs.renameSync(prevBin, mihomo.coreBin);
          fs.renameSync(displaced, prevBin);
        } catch (err) {
          if (fs.existsSync(displaced) && !fs.existsSync(mihomo.coreBin)) {
            fs.renameSync(displaced, mihomo.coreBin);
          }
          throw err;
        }
      }
      await startActiveCore();
      const ver = await mihomo.waitReady();
      snapshot.coreVersion = `Mihomo ${ver}`;
      broadcastSnapshot();
      return { version: ver };
    } finally {
      coreMaintenanceBusy = false;
    }
    });
  });

  function withProfileTimes(catalog: ProfileCatalog): ProfileCatalog {
    return { ...catalog, profileTimes: readProfileTimes(profilesPath, catalog.files) };
  }

  handleTrusted(IPC.getProfiles, () => withProfileTimes(readCatalog(profilesPath)));
  handleTrusted(IPC.profilesDownload, async (_e, url: string) => {
    const safeUrl = assertSubscriptionUrl(url);
    const s = readSettings(clashPath);
    let next;
    try {
      next = await downloadProfile(safeUrl, profilesPath, undefined, buildDownloadOptions());
      if (snapshot.lastAlert?.code === 'subscription') {
        snapshot.lastAlert = null;
        refreshTrayQuick();
        broadcastSnapshot();
      }
    } catch (err) {
      snapshot.lastAlert = {
        code: 'subscription',
        summary: snapshot.locale === 'zh-CN' ? '订阅下载失败' : 'Subscription download failed',
        detail: err instanceof Error ? err.message : String(err),
        timestamp: Date.now(),
      };
      refreshTrayQuick();
      broadcastSnapshot();
      throw err;
    }
    if (s.selectAfterUpdated && next.files.length > 0) {
      const newIdx = next.files.length - 1;
      if (next.index !== newIdx) {
        next.index = newIdx;
        writeCatalog(profilesPath, next);
      }
      await reapplyActiveProfile().catch(() => undefined);
      maybeBreakConnections('profile');
    }
    return withProfileTimes(next);
  });
  handleTrusted(IPC.profilesConvertDownload, async (_e, rawUrl: string, target = 'clash') => {
    const safeRawUrl = assertSubscriptionUrl(rawUrl, 'raw subscription URL');
    const safeTarget = assertConvertTarget(target);
    const cur = subconvCtl.status();
    const st = cur.running ? cur : await subconvCtl.start(app.getPath('userData'));
    if (!st.running || !st.url) {
      throw new Error('Local Subconverter is not available.');
    }
    const base = st.url.replace(/\/+$/, '');
    const convertUrl = `${base}/sub?target=${encodeURIComponent(safeTarget)}&url=${encodeURIComponent(safeRawUrl)}`;
    const s = readSettings(clashPath);
    const next = await downloadProfile(convertUrl, profilesPath, undefined, buildDownloadOptions());
    if (s.selectAfterUpdated && next.files.length > 0) {
      const newIdx = next.files.length - 1;
      if (next.index !== newIdx) {
        next.index = newIdx;
        writeCatalog(profilesPath, next);
      }
      await reapplyActiveProfile().catch(() => undefined);
      maybeBreakConnections('profile');
    }
    return withProfileTimes(next);
  });
  handleTrusted(IPC.profilesImportFile, async () => {
    if (!mainWindow) return null;
    const picked = await dialog.showOpenDialog(mainWindow, {
      properties: ['openFile'],
      filters: [{ name: 'YAML Profile', extensions: ['yml', 'yaml'] }],
    });
    if (picked.canceled || !picked.filePaths[0]) return null;
    return withProfileTimes(importLocalProfile(picked.filePaths[0], profilesPath));
  });
  handleTrusted(IPC.profilesImportPath, (_e, filePath: string) => {
    const safePath = assertImportPath(filePath);
    if (!path.isAbsolute(safePath)) {
      throw new Error('Invalid IPC argument: profile import path');
    }
    return elevatedGate(IPC.profilesImportPath, IPC.profilesImportPath, () =>
      withProfileTimes(importLocalProfile(safePath, profilesPath)),
    );
  });
  handleTrusted(IPC.profilesSelect, async (_e, index: number) => {
    index = assertProfileIndex(index);
    const catalog = readCatalog(profilesPath);
    if (index >= 0 && index < catalog.files.length) {
      const prevIndex = catalog.index;
      catalog.index = index;
      writeCatalog(profilesPath, catalog);
      try {
        await reapplyActiveProfile();
      } catch (err) {
        catalog.index = prevIndex;
        writeCatalog(profilesPath, catalog);
        throw err;
      }
      maybeBreakConnections('profile');
    }
    return withProfileTimes(catalog);
  });
  handleTrusted(IPC.profilesSaveSelected, (_e, groupName: string, proxyName: string) => {
    saveProfileSelected(
      profilesPath,
      assertString(groupName, 'group name', { max: 1024 }),
      assertString(proxyName, 'proxy name', { max: 1024 }),
    );
    refreshTrayQuick();
  });
  handleTrusted(IPC.profilesUpdate, async (_e, index: number) => {
    index = assertProfileIndex(index);
    const catalog = readCatalog(profilesPath);
    const target = catalog.files[index];
    if (!target?.url) throw new Error('Profile has no remote URL.');
    const s = readSettings(clashPath);
    const next = await downloadProfile(
      target.url,
      profilesPath,
      target.time,
      buildDownloadOptions(target.headers),
    );
    if (s.selectAfterUpdated && next.index !== index && index >= 0 && index < next.files.length) {
      next.index = index;
      writeCatalog(profilesPath, next);
      await reapplyActiveProfile().catch(() => undefined);
      maybeBreakConnections('profile');
    } else if (index === next.index) {
      await reapplyActiveProfile().catch(() => undefined);
    }
    return withProfileTimes(next);
  });
  handleTrusted(IPC.profilesUpdateAll, async () => {
    const catalog = readCatalog(profilesPath);
    for (let i = 0; i < catalog.files.length; i++) {
      const item = catalog.files[i];
      if (!item.url) continue;
      await downloadProfile(item.url, profilesPath, item.time, buildDownloadOptions(item.headers)).catch(
        () => undefined,
      );
    }
    const updated = readCatalog(profilesPath);
    if (updated.index >= 0) await reapplyActiveProfile().catch(() => undefined);
    return withProfileTimes(updated);
  });
  handleTrusted(
    IPC.profilesUpdateMeta,
    (
      _e,
      index: number,
      patch: { name?: string; url?: string; interval?: number; home?: string; headers?: string },
    ) =>
      withProfileTimes(
        updateProfileMeta(profilesPath, assertProfileIndex(index), assertProfileMetaPatch(patch)),
      ),
  );
  handleTrusted(IPC.profilesReorder, (_e, fromIndex: number, toIndex: number) =>
    withProfileTimes(
      reorderProfiles(
        profilesPath,
        assertProfileIndex(fromIndex, 'from index'),
        assertProfileIndex(toIndex, 'to index'),
      ),
    ),
  );
  handleTrusted(IPC.profilesDelete, (_e, index: number) =>
    elevatedGate(IPC.profilesDelete, IPC.profilesDelete, () =>
      withProfileTimes(deleteProfile(assertProfileIndex(index), profilesPath)),
    ),
  );
  handleTrusted(IPC.profilesDuplicate, (_e, index: number) =>
    withProfileTimes(duplicateProfile(assertProfileIndex(index), profilesPath)),
  );
  handleTrusted(IPC.profilesRead, (_e, time: string) =>
    readProfileContent(assertProfileFilename(time), profilesPath),
  );
  handleTrusted(IPC.profilesWrite, async (_e, time: string, content: string) => {
    return elevatedGate(IPC.profilesWrite, IPC.profilesWrite, async () => {
    const safeName = assertProfileFilename(time);
    const safeContent = assertProfileContent(content);
    let previous: string | undefined;
    try {
      previous = readProfileContent(safeName, profilesPath);
    } catch {
      previous = undefined;
    }
    writeProfileContent(safeName, safeContent, profilesPath);
    const catalog = readCatalog(profilesPath);
    if (catalog.index >= 0 && catalog.files[catalog.index]?.time === safeName) {
      try {
        await reapplyActiveProfile();
      } catch (err) {
        if (previous !== undefined) {
          try {
            writeProfileContent(safeName, previous, profilesPath);
          } catch {
            // ignore rollback failure
          }
        }
        throw err;
      }
    }
    });
  });
  handleTrusted(IPC.profilesOpenExternal, async (_e, time: string) => {
    const safeName = assertProfileFilename(time);
    const target = path.join(profilesPath, safeName);
    if (fs.existsSync(target)) {
      await shell.openPath(target);
    }
  });
  handleTrusted(IPC.profilesShowInFolder, (_e, time: string) => {
    const safeName = assertProfileFilename(time);
    const target = path.join(profilesPath, safeName);
    if (fs.existsSync(target)) {
      shell.showItemInFolder(target);
    } else {
      void shell.openPath(profilesPath);
    }
  });
  handleTrusted(IPC.profilesLinkLegacy, () => {
    if (isIsolatedHome) {
      const legacyDir = path.join(os.homedir(), '.config', 'clash', 'profiles');
      if (!fs.existsSync(legacyDir)) {
        throw new Error(`Legacy CFW profiles folder not found: ${legacyDir}`);
      }
      if (path.resolve(profilesPath).toLowerCase() !== path.resolve(legacyDir).toLowerCase()) {
        const st = fs.existsSync(profilesPath) ? fs.lstatSync(profilesPath) : null;
        if (!st || !st.isSymbolicLink()) {
          const backupDir = `${profilesPath}-backup-${Date.now()}`;
          if (st) fs.renameSync(profilesPath, backupDir);
          try {
            fs.symlinkSync(legacyDir, profilesPath, process.platform === 'win32' ? 'junction' : 'dir');
          } catch (err) {
            if (!fs.existsSync(profilesPath) && fs.existsSync(backupDir)) {
              fs.renameSync(backupDir, profilesPath);
            }
            throw err;
          }
        }
      }
      return { linked: true, target: legacyDir };
    }
    const target = ensureMihomoProfilesAlias(clashPath, profilesPath);
    return { linked: true, target };
  });
  handleTrusted(IPC.profilesExport, async (_e, time: string) => {
    if (!mainWindow) return null;
    const safeName = assertProfileFilename(time);
    const src = path.join(profilesPath, safeName);
    if (!fs.existsSync(src)) throw new Error('Profile file not found.');
    const picked = await dialog.showSaveDialog(mainWindow, {
      defaultPath: safeName,
      filters: [{ name: 'YAML Profile', extensions: ['yml', 'yaml'] }],
    });
    if (picked.canceled || !picked.filePath) return null;
    fs.copyFileSync(src, picked.filePath);
    return picked.filePath;
  });

  handleTrusted(IPC.serviceAction, async (_e, action: ServiceAction) => {
    action = assertServiceAction(action);
    const runServiceAction = async (): Promise<void> => {
    if (action === 'start') {
      await serviceCtl.start();
    } else if (action === 'stop') {
      await serviceCtl.stop();
    } else if (action === 'install' || action === 'reinstall') {
      await mihomo.stop();
      try {
        await serviceCtl.runMaintenance(action, resourcesPath, clashPath, coreBin);
      } finally {
        try {
          await startActiveCore();
        } catch (err) {
          appendAppLog(`SERVICE_FALLBACK_LOCAL: ${err}`);
        }
      }
    } else if (action === 'uninstall') {
      await serviceCtl.runMaintenance('uninstall', resourcesPath, clashPath, coreBin);
      await startActiveCore();
    }
    let nextState: ServiceState;
    try {
      nextState = await serviceCtl.queryState();
    } catch (err) {
      appendAppLog(`SERVICE_STATE_PROBE_ERR: ${err}`);
      if (!isServiceMissingError(err)) {
        serviceStateGeneration++;
        snapshot.serviceState = 'probe_failed';
        broadcastSnapshot();
        return;
      }
      nextState = 'not_installed';
    }
    serviceStateGeneration++;
    snapshot.serviceState = nextState;
    snapshot.mode = nextState === 'running' ? 'service' : 'local';
    snapshot.serviceNeedUpdate = await serviceCtl.needsUpdate(clashPath, resourcesPath, coreBin);
    broadcastSnapshot();
    };
    if (action === 'install' || action === 'reinstall' || action === 'uninstall') {
      const criticalGate = makeCriticalGate({
        title: 'Service mode change',
        en:
          action === 'uninstall'
            ? 'Uninstall the Mihomo Windows service? The core will be restarted in local mode.'
            : `${action === 'reinstall' ? 'Reinstall' : 'Install'} the Mihomo Windows service? This requires administrator elevation and restarts the core.`,
        zh:
          action === 'uninstall'
            ? '卸载 Mihomo Windows 服务？内核将以本地模式重启。'
            : `${action === 'reinstall' ? '重装' : '安装'} Mihomo Windows 服务？需要管理员提权并重启内核。`,
      });
      return criticalGate(IPC.serviceAction, `${IPC.serviceAction}:${action}`, runServiceAction);
    }
    return elevatedGate(IPC.serviceAction, `${IPC.serviceAction}:${action}`, runServiceAction);
  });

  handleTrusted(IPC.tapAction, (_e, action: 'install' | 'remove', config: TapConfig = {}) => {
    const safe = assertTapActionArgs(action, config);
    const runTap = () => runTapScript(safe.action, safe.config, edition, resourcesPath);
    if (safe.action === 'install') {
      const criticalGate = makeCriticalGate({
        title: 'Install TAP adapter',
        en: 'Install the TAP virtual network adapter? This requires administrator elevation.',
        zh: '安装 TAP 虚拟网卡？需要管理员提权。',
      });
      return criticalGate(IPC.tapAction, `${IPC.tapAction}:install`, runTap);
    }
    return elevatedGate(IPC.tapAction, `${IPC.tapAction}:remove`, runTap);
  });

  handleTrusted(IPC.getTrayStatus, () => tray.getStatus());
  handleTrusted(IPC.getLanIps, () => getLanIps());
  handleTrusted(IPC.firewallStatus, () =>
    runFirewallScript('FirewallStatus', edition, resourcesPath).catch(() => false),
  );
  handleTrusted(IPC.firewallToggle, (_e, enable: boolean) =>
    elevatedGate(IPC.firewallToggle, IPC.firewallToggle, () =>
      runFirewallScript(
        assertFirewallEnable(enable) ? 'FirewallAdd' : 'FirewallRemove',
        edition,
        resourcesPath,
      ),
    ),
  );

  handleTrusted(IPC.backupExport, async (_e, options?: string | BackupExportOptions) => ({
    path: await exportBackup(clashPath, profilesPath, assertBackupExportOptions(options)),
  }));
  handleTrusted(IPC.backupImport, async (_e, options?: string | BackupImportOptions) => {
    return elevatedGate(IPC.backupImport, IPC.backupImport, async () => {
    const safeOptions = assertBackupImportOptions(options);
    if (!mainWindow) return null;
    const picked = await dialog.showOpenDialog(mainWindow, {
      properties: ['openFile'],
      filters: [{ name: 'CFW Backup', extensions: ['zip', 'age'] }],
    });
    if (picked.canceled || !picked.filePaths[0]) return null;
    const res = await importBackup(picked.filePaths[0], clashPath, profilesPath, safeOptions);
    await mihomo.stop();
    if (!isIsolatedHome && snapshot.mode === 'service') {
      await serviceCtl.stop().catch(() => undefined);
    }
    await startActiveCore().catch(() => undefined);
    applySettingsToSnapshot();
    syncTrayVisibility(Boolean(readSettings(clashPath).hideTrayIcon));
    registerHotkeys();
    refreshTrayQuick();
    broadcastSnapshot();
    return res;
    });
  });

  handleTrusted(IPC.subconverterStatus, () => subconvCtl.status());
  handleTrusted(IPC.subconverterStart, () => subconvCtl.start(app.getPath('userData')));
  handleTrusted(IPC.subconverterStop, () => subconvCtl.stop());

  handleTrusted(IPC.dismissAlert, () => {
    snapshot.lastAlert = null;
    refreshTrayQuick();
    broadcastSnapshot();
  });
  handleTrusted(IPC.exportDiagnostics, async () => {
    const scrub = (text: string): string =>
      text
        .replace(/(https?:\/\/)[^/@\s]+@/g, '$1[REDACTED]@')
        .replace(/(https?:\/\/[^\s?#]+)\?[^\s#]*/g, '$1?[REDACTED]')
        .replace(/\b(secret|token|password|license_key|authorization)=([^&\s;"']+)/gi, '$1=[REDACTED]');
    const safeSettings: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(readSettings(clashPath))) {
      const lk = k.toLowerCase();
      if (lk.includes('secret') || lk.includes('token') || lk.includes('password') || lk.includes('auth')) {
        safeSettings[k] = '[REDACTED]';
      } else if (typeof v === 'string') {
        safeSettings[k] = scrub(v);
      } else {
        safeSettings[k] = v;
      }
    }
    const readTail = (name: string): string[] => {
      try {
        const p = path.join(clashPath, 'logs', name);
        return fs.readFileSync(p, 'utf8').split(/\r?\n/).filter(Boolean).slice(-200).map(scrub);
      } catch {
        return [];
      }
    };
    const ts = new Date().toISOString().replace(/[:.]/g, '-');
    const logsDir = path.join(clashPath, 'logs');
    fs.mkdirSync(logsDir, { recursive: true });
    const outPath = path.join(logsDir, `diagnostics-${ts}.txt`);
    const report = [
      `ModernSparkle ${snapshot.edition} Diagnostics`,
      `Generated: ${new Date().toISOString()}`,
      `App Version: ${snapshot.version}`,
      `Core Version: ${snapshot.coreVersion}`,
      `Connected: ${snapshot.connected}`,
      `Mode: ${snapshot.mode} | ProxyMode: ${snapshot.proxyMode}`,
      `ServiceState: ${snapshot.serviceState}`,
      `SystemProxy: ${snapshot.systemProxy} | TUN: ${snapshot.tunEnable}`,
      `Active Alert: ${snapshot.lastAlert ? `${snapshot.lastAlert.code}: ${scrub(snapshot.lastAlert.summary)}` : 'none'}`,
      '',
      '--- Settings (redacted) ---',
      JSON.stringify(safeSettings, null, 2),
      '',
      '--- mihomo.log (tail) ---',
      ...readTail('mihomo.log'),
      '',
      '--- app.log (tail) ---',
      ...readTail('app.log'),
    ].join('\n');
    fs.writeFileSync(outPath, report, 'utf8');
    try {
      shell.showItemInFolder(outPath);
    } catch {
      // ignore shell open failures in headless/isolated runs
    }
    return { path: outPath };
  });
  handleTrusted(IPC.openPath, async (_e, target: 'home' | 'logs') => {
    const safeTarget = assertOpenPathTarget(target);
    const dir = safeTarget === 'logs' ? path.join(clashPath, 'logs') : clashPath;
    fs.mkdirSync(dir, { recursive: true });
    await shell.openPath(dir);
  });
  handleTrusted(IPC.openExternal, async (_e, url: string) => {
    await elevatedGate(IPC.openExternal, IPC.openExternal, async () => {
      await shell.openExternal(assertExternalUrl(url));
    });
  });
  handleTrusted(
    IPC.openTerminal,
    (_e, options?: { terminal?: TerminalKind; admin?: boolean }) =>
      elevatedGate(IPC.openTerminal, IPC.openTerminal, () =>
        openTerminalWithProxy(
          snapshot.port,
          assertTerminalOptions(options) ?? {},
          edition,
          resourcesPath,
        ),
      ),
  );
  handleTrusted(IPC.openLoopback, () =>
    elevatedGate(IPC.openLoopback, IPC.openLoopback, () => {
      launchUwpLoopback(resourcesPath);
    }),
  );

  handleTrusted(IPC.windowControl, (_e, action: WindowAction) => {
    const safeAction = assertWindowAction(action);
    if (!mainWindow || mainWindow.isDestroyed()) return;
    if (safeAction === 'minimize') mainWindow.minimize();
    else if (safeAction === 'maximize') {
      if (mainWindow.isMaximized()) mainWindow.unmaximize();
      else mainWindow.maximize();
    } else if (safeAction === 'close') {
      mainWindow.close();
    } else if (safeAction === 'pin') {
      mainWindow.setAlwaysOnTop(!mainWindow.isAlwaysOnTop());
    }
  });
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  pendingProtocolUrl = extractProtocolInstallUrl(process.argv);
  app.on('second-instance', (_ev, argv) => {
    const url = extractProtocolInstallUrl(Array.isArray(argv) ? (argv as string[]) : []);
    if (url) {
      dispatchProtocolUrl(url);
    } else {
      showOrCreateWindow();
    }
  });
  nativeTheme.on('updated', () => {
    if (snapshot.themeMode === 'system') {
      snapshot.dark = nativeTheme.shouldUseDarkColors;
      broadcastSnapshot();
    }
  });
  void app.whenReady().then(async () => {
    registerIpc();
    createWindow();
    registerHotkeys();
    startAutoUpdateLoop();
    syncTrayVisibility(Boolean(savedSettings.hideTrayIcon));
    if (hasFlag('--ipc-selftest')) {
      // Test-only hook for tools/probe-ipc-hardening.ps1: opens a hidden
      // second window that carries the same preload but loads about:blank
      // (foreign origin). Any IPC from it must be rejected by the trust
      // check and logged as IPC_REJECTED in logs/app.log. Never enabled in
      // normal operation.
      const foreign = new BrowserWindow({
        show: false,
        webPreferences: {
          preload: path.join(__dirname, '../preload/index.cjs'),
          contextIsolation: true,
          nodeIntegration: false,
          sandbox: true,
        },
      });
      void foreign.loadURL('about:blank');
    }
    if (!isIsolatedHome) {
      try {
        ensureMihomoProfilesAlias(clashPath, profilesPath);
      } catch (e) {
        appendAppLog(`PROFILES_ALIAS_WARN: ${e}`);
      }
    }
    await startActiveCore();
  });
  powerMonitor.on('shutdown', () => {
    void shutdownRuntime().catch((err) => appendAppLog(`SHUTDOWN_CLEANUP_ERR: ${err}`));
  });
  app.on('before-quit', (event: unknown) => {
    isQuitting = true;
    if (quitAfterCleanup) return;
    (event as { preventDefault(): void }).preventDefault();
    if (quitCleanupStarted) return;
    quitCleanupStarted = true;
    void runExitCleanup().finally(() => {
      quitAfterCleanup = true;
      app.quit();
    });
  });
  app.on('window-all-closed', () => {
    if (!snapshot.closeToTray && process.platform !== 'darwin') {
      app.quit();
    }
  });
}
