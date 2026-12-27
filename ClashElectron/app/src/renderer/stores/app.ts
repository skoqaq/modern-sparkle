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
} from '@shared/types';
import type { ServiceAction, WindowAction } from '@shared/ipc';

const defaultSnapshot: RuntimeSnapshot = {
  edition: 'Classic',
  locale: 'zh-CN',
  version: '2026.12.0',
  coreVersion: 'Meta.Core',
  connected: false,
  mode: 'local',
  proxyMode: 'rule',
  serviceState: 'not_installed',
  serviceNeedUpdate: false,
  clashPath: '',
  profilesPath: '',
  port: 7890,
  allowLan: false,
  ipv6: false,
  logLevel: 'info',
  systemProxy: false,
  tunEnable: false,
  mixinEnable: false,
  autoLaunch: false,
  dark: false,
  uploadRate: 0,
  downloadRate: 0,
  uptimeSeconds: 0,
};

export const useAppStore = defineStore('app', {
  state: () => ({
    snapshot: { ...defaultSnapshot } as RuntimeSnapshot,
    settings: {} as SettingsMap,
    profiles: { files: [], index: -1 } as ProfileCatalog,
    controller: { host: '127.0.0.1', port: 9090, secret: '', baseUrl: 'http://127.0.0.1:9090', wsBaseUrl: 'ws://127.0.0.1:9090' } as ControllerInfo,
    subconv: { available: false, running: false, url: '', dir: '' } as SubconverterStatus,
    message: '',
    isError: false,
    working: false,
    _unsub: null as null | (() => void),
    _toastTimer: 0,
  }),
  getters: {
    t: (state) => (key: string) => translate(key, state.snapshot.locale),
    globeColor: (state) => {
      if (
        state.snapshot.mode !== 'service' ||
        state.snapshot.serviceState !== 'running' ||
        !state.snapshot.connected
      ) {
        return '#b3b3b3';
      }
      return state.snapshot.serviceNeedUpdate ? '#DE5034' : '#41b883';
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
      }, 4000);
    },
    async init() {
      const bridge = window.cfw;
      if (!bridge) return;
      this.snapshot = await bridge.getSnapshot();
      this.applyThemeClasses();
      this._unsub?.();
      this._unsub = bridge.onSnapshotChanged((next) => {
        this.snapshot = next;
        this.applyThemeClasses();
      });
      const [profiles, settings, controller, subconv] = await Promise.all([
        bridge.getProfiles().catch(() => ({ files: [], index: -1 })),
        bridge.settingsRead().catch(() => ({})),
        bridge.getControllerInfo().catch(() => this.controller),
        bridge.subconverterStatus().catch(() => this.subconv),
      ]);
      this.profiles = profiles;
      this.settings = settings;
      this.controller = controller;
      this.subconv = subconv;
      this.applyCustomCss();
    },
    applyThemeClasses() {
      const root = document.documentElement;
      root.classList.toggle('dark', this.snapshot.dark);
      root.classList.toggle('miuix', this.snapshot.edition === 'MIUIX');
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
    async patchSettings(patch: SettingsMap) {
      if (!window.cfw) return;
      this.settings = await window.cfw.settingsPatch(patch);
      this.applyCustomCss();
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
    async serviceAction(action: ServiceAction) {
      await window.cfw?.serviceAction(action);
    },
    async openPath(target: 'home' | 'logs') {
      await window.cfw?.openPath(target);
    },
    async openExternal(url: string) {
      await window.cfw?.openExternal(url);
    },
    async openTerminal() {
      await window.cfw?.openTerminal();
    },
    async windowControl(action: WindowAction) {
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
    async exportBackup() {
      if (!window.cfw) return;
      await this.runTask(async () => {
        const res = await window.cfw!.backupExport();
        this.notify(`${this.t('Backup saved')} · ${res.path}`);
      });
    },
    async importBackup() {
      if (!window.cfw) return;
      await this.runTask(async () => {
        const res = await window.cfw!.backupImport();
        if (res) {
          await this.refreshProfiles();
          this.notify(`${this.t('Backup restored')} (${res.profiles})`);
        }
      });
    },
  },
});
