import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { app, BrowserWindow, dialog, ipcMain, nativeTheme, shell } from 'electron';
import { IPC, type ServiceAction, type WindowAction } from '@shared/ipc';
import type {
  AppEdition,
  Locale,
  ProxyMode,
  RuntimeSnapshot,
  SettingsMap,
  ThemeMode,
} from '@shared/types';
import { exportBackup, importBackup } from './backup';
import { MihomoController, resolveMihomoBinary } from './mihomo';
import {
  deleteProfile,
  downloadProfile,
  duplicateProfile,
  importLocalProfile,
  readCatalog,
  readProfileContent,
  readSettings,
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

const savedSettings = readSettings(clashPath);
let mainWindow: BrowserWindow | null = null;
const startedAt = Date.now();
const subconvCtl = new SubconverterController();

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
  coreVersion: 'Meta.Core',
  connected: false,
  mode: 'local',
  proxyMode:
    savedSettings.mode === 'global' || savedSettings.mode === 'direct'
      ? savedSettings.mode
      : 'rule',
  serviceState: 'not_installed',
  serviceNeedUpdate: false,
  clashPath,
  profilesPath,
  port: typeof savedSettings['mixed-port'] === 'number' ? savedSettings['mixed-port'] : 7890,
  allowLan: Boolean(savedSettings['allow-lan']),
  ipv6: Boolean(savedSettings.ipv6),
  logLevel: typeof savedSettings['log-level'] === 'string' ? savedSettings['log-level'] : 'info',
  systemProxy: Boolean(savedSettings.systemProxy),
  tunEnable: Boolean(savedSettings.tunEnable),
  mixinEnable: Boolean(savedSettings.mixinEnable),
  autoLaunch: Boolean(savedSettings.autoLaunch),
  themeMode: initialThemeMode,
  dark: resolveIsDark(initialThemeMode),
  uploadRate: 0,
  downloadRate: 0,
  uptimeSeconds: 0,
};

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

const tray = new AppTray({
  onToggleWindow: () => {
    if (!mainWindow) return;
    if (mainWindow.isVisible() && !mainWindow.isMinimized()) {
      mainWindow.hide();
    } else {
      if (mainWindow.isMinimized()) mainWindow.restore();
      mainWindow.show();
      mainWindow.focus();
    }
  },
  onMode: (mode: ProxyMode) => {
    snapshot.proxyMode = mode;
    writeSettings(clashPath, { mode });
    void mihomo.request('PATCH', '/configs', { mode }).catch(() => undefined);
    tray.refresh(snapshot.locale, snapshot.proxyMode, snapshot.systemProxy);
    broadcastSnapshot();
  },
  onToggleProxy: () => {
    snapshot.systemProxy = !snapshot.systemProxy;
    writeSettings(clashPath, { systemProxy: snapshot.systemProxy });
    const s = readSettings(clashPath);
    const bypass = typeof s.bypass === 'string' ? s.bypass : undefined;
    void applySystemProxy(snapshot.systemProxy, snapshot.port, bypass).catch(() => undefined);
    tray.refresh(snapshot.locale, snapshot.proxyMode, snapshot.systemProxy);
    broadcastSnapshot();
  },
  onQuit: () => {
    app.quit();
  },
});

async function startActiveCore(): Promise<void> {
  const catalog = readCatalog(profilesPath);
  const activeProfile =
    catalog.index >= 0 && catalog.files[catalog.index]
      ? path.join(profilesPath, catalog.files[catalog.index].time)
      : null;
  const settings = readSettings(clashPath);
  mihomo.renderRuntimeConfig(activeProfile, settings);
  const state = await serviceCtl.queryState().catch(() => 'not_installed' as const);
  try {
    await mihomo.start(state !== 'not_installed' && state !== 'stopped');
    const ver = await mihomo.request<{ version?: string }>('GET', '/version');
    snapshot.connected = true;
    snapshot.coreVersion = ver?.version ? `Mihomo ${ver.version}` : 'Mihomo';
  } catch {
    snapshot.connected = false;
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

function createWindow(): void {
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

  mainWindow.once('ready-to-show', () => mainWindow?.show());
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
      const s = readSettings(clashPath);
      const bypass = typeof s.bypass === 'string' ? s.bypass : undefined;
      await applySystemProxy(snapshot.systemProxy, snapshot.port, bypass);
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
      if (snapshot.systemProxy) {
        const s = readSettings(clashPath);
        const bypass = typeof s.bypass === 'string' ? s.bypass : undefined;
        await applySystemProxy(true, value, bypass).catch(() => undefined);
      }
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
    }
    tray.refresh(snapshot.locale, snapshot.proxyMode, snapshot.systemProxy);
    broadcastSnapshot();
  });

  ipcMain.handle(IPC.settingsRead, () => readSettings(clashPath));
  ipcMain.handle(IPC.settingsPatch, async (_e, patch: SettingsMap) => {
    const next = writeSettings(clashPath, patch);
    if (patch.theme !== undefined) {
      snapshot.themeMode = resolveThemeMode(patch.theme);
      snapshot.dark = resolveIsDark(snapshot.themeMode);
    }
    if (patch.language === 'en' || patch.language === 'zh-CN') snapshot.locale = patch.language;
    if (typeof patch['mixed-port'] === 'number') snapshot.port = patch['mixed-port'];
    if (patch.bypass !== undefined && snapshot.systemProxy) {
      const bypass = typeof patch.bypass === 'string' ? patch.bypass : undefined;
      await applySystemProxy(true, snapshot.port, bypass).catch(() => undefined);
    }
    if (patch.mixin !== undefined || patch.mixinEnable !== undefined) {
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
  ipcMain.handle(IPC.coreCheckLatest, () => mihomo.checkLatest());

  ipcMain.handle(IPC.getProfiles, () => readCatalog(profilesPath));
  ipcMain.handle(IPC.profilesDownload, (_e, url: string) => downloadProfile(url, profilesPath));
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
    }
    return catalog;
  });
  ipcMain.handle(IPC.profilesUpdate, async (_e, index: number) => {
    const catalog = readCatalog(profilesPath);
    const target = catalog.files[index];
    if (!target?.url) throw new Error('Profile has no remote URL.');
    const next = await downloadProfile(target.url, profilesPath, index);
    if (index === next.index) await reapplyActiveProfile().catch(() => undefined);
    return next;
  });
  ipcMain.handle(IPC.profilesUpdateAll, async () => {
    const catalog = readCatalog(profilesPath);
    for (let i = 0; i < catalog.files.length; i++) {
      const item = catalog.files[i];
      if (!item.url) continue;
      await downloadProfile(item.url, profilesPath, i).catch(() => undefined);
    }
    const updated = readCatalog(profilesPath);
    if (updated.index >= 0) await reapplyActiveProfile().catch(() => undefined);
    return updated;
  });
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
    if (!mainWindow) return;
    if (action === 'minimize') mainWindow.minimize();
    else if (action === 'maximize') {
      if (mainWindow.isMaximized()) mainWindow.unmaximize();
      else mainWindow.maximize();
    } else if (action === 'close') mainWindow.close();
    else if (action === 'pin') mainWindow.setAlwaysOnTop(!mainWindow.isAlwaysOnTop());
  });
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', () => {
    if (mainWindow) {
      if (mainWindow.isMinimized()) mainWindow.restore();
      mainWindow.focus();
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
    tray.init(
      [
        path.resolve(__dirname, '..', '..', 'assets', 'app.ico'),
        path.resolve(__dirname, '..', '..', '..', 'app.ico'),
      ],
      snapshot.locale,
      snapshot.proxyMode,
      snapshot.systemProxy,
    );
    await startActiveCore();
  });
  app.on('before-quit', () => {
    tray.dispose();
    subconvCtl.stop();
    void mihomo.stop();
  });
  app.on('window-all-closed', () => {
    if (process.platform !== 'darwin') app.quit();
  });
}
