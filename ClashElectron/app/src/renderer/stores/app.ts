import { defineStore } from 'pinia';
import { translate } from '@shared/i18n';
import type {
  ControllerInfo,
  Locale,
  ProfileCatalog,
  ProxyMode,
  RuntimeSnapshot,
  SettingsMap,
  SubconverterStatus,
  ThemeMode,
} from '@shared/types';
import type { ServiceAction, TerminalKind, WindowAction } from '@shared/ipc';

const defaultSnapshot: RuntimeSnapshot = {
  edition: 'MIUIX',
  locale: 'zh-CN',
  version: '2027.01.002',
  coreVersion: 'Mihomo',
  connected: false,
  coreStarting: true,
  lastAlert: null,
  mode: 'local',
  proxyMode: 'rule',
  proxyType: 'http',
  serviceState: 'not_installed',
  serviceNeedUpdate: false,
  coreCanRollback: false,
  isIsolatedHome: false,
  clashPath: '',
  profilesPath: '',
  port: 7890,
  randomPort: false,
  allowLan: false,
  ipv6: false,
  logLevel: 'info',
  systemProxy: false,
  tunEnable: false,
  mixinEnable: false,
  autoLaunch: false,
  closeToTray: true,
  silentStart: false,
  lightweightMode: false,
  dark: false,
  themeMode: 'light',
  uploadRate: 0,
  downloadRate: 0,
  uptimeSeconds: 0,
};

export function formatSpeed(bytes: number): string {
  if (!bytes || bytes <= 0) return '0 B/s';
  if (bytes < 1024) return `${bytes} B/s`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB/s`;
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB/s`;
}

export function formatBytes(n?: number): string {
  if (!n || n <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
  const i = Math.min(units.length - 1, Math.floor(Math.log(n) / Math.log(1024)));
  return `${(n / Math.pow(1024, i)).toFixed(i === 0 ? 0 : 1)} ${units[i]}`;
}

export function formatUptime(sec: number, format = 'hh : mm : ss'): string {
  const s = Math.max(0, Math.floor(sec));
  const days = Math.floor(s / 86400);
  const hoursTotal = Math.floor(s / 3600);
  const hasDay = /dd?/i.test(format);
  const hVal = hasDay ? hoursTotal % 24 : hoursTotal;
  const mVal = Math.floor((s % 3600) / 60);
  const sVal = s % 60;
  const tpl = format.trim() || 'hh : mm : ss';
  return tpl
    .replace(/DD|dd/g, String(days).padStart(2, '0'))
    .replace(/D|d/g, String(days))
    .replace(/HH|hh/g, String(hVal).padStart(2, '0'))
    .replace(/H|h/g, String(hVal))
    .replace(/mm/g, String(mVal).padStart(2, '0'))
    .replace(/m/g, String(mVal))
    .replace(/ss/g, String(sVal).padStart(2, '0'))
    .replace(/s/g, String(sVal));
}

export const useAppStore = defineStore('app', {
  state: () => ({
    snapshot: { ...defaultSnapshot } as RuntimeSnapshot,
    settings: {} as SettingsMap,
    profiles: { files: [], index: -1 } as ProfileCatalog,
    controller: {
      host: '127.0.0.1',
      port: 9090,
      secret: '',
      baseUrl: 'http://127.0.0.1:9090',
      wsBaseUrl: 'ws://127.0.0.1:9090',
    } as ControllerInfo,
    subconv: { available: false, running: false, url: '', dir: '' } as SubconverterStatus,
    message: '',
    isError: false,
    initializing: true,
    working: false,
    pinned: false,
    backupDialog: null as null | 'export' | 'import',
    _unsub: null as null | (() => void),
    _unsubProtocol: null as null | (() => void),
    _visibilityHandler: null as null | (() => void),
    _toastTimer: 0,
    _uptimeTimer: 0,
    _trafficWs: null as WebSocket | null,
    _trafficRetry: 0,
  }),
  getters: {
    t: (state) => (key: string) => translate(key, state.snapshot.locale),
    activePalette: (state): 'Classic' | 'MIUIX' => {
      const override = state.settings.colorScheme;
      if (override === 'Classic' || override === 'MIUIX') return override;
      return state.snapshot.edition;
    },
    globeColor: (state) => {
      if (
        state.snapshot.mode !== 'service' ||
        state.snapshot.serviceState !== 'running' ||
        !state.snapshot.connected
      ) {
        return '#9aa0a6';
      }
      return state.snapshot.serviceNeedUpdate ? '#e94634' : '#22a06b';
    },
    formattedUp: (state) => formatSpeed(state.snapshot.uploadRate),
    formattedDown: (state) => formatSpeed(state.snapshot.downloadRate),
    formattedUptime: (state) => {
      const fmt =
        typeof state.settings.runTimeFormat === 'string' && state.settings.runTimeFormat.trim()
          ? state.settings.runTimeFormat
          : 'hh : mm : ss';
      return formatUptime(state.snapshot.uptimeSeconds, fmt);
    },
  },
  actions: {
    notify(msg: string, isError = false) {
      this.message = msg;
      this.isError = isError;
      window.clearTimeout(this._toastTimer);
      this._toastTimer = window.setTimeout(() => {
        if (this.message === msg) {
          this.message = '';
          this.isError = false;
        }
      }, 4200);
    },
    async init(onProtocolUrl?: (url: string) => void) {
      const bridge = window.cfw;
      if (!bridge) return;
      const [snapshot, profiles, settings, controller, subconv] = await Promise.all([
        bridge.getSnapshot(),
        bridge.getProfiles().catch(() => ({ files: [], index: -1 })),
        bridge.settingsRead().catch(() => ({})),
        bridge.getControllerInfo().catch(() => this.controller),
        bridge.subconverterStatus().catch(() => this.subconv),
      ]);
      this.snapshot = snapshot;
      this.profiles = profiles;
      this.settings = settings;
      this.controller = controller;
      this.subconv = subconv;
      this.applyThemeClasses();
      this.applyCustomCss();
      this.applyCustomFont();
      this.initializing = false;
      this._unsub?.();
      this._unsub = bridge.onSnapshotChanged((next) => {
        const up = this.snapshot.uploadRate;
        const down = this.snapshot.downloadRate;
        const wasConnected = this.snapshot.connected;
        this.snapshot = { ...next, uploadRate: up, downloadRate: down };
        this.applyThemeClasses();
        if (!wasConnected && next.connected) {
          void bridge.getControllerInfo().then((info) => {
            this.controller = info;
            this.connectTraffic();
          }).catch(() => undefined);
        }
      });
      this._unsubProtocol?.();
      if (onProtocolUrl) {
        this._unsubProtocol = bridge.onProtocolInstall(onProtocolUrl);
      }
      if (this._visibilityHandler) {
        document.removeEventListener('visibilitychange', this._visibilityHandler);
      }
      this._visibilityHandler = () => {
        if (document.hidden) {
          this.stopUptimeTicker();
          this.disconnectTraffic();
        } else {
          this.startUptimeTicker();
          this.connectTraffic();
        }
      };
      document.addEventListener('visibilitychange', this._visibilityHandler);
      if (!document.hidden) {
        this.startUptimeTicker();
        this.connectTraffic();
      }
    },
    startUptimeTicker() {
      window.clearInterval(this._uptimeTimer);
      this._uptimeTimer = window.setInterval(() => {
        this.snapshot.uptimeSeconds += 1;
      }, 1000);
    },
    stopUptimeTicker() {
      window.clearInterval(this._uptimeTimer);
      this._uptimeTimer = 0;
    },
    disconnectTraffic() {
      window.clearTimeout(this._trafficRetry);
      this._trafficRetry = 0;
      if (this._trafficWs) {
        const ws = this._trafficWs;
        this._trafficWs = null;
        ws.onclose = null;
        ws.onerror = null;
        ws.close();
      }
    },
    connectTraffic() {
      if (document.hidden) return;
      this.disconnectTraffic();
      const c = this.controller;
      if (!c.port) return;
      const token = c.secret ? `?token=${encodeURIComponent(c.secret)}` : '';
      try {
        const ws = new WebSocket(`${c.wsBaseUrl}/traffic${token}`);
        ws.onmessage = (ev) => {
          try {
            const d = JSON.parse(String(ev.data)) as { up?: number; down?: number };
            this.snapshot.uploadRate = Number(d.up ?? 0);
            this.snapshot.downloadRate = Number(d.down ?? 0);
          } catch {
            // ignore
          }
        };
        ws.onclose = () => {
          if (this._trafficWs === ws) this._trafficWs = null;
          if (!document.hidden) {
            this._trafficRetry = window.setTimeout(() => this.connectTraffic(), 3000);
          }
        };
        ws.onerror = () => {
          ws.close();
        };
        this._trafficWs = ws;
      } catch {
        if (!document.hidden) {
          this._trafficRetry = window.setTimeout(() => this.connectTraffic(), 4000);
        }
      }
    },
    applyThemeClasses() {
      const root = document.documentElement;
      root.lang = this.snapshot.locale;
      root.classList.toggle('dark', this.snapshot.dark);
      root.classList.toggle('theme-red', this.snapshot.themeMode === 'red');
      root.classList.toggle('miuix', this.activePalette === 'MIUIX');
      document.title = `CFW Mihomo ${this.snapshot.edition}`;
    },
    applyCustomFont() {
      const root = document.documentElement;
      const font = typeof this.settings.customFont === 'string' ? this.settings.customFont.trim() : '';
      if (font) {
        root.style.setProperty('--cfw-custom-font', font);
      } else {
        root.style.removeProperty('--cfw-custom-font');
      }
      if (this.settings.useSystemEmoji) {
        root.style.setProperty(
          '--cfw-font',
          'var(--cfw-custom-font, "CFW MiSans"), "CFW MiSans", "Segoe UI Emoji", "Noto Color Emoji", "Microsoft YaHei UI", "Segoe UI", sans-serif',
        );
      } else {
        root.style.removeProperty('--cfw-font');
      }
    },
    applyCustomCss() {
      const id = 'cfw-custom-css';
      let el = document.getElementById(id) as HTMLStyleElement | null;
      const css = typeof this.settings.customCSS === 'string' ? this.settings.customCSS : '';
      if (!css.trim()) {
        el?.remove();
        return;
      }
      if (!el) {
        el = document.createElement('style');
        el.id = id;
        document.head.appendChild(el);
      }
      el.textContent = css;
    },
    async setSetting(key: string, value: unknown) {
      await window.cfw?.setSetting(key, value);
    },
    async setThemeMode(mode: ThemeMode) {
      await window.cfw?.setSetting('themeMode', mode);
    },
    async patchSettings(patch: SettingsMap) {
      if (!window.cfw) return;
      this.settings = await window.cfw.settingsPatch(patch);
      this.applyThemeClasses();
      this.applyCustomCss();
      this.applyCustomFont();
    },
    async setMode(mode: ProxyMode) {
      await window.cfw?.setSetting('mode', mode);
    },
    async setLocale(locale: Locale) {
      await window.cfw?.setLocale(locale);
    },
    async refreshProfiles() {
      if (!window.cfw) return;
      this.profiles = await window.cfw.getProfiles();
    },
    async refreshState() {
      if (!window.cfw) return;
      const [snapshot, profiles, settings, controller] = await Promise.all([
        window.cfw.getSnapshot(),
        window.cfw.getProfiles().catch(() => this.profiles),
        window.cfw.settingsRead().catch(() => this.settings),
        window.cfw.getControllerInfo().catch(() => this.controller),
      ]);
      this.snapshot = snapshot;
      this.profiles = profiles;
      this.settings = settings;
      this.controller = controller;
      this.applyThemeClasses();
      this.applyCustomCss();
      this.applyCustomFont();
      this.disconnectTraffic();
      this.connectTraffic();
    },
    async refreshSubconverter() {
      if (!window.cfw) return;
      this.subconv = await window.cfw.subconverterStatus().catch(() => this.subconv);
    },
    async serviceAction(action: ServiceAction) {
      await window.cfw?.serviceAction(action);
    },
    async relaunchApp() {
      await window.cfw?.appRelaunch();
    },
    async dismissAlert() {
      this.snapshot.lastAlert = null;
      await window.cfw?.dismissAlert();
    },
    async exportDiagnostics() {
      if (!window.cfw) return;
      await this.runTask(async () => {
        const res = await window.cfw!.exportDiagnostics();
        const fileName = res.path.split(/[\\/]/).pop() ?? res.path;
        this.notify(`${this.t('Export')}: ${fileName}`);
      });
    },
    async retryAlert() {
      const alert = this.snapshot.lastAlert;
      if (!alert || alert.code === 'core' || !this.snapshot.connected) {
        await this.runTask(() => window.cfw!.coreRestart());
        return;
      }
      if (alert.code === 'port') {
        await this.dismissAlert();
        await this.setSetting('systemProxy', true);
        return;
      }
      await this.dismissAlert();
    },
    async openPath(target: 'home' | 'logs') {
      await window.cfw?.openPath(target);
    },
    async openExternal(url: string) {
      await window.cfw?.openExternal(url);
    },
    async openTerminal(options?: { terminal?: TerminalKind; admin?: boolean }) {
      await window.cfw?.openTerminal(options);
    },
    async openLoopback() {
      await window.cfw?.openLoopback();
    },
    async windowControl(action: WindowAction) {
      if (action === 'pin') this.pinned = !this.pinned;
      await window.cfw?.windowControl(action);
    },
    async runTask<T>(fn: () => Promise<T>, okMsg?: string): Promise<T | undefined> {
      if (this.working) return undefined;
      this.working = true;
      try {
        const res = await fn();
        if (okMsg) this.notify(okMsg);
        return res;
      } catch (err) {
        this.notify(err instanceof Error ? err.message : String(err), true);
        return undefined;
      } finally {
        this.working = false;
      }
    },
    exportBackup() {
      if (!window.cfw) return;
      this.backupDialog = 'export';
    },
    importBackup() {
      if (!window.cfw) return;
      this.backupDialog = 'import';
    },
  },
});
