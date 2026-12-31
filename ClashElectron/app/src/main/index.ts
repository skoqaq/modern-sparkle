import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  app,
  BrowserWindow,
  dialog,
  globalShortcut,
  ipcMain,
  Menu,
  type MenuItemConstructorOptions,
  nativeTheme,
  type Session,
  shell,
  type WebContents,
} from 'electron';
import { IPC, type ServiceAction, type WindowAction } from '@shared/ipc';
import type {
  AppEdition,
  Locale,
  ProxyMode,
  ProxyType,
  RuntimeSnapshot,
  SettingsMap,
  ThemeMode,
} from '@shared/types';
import { exportBackup, importBackup } from './backup';
import { MihomoController, resolveMihomoBinary } from './mihomo';
import { PacServer } from './pac';
import {
  deleteProfile,
  downloadProfile,
  duplicateProfile,
  importLocalProfile,
  readCatalog,
  readProfileContent,
  readSettings,
  reorderProfiles,
  updateProfileMeta,
  writeCatalog,
  writeProfileContent,
  writeSettings,
} from './profiles';
import { ServiceController } from './service';
import { SubconverterController } from './subconverter';
import {
  applySystemProxy,
  getLanIps,
  launchUwpLoopback,
  openTerminalWithProxy,
} from './sysproxy';
import { AppTray } from './tray';

function parseArg(flag: string): string | undefined {
  const idx = process.argv.indexOf(flag);
  if (idx >= 0 && process.argv[idx + 1]) return process.argv[idx + 1];
  const prefix = `${flag}=`;
  const hit = process.argv.find((a) => a.startsWith(prefix));
  return hit ? hit.slice(prefix.length) : undefined;
}

const editionArg = parseArg('--edition') || process.env.CFW_EDITION;
const edition: AppEdition = editionArg === 'Classic' ? 'Classic' : 'MIUIX';
const clashPath = path.resolve(
  parseArg('--home') || process.env.CFW_CLASH_HOME || path.join(os.homedir(), '.config', 'clash'),
);
const profilesPath = path.join(clashPath, 'profiles');

function appendAppLog(msg: string): void {
  try {
    const dir = path.join(clashPath, 'logs');
    fs.mkdirSync(dir, { recursive: true });
    fs.appendFileSync(
      path.join(dir, 'app.log'),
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

const savedSettings = readSettings(clashPath);
let mainWindow: BrowserWindow | null = null;
let isQuitting = false;
const startedAt = Date.now();
const subconvCtl = new SubconverterController();
let autoUpdateTimer: ReturnType<typeof setInterval> | null = null;
const lastAutoUpdated = new Map<string, number>();

function resolveThemeMode(raw: unknown): ThemeMode {
  if (raw === 'dark' || raw === 'light' || raw === 'system') return raw;
  return 'light';
}

function resolveIsDark(mode: ThemeMode): boolean {
  if (mode === 'system') return nativeTheme.shouldUseDarkColors;
  return mode === 'dark';
}

const initialThemeMode = resolveThemeMode(savedSettings.theme);

const snapshot: RuntimeSnapshot = {
  edition,
  locale: savedSettings.language === 'en' ? 'en' : 'zh-CN',
  version: app.getVersion(),
  coreVersion: 'Mihomo',
  connected: false,
  mode: 'local',
  proxyMode:
    savedSettings.mode === 'global' || savedSettings.mode === 'direct'
      ? savedSettings.mode
      : 'rule',
  proxyType: savedSettings.proxyType === 'pac' ? 'pac' : 'http',
  serviceState: 'not_installed',
  serviceNeedUpdate: false,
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

const pacServer = new PacServer(() => {
  const s = readSettings(clashPath);
  return {
    port: snapshot.port,
    bypass: typeof s.bypass === 'string' ? s.bypass : undefined,
    pacScript: typeof s.pacScript === 'string' ? s.pacScript : undefined,
  };
});

async function syncSystemProxy(enable: boolean): Promise<void> {
  const s = readSettings(clashPath);
  const bypass = typeof s.bypass === 'string' ? s.bypass : undefined;
  const specifyProtocol = Boolean(s.specifyProtocol);
  let pacUrl = '';
  if (enable && snapshot.proxyType === 'pac') {
    pacUrl = await pacServer.start();
  }
  await applySystemProxy(enable, snapshot.port, bypass, snapshot.proxyType, pacUrl, specifyProtocol);
}

function maybeBreakConnections(kind: 'profile' | 'mode'): void {
  const s = readSettings(clashPath);
  const enabled =
    kind === 'profile' ? Boolean(s.breakOnProfileChange) : Boolean(s.breakOnModeChange);
  if (enabled) {
    void mihomo.request('DELETE', '/connections').catch(() => undefined);
  }
}

const trayIconCandidates = [
  path.resolve(__dirname, '..', '..', 'assets', 'app.ico'),
  path.resolve(__dirname, '..', '..', '..', 'app.ico'),
];

function syncTrayVisibility(hide: boolean): void {
  if (hide) {
    tray.dispose();
  } else if (!tray.getStatus().created) {
    tray.init(trayIconCandidates, snapshot.locale, snapshot.proxyMode, snapshot.systemProxy);
  }
}

function broadcastSnapshot(): void {
  snapshot.uptimeSeconds = Math.floor((Date.now() - startedAt) / 1000);
  if (mainWindow && !mainWindow.isDestroyed()) {
    mainWindow.setBackgroundColor(snapshot.dark ? '#000000' : '#f7f7f7');
    mainWindow.webContents.send(IPC.snapshotChanged, { ...snapshot });
  }
}

const serviceCtl = new ServiceController(edition, (nextState) => {
  snapshot.serviceState = nextState;
  snapshot.mode = nextState === 'running' ? 'service' : 'local';
  broadcastSnapshot();
});

const resourcesPath = (process as NodeJS.Process & { resourcesPath?: string }).resourcesPath || '';
const coreBin = resolveMihomoBinary(resourcesPath);
const mihomo = new MihomoController(clashPath, coreBin, serviceCtl);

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

const tray = new AppTray({
  onToggleWindow: toggleWindow,
  onMode: (mode: ProxyMode) => {
    snapshot.proxyMode = mode;
    writeSettings(clashPath, { mode });
    void mihomo.request('PATCH', '/configs', { mode }).catch(() => undefined);
    maybeBreakConnections('mode');
    tray.refresh(snapshot.locale, snapshot.proxyMode, snapshot.systemProxy);
    broadcastSnapshot();
  },
  onToggleProxy: () => {
    snapshot.systemProxy = !snapshot.systemProxy;
    writeSettings(clashPath, { systemProxy: snapshot.systemProxy });
    void syncSystemProxy(snapshot.systemProxy).catch((e) => appendAppLog(`SYSPROXY: ${e}`));
    tray.refresh(snapshot.locale, snapshot.proxyMode, snapshot.systemProxy);
    broadcastSnapshot();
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
    snapshot.systemProxy = !snapshot.systemProxy;
    writeSettings(clashPath, { systemProxy: snapshot.systemProxy });
    void syncSystemProxy(snapshot.systemProxy).catch(() => undefined);
    tray.refresh(snapshot.locale, snapshot.proxyMode, snapshot.systemProxy);
    broadcastSnapshot();
  });
  bind(hk.toggleTun, () => {
    snapshot.tunEnable = !snapshot.tunEnable;
    writeSettings(clashPath, { tunEnable: snapshot.tunEnable });
    void mihomo.request('PATCH', '/configs', { tun: { enable: snapshot.tunEnable } }).catch(() => undefined);
    broadcastSnapshot();
  });
  bind(hk.toggleMixin, () => {
    snapshot.mixinEnable = !snapshot.mixinEnable;
    writeSettings(clashPath, { mixinEnable: snapshot.mixinEnable });
    void reapplyActiveProfile().catch(() => undefined);
    broadcastSnapshot();
  });
  bind(hk.modeRule, () => {
    snapshot.proxyMode = 'rule';
    writeSettings(clashPath, { mode: 'rule' });
    void mihomo.request('PATCH', '/configs', { mode: 'rule' }).catch(() => undefined);
    maybeBreakConnections('mode');
    broadcastSnapshot();
  });
  bind(hk.modeGlobal, () => {
    snapshot.proxyMode = 'global';
    writeSettings(clashPath, { mode: 'global' });
    void mihomo.request('PATCH', '/configs', { mode: 'global' }).catch(() => undefined);
    maybeBreakConnections('mode');
    broadcastSnapshot();
  });
  bind(hk.modeDirect, () => {
    snapshot.proxyMode = 'direct';
    writeSettings(clashPath, { mode: 'direct' });
    void mihomo.request('PATCH', '/configs', { mode: 'direct' }).catch(() => undefined);
    maybeBreakConnections('mode');
    broadcastSnapshot();
  });
  bind(hk.modeScript, () => {
    appendAppLog('HOTKEY modeScript: Mihomo core does not support legacy script mode.');
  });
  bind(hk.runTrayScript, () => {
    appendAppLog('HOTKEY runTrayScript triggered.');
  });
}

function startAutoUpdateLoop(): void {
  if (autoUpdateTimer) clearInterval(autoUpdateTimer);
  autoUpdateTimer = setInterval(async () => {
    const catalog = readCatalog(profilesPath);
    const settings = readSettings(clashPath);
    const parsers = typeof settings.parsers === 'string' ? settings.parsers : undefined;
    const profileHeaders =
      typeof settings.profileHeaders === 'string' ? settings.profileHeaders : undefined;
    const now = Date.now();
    for (let i = 0; i < catalog.files.length; i++) {
      const f = catalog.files[i];
      if (!f.url || !f.interval || f.interval <= 0) continue;
      const last = lastAutoUpdated.get(f.time) ?? startedAt;
      if (now - last >= f.interval * 3600 * 1000) {
        lastAutoUpdated.set(f.time, now);
        await downloadProfile(f.url, profilesPath, i, parsers, profileHeaders).catch((e) =>
          appendAppLog(`AUTO_UPDATE_ERR (${f.name}): ${e}`),
        );
      }
    }
  }, 15 * 60 * 1000);
}

async function startActiveCore(): Promise<void> {
  const catalog = readCatalog(profilesPath);
  const activeProfile =
    catalog.index >= 0 && catalog.files[catalog.index]
      ? path.join(profilesPath, catalog.files[catalog.index].time)
      : null;
  const settings = readSettings(clashPath);
  if (snapshot.randomPort) {
    const rPort = 10000 + Math.floor(Math.random() * 45000);
    snapshot.port = rPort;
    settings['mixed-port'] = rPort;
  }
  const overrideControllerPort = settings.randomControllerPort
    ? 10000 + Math.floor(Math.random() * 50000)
    : undefined;
  mihomo.renderRuntimeConfig(activeProfile, settings, { overrideControllerPort });
  const state = await serviceCtl.queryState().catch(() => 'not_installed' as const);
  try {
    await mihomo.start(state !== 'not_installed' && state !== 'stopped');
    const ver = await mihomo.request<{ version?: string }>('GET', '/version');
    snapshot.connected = true;
    snapshot.coreVersion = ver?.version ? `Mihomo ${ver.version}` : 'Mihomo';
  } catch (e) {
    snapshot.connected = false;
    appendAppLog(`CORE_START_ERR: ${e}`);
  }
  broadcastSnapshot();
}

async function reapplyActiveProfile(): Promise<void> {
  const catalog = readCatalog(profilesPath);
  const activeProfile =
    catalog.index >= 0 && catalog.files[catalog.index]
      ? path.join(profilesPath, catalog.files[catalog.index].time)
      : null;
  const settings = readSettings(clashPath);
  await mihomo.applyProfile(activeProfile, settings);
  snapshot.connected = true;
  broadcastSnapshot();
}

const rendererIndexPath = path.resolve(__dirname, '../renderer/index.html');
const configuredSessions = new WeakSet<Session>();
const CLIPBOARD_PERMISSIONS = new Set(['clipboard-read', 'clipboard-sanitized-write']);

function isAppWebContents(wc: WebContents | null | undefined): boolean {
  const url = wc?.mainFrame?.url;
  if (!url) return false;
  if (url.startsWith('file:')) {
    try {
      const resolved = path.resolve(fileURLToPath(url));
      return process.platform === 'win32'
        ? resolved.toLowerCase() === rendererIndexPath.toLowerCase()
        : resolved === rendererIndexPath;
    } catch {
      return false;
    }
  }
  if (process.env.VITE_DEV_SERVER_URL) {
    return url.startsWith('http://127.0.0.1:') || url.startsWith('http://localhost:');
  }
  return false;
}

function createWindow(forceShow = false): void {
  mainWindow = new BrowserWindow({
    width: 980,
    height: 680,
    minWidth: 850,
    minHeight: 603,
    frame: false,
    show: false,
    backgroundColor: snapshot.dark ? '#000000' : '#f7f7f7',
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
    ses.setPermissionCheckHandler((webContents, permission) => (
      CLIPBOARD_PERMISSIONS.has(permission) && isAppWebContents(webContents)
    ));
    ses.setPermissionRequestHandler((webContents, permission, callback) => {
      callback(CLIPBOARD_PERMISSIONS.has(permission) && isAppWebContents(webContents));
    });
  }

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
  });
  void mainWindow.loadFile(path.join(__dirname, '../renderer/index.html'));
}

function registerIpc(): void {
  ipcMain.handle(IPC.getSnapshot, async () => {
    await serviceCtl.queryState().catch(() => 'not_installed');
    snapshot.serviceNeedUpdate = serviceCtl.needsUpdate(clashPath, resourcesPath, coreBin);
    snapshot.uptimeSeconds = Math.floor((Date.now() - startedAt) / 1000);
    return { ...snapshot };
  });

  ipcMain.handle(IPC.setLocale, (_e, locale: Locale) => {
    snapshot.locale = locale;
    writeSettings(clashPath, { language: locale });
    tray.refresh(snapshot.locale, snapshot.proxyMode, snapshot.systemProxy);
    broadcastSnapshot();
  });

  ipcMain.handle(IPC.setSetting, async (_e, key: string, value: unknown) => {
    if (key === 'allowLan') {
      snapshot.allowLan = Boolean(value);
      writeSettings(clashPath, { 'allow-lan': snapshot.allowLan });
      await mihomo
        .request('PATCH', '/configs', { 'allow-lan': snapshot.allowLan })
        .catch(() => undefined);
    } else if (key === 'ipv6') {
      snapshot.ipv6 = Boolean(value);
      writeSettings(clashPath, { ipv6: snapshot.ipv6 });
      await mihomo.request('PATCH', '/configs', { ipv6: snapshot.ipv6 }).catch(() => undefined);
    } else if (key === 'systemProxy') {
      snapshot.systemProxy = Boolean(value);
      writeSettings(clashPath, { systemProxy: snapshot.systemProxy });
      await syncSystemProxy(snapshot.systemProxy);
    } else if (key === 'proxyType' && (value === 'http' || value === 'pac')) {
      snapshot.proxyType = value as ProxyType;
      writeSettings(clashPath, { proxyType: snapshot.proxyType });
      if (snapshot.systemProxy) await syncSystemProxy(true);
    } else if (key === 'randomPort') {
      snapshot.randomPort = Boolean(value);
      writeSettings(clashPath, { randomPort: snapshot.randomPort });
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
      snapshot.tunEnable = Boolean(value);
      writeSettings(clashPath, { tunEnable: snapshot.tunEnable });
      await mihomo
        .request('PATCH', '/configs', { tun: { enable: snapshot.tunEnable } })
        .catch(() => undefined);
    } else if (key === 'mixinEnable') {
      snapshot.mixinEnable = Boolean(value);
      writeSettings(clashPath, { mixinEnable: snapshot.mixinEnable });
      await reapplyActiveProfile().catch(() => undefined);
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
      snapshot.port = value;
      writeSettings(clashPath, { 'mixed-port': value });
      await mihomo
        .request('PATCH', '/configs', { 'mixed-port': value })
        .catch(() => undefined);
      if (snapshot.systemProxy) await syncSystemProxy(true).catch(() => undefined);
    } else if (key === 'logLevel' && typeof value === 'string') {
      snapshot.logLevel = value;
      writeSettings(clashPath, { 'log-level': value });
      await mihomo
        .request('PATCH', '/configs', { 'log-level': value })
        .catch(() => undefined);
    } else if (key === 'mode' && (value === 'rule' || value === 'global' || value === 'direct')) {
      snapshot.proxyMode = value;
      writeSettings(clashPath, { mode: value });
      await mihomo.request('PATCH', '/configs', { mode: value }).catch(() => undefined);
      maybeBreakConnections('mode');
    } else if (key === 'hideTrayIcon') {
      const hide = Boolean(value);
      writeSettings(clashPath, { hideTrayIcon: hide });
      syncTrayVisibility(hide);
    }
    tray.refresh(snapshot.locale, snapshot.proxyMode, snapshot.systemProxy);
    broadcastSnapshot();
  });

  ipcMain.handle(IPC.settingsRead, () => readSettings(clashPath));
  ipcMain.handle(IPC.settingsReset, () => {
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
      hideTrayIcon: false,
      bypass: '',
      pacScript: '',
      customCSS: '',
      customFont: '',
      mixin: '',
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
    snapshot.tunEnable = false;
    snapshot.mixinEnable = false;
    snapshot.autoLaunch = false;
    snapshot.closeToTray = true;
    snapshot.silentStart = false;
    snapshot.lightweightMode = false;
    snapshot.randomPort = false;
    syncTrayVisibility(false);
    registerHotkeys();
    broadcastSnapshot();
    return next;
  });
  ipcMain.handle(IPC.appQuit, (_e, force = false) => {
    isQuitting = true;
    if (autoUpdateTimer) clearInterval(autoUpdateTimer);
    globalShortcut.unregisterAll();
    pacServer.stop();
    tray.dispose();
    subconvCtl.stop();
    void mihomo.stop().finally(() => {
      if (force) process.exit(0);
      else app.quit();
    });
  });
  ipcMain.handle(IPC.settingsPatch, async (_e, patch: SettingsMap) => {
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
    if (patch.hotkeys !== undefined) registerHotkeys();
    if (
      patch.mixin !== undefined ||
      patch.mixinEnable !== undefined ||
      patch.interfaceName !== undefined ||
      patch.staticHost !== undefined
    ) {
      await reapplyActiveProfile().catch(() => undefined);
    }
    if (patch.tun !== undefined && snapshot.tunEnable) {
      await mihomo.request('PATCH', '/configs', { tun: patch.tun }).catch(() => undefined);
    }
    broadcastSnapshot();
    return next;
  });

  ipcMain.handle(IPC.getControllerInfo, () => mihomo.info);
  ipcMain.handle(
    IPC.controllerUpdate,
    async (_e, patch: { host: string; port: number; secret: string }) => {
      const cfgPath = path.join(clashPath, 'config.yaml');
      const host = patch.host.trim() || '127.0.0.1';
      const port = Number(patch.port);
      if (!Number.isInteger(port) || port < 1 || port > 65535) {
        throw new Error('Invalid controller port.');
      }
      writeSettings(clashPath, {
        'external-controller': `${host}:${port}`,
        secret: patch.secret ?? '',
      });
      if (fs.existsSync(cfgPath)) {
        const cur = fs.readFileSync(cfgPath, 'utf8');
        const next = cur
          .replace(/^external-controller:.*$/m, `external-controller: ${host}:${port}`)
          .replace(/^secret:.*$/m, `secret: ${JSON.stringify(patch.secret ?? '')}`);
        fs.writeFileSync(cfgPath, next, 'utf8');
      }
      await mihomo.stop();
      await startActiveCore();
      return mihomo.info;
    },
  );

  ipcMain.handle(
    IPC.mihomoRequest,
    (_e, method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE', endpoint: string, body?: unknown) =>
      mihomo.request(method, endpoint, body),
  );

  ipcMain.handle(IPC.coreRestart, async () => {
    await mihomo.stop();
    await startActiveCore();
  });
  ipcMain.handle(IPC.coreValidate, () => mihomo.validate());
  ipcMain.handle(IPC.coreFlushFakeIp, () => mihomo.request('POST', '/cache/fakeip/flush'));
  ipcMain.handle(IPC.coreFlushDns, () => mihomo.request('POST', '/cache/dns/flush'));
  ipcMain.handle(IPC.coreUpdateGeo, () => mihomo.request('POST', '/configs/geo'));
  ipcMain.handle(IPC.coreCheckLatest, () => mihomo.checkLatest());

  ipcMain.handle(IPC.getProfiles, () => readCatalog(profilesPath));
  ipcMain.handle(IPC.profilesDownload, async (_e, url: string) => {
    const s = readSettings(clashPath);
    const parsers = typeof s.parsers === 'string' ? s.parsers : undefined;
    const profileHeaders = typeof s.profileHeaders === 'string' ? s.profileHeaders : undefined;
    const next = await downloadProfile(url, profilesPath, undefined, parsers, profileHeaders);
    if (s.selectAfterUpdated && next.files.length > 0) {
      const newIdx = next.files.length - 1;
      if (next.index !== newIdx) {
        next.index = newIdx;
        writeCatalog(profilesPath, next);
      }
      await reapplyActiveProfile().catch(() => undefined);
      maybeBreakConnections('profile');
    }
    return next;
  });
  ipcMain.handle(IPC.profilesConvertDownload, async (_e, rawUrl: string, target = 'clash') => {
    const cur = subconvCtl.status();
    const st = cur.running ? cur : await subconvCtl.start();
    if (!st.running || !st.url) {
      throw new Error('Local Subconverter is not available.');
    }
    const base = st.url.replace(/\/+$/, '');
    const convertUrl = `${base}/sub?target=${encodeURIComponent(target)}&url=${encodeURIComponent(rawUrl)}`;
    const s = readSettings(clashPath);
    const parsers = typeof s.parsers === 'string' ? s.parsers : undefined;
    const profileHeaders = typeof s.profileHeaders === 'string' ? s.profileHeaders : undefined;
    const next = await downloadProfile(convertUrl, profilesPath, undefined, parsers, profileHeaders);
    if (s.selectAfterUpdated && next.files.length > 0) {
      const newIdx = next.files.length - 1;
      if (next.index !== newIdx) {
        next.index = newIdx;
        writeCatalog(profilesPath, next);
      }
      await reapplyActiveProfile().catch(() => undefined);
      maybeBreakConnections('profile');
    }
    return next;
  });
  ipcMain.handle(IPC.profilesImportFile, async () => {
    if (!mainWindow) return null;
    const picked = await dialog.showOpenDialog(mainWindow, {
      properties: ['openFile'],
      filters: [{ name: 'YAML Profile', extensions: ['yml', 'yaml'] }],
    });
    if (picked.canceled || !picked.filePaths[0]) return null;
    return importLocalProfile(picked.filePaths[0], profilesPath);
  });
  ipcMain.handle(IPC.profilesImportPath, (_e, filePath: string) =>
    importLocalProfile(filePath, profilesPath),
  );
  ipcMain.handle(IPC.profilesSelect, async (_e, index: number) => {
    const catalog = readCatalog(profilesPath);
    if (index >= 0 && index < catalog.files.length) {
      catalog.index = index;
      writeCatalog(profilesPath, catalog);
      await reapplyActiveProfile().catch(() => undefined);
      maybeBreakConnections('profile');
    }
    return catalog;
  });
  ipcMain.handle(IPC.profilesUpdate, async (_e, index: number) => {
    const catalog = readCatalog(profilesPath);
    const target = catalog.files[index];
    if (!target?.url) throw new Error('Profile has no remote URL.');
    const s = readSettings(clashPath);
    const parsers = typeof s.parsers === 'string' ? s.parsers : undefined;
    const profileHeaders = typeof s.profileHeaders === 'string' ? s.profileHeaders : undefined;
    const next = await downloadProfile(target.url, profilesPath, index, parsers, profileHeaders);
    if (s.selectAfterUpdated && next.index !== index && index >= 0 && index < next.files.length) {
      next.index = index;
      writeCatalog(profilesPath, next);
      await reapplyActiveProfile().catch(() => undefined);
      maybeBreakConnections('profile');
    } else if (index === next.index) {
      await reapplyActiveProfile().catch(() => undefined);
    }
    return next;
  });
  ipcMain.handle(IPC.profilesUpdateAll, async () => {
    const catalog = readCatalog(profilesPath);
    const s = readSettings(clashPath);
    const parsers = typeof s.parsers === 'string' ? s.parsers : undefined;
    const profileHeaders = typeof s.profileHeaders === 'string' ? s.profileHeaders : undefined;
    for (let i = 0; i < catalog.files.length; i++) {
      const item = catalog.files[i];
      if (!item.url) continue;
      await downloadProfile(item.url, profilesPath, i, parsers, profileHeaders).catch(
        () => undefined,
      );
    }
    const updated = readCatalog(profilesPath);
    if (updated.index >= 0) await reapplyActiveProfile().catch(() => undefined);
    return updated;
  });
  ipcMain.handle(
    IPC.profilesUpdateMeta,
    (_e, index: number, patch: { name?: string; url?: string; interval?: number; home?: string }) =>
      updateProfileMeta(profilesPath, index, patch),
  );
  ipcMain.handle(IPC.profilesReorder, (_e, fromIndex: number, toIndex: number) =>
    reorderProfiles(profilesPath, fromIndex, toIndex),
  );
  ipcMain.handle(IPC.profilesDelete, (_e, index: number) => deleteProfile(index, profilesPath));
  ipcMain.handle(IPC.profilesDuplicate, (_e, index: number) =>
    duplicateProfile(index, profilesPath),
  );
  ipcMain.handle(IPC.profilesRead, (_e, time: string) => readProfileContent(time, profilesPath));
  ipcMain.handle(IPC.profilesWrite, async (_e, time: string, content: string) => {
    writeProfileContent(time, content, profilesPath);
    const catalog = readCatalog(profilesPath);
    if (catalog.index >= 0 && catalog.files[catalog.index]?.time === time) {
      await reapplyActiveProfile().catch(() => undefined);
    }
  });
  ipcMain.handle(IPC.profilesOpenExternal, async (_e, time: string) => {
    const safeName = path.basename(time);
    const target = path.join(profilesPath, safeName);
    if (fs.existsSync(target)) {
      await shell.openPath(target);
    }
  });
  ipcMain.handle(IPC.profilesExport, async (_e, time: string) => {
    if (!mainWindow) return null;
    const safeName = path.basename(time);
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

  ipcMain.handle(IPC.serviceAction, async (_e, action: ServiceAction) => {
    if (action === 'start') await serviceCtl.start();
    else if (action === 'stop') await serviceCtl.stop();
    else await serviceCtl.runMaintenance(action, resourcesPath, clashPath, coreBin);
    await serviceCtl.queryState().catch(() => 'not_installed');
  });

  ipcMain.handle(IPC.getTrayStatus, () => tray.getStatus());
  ipcMain.handle(IPC.getLanIps, () => getLanIps());

  ipcMain.handle(IPC.backupExport, () => ({ path: exportBackup(clashPath, profilesPath) }));
  ipcMain.handle(IPC.backupImport, async () => {
    if (!mainWindow) return null;
    const picked = await dialog.showOpenDialog(mainWindow, {
      properties: ['openFile'],
      filters: [{ name: 'CFW Backup', extensions: ['zip'] }],
    });
    if (picked.canceled || !picked.filePaths[0]) return null;
    const res = importBackup(picked.filePaths[0], clashPath, profilesPath);
    await reapplyActiveProfile().catch(() => undefined);
    return res;
  });

  ipcMain.handle(IPC.subconverterStatus, () => subconvCtl.status());
  ipcMain.handle(IPC.subconverterStart, () => subconvCtl.start());
  ipcMain.handle(IPC.subconverterStop, () => subconvCtl.stop());

  ipcMain.handle(IPC.openPath, async (_e, target: 'home' | 'logs') => {
    const dir = target === 'logs' ? path.join(clashPath, 'logs') : clashPath;
    fs.mkdirSync(dir, { recursive: true });
    await shell.openPath(dir);
  });
  ipcMain.handle(IPC.openExternal, async (_e, url: string) => {
    const parsed = new URL(url);
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
      throw new Error('Blocked unsafe URL scheme.');
    }
    await shell.openExternal(parsed.toString());
  });
  ipcMain.handle(IPC.openTerminal, () => {
    openTerminalWithProxy(snapshot.port);
  });
  ipcMain.handle(IPC.openLoopback, () => {
    launchUwpLoopback(resourcesPath);
  });

  ipcMain.handle(IPC.windowControl, (_e, action: WindowAction) => {
    if (!mainWindow || mainWindow.isDestroyed()) return;
    if (action === 'minimize') mainWindow.minimize();
    else if (action === 'maximize') {
      if (mainWindow.isMaximized()) mainWindow.unmaximize();
      else mainWindow.maximize();
    } else if (action === 'close') {
      mainWindow.close();
    } else if (action === 'pin') {
      mainWindow.setAlwaysOnTop(!mainWindow.isAlwaysOnTop());
    }
  });
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', () => {
    showOrCreateWindow();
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
    await startActiveCore();
  });
  app.on('before-quit', () => {
    isQuitting = true;
    if (autoUpdateTimer) clearInterval(autoUpdateTimer);
    globalShortcut.unregisterAll();
    pacServer.stop();
    tray.dispose();
    subconvCtl.stop();
    void mihomo.stop();
  });
  app.on('window-all-closed', () => {
    if (!snapshot.closeToTray && process.platform !== 'darwin') {
      app.quit();
    }
  });
}
