import type {
  ControllerInfo,
  Locale,
  ProfileCatalog,
  RuntimeSnapshot,
  SettingsMap,
  SubconverterStatus,
} from './types';

export const IPC = {
  getSnapshot: 'cfw:get-snapshot',
  snapshotChanged: 'cfw:snapshot-changed',
  setSetting: 'cfw:set-setting',
  setLocale: 'cfw:set-locale',
  settingsRead: 'cfw:settings-read',
  settingsPatch: 'cfw:settings-patch',
  settingsReset: 'cfw:settings-reset',
  appQuit: 'cfw:app-quit',
  getControllerInfo: 'cfw:controller-info',
  controllerUpdate: 'cfw:controller-update',
  mihomoRequest: 'cfw:mihomo-request',
  coreRestart: 'cfw:core-restart',
  coreValidate: 'cfw:core-validate',
  coreFlushFakeIp: 'cfw:core-flush-fakeip',
  coreFlushDns: 'cfw:core-flush-dns',
  coreUpdateGeo: 'cfw:core-update-geo',
  coreCheckLatest: 'cfw:core-check-latest',
  getProfiles: 'cfw:get-profiles',
  profilesDownload: 'cfw:profiles-download',
  profilesConvertDownload: 'cfw:profiles-convert-download',
  profilesImportFile: 'cfw:profiles-import-file',
  profilesImportPath: 'cfw:profiles-import-path',
  profilesSelect: 'cfw:profiles-select',
  profilesUpdate: 'cfw:profiles-update',
  profilesUpdateAll: 'cfw:profiles-update-all',
  profilesUpdateMeta: 'cfw:profiles-update-meta',
  profilesReorder: 'cfw:profiles-reorder',
  profilesDelete: 'cfw:profiles-delete',
  profilesDuplicate: 'cfw:profiles-duplicate',
  profilesRead: 'cfw:profiles-read',
  profilesWrite: 'cfw:profiles-write',
  profilesOpenExternal: 'cfw:profiles-open-external',
  profilesExport: 'cfw:profiles-export',
  serviceAction: 'cfw:service-action',
  getTrayStatus: 'cfw:tray-status',
  getLanIps: 'cfw:get-lan-ips',
  backupExport: 'cfw:backup-export',
  backupImport: 'cfw:backup-import',
  subconverterStatus: 'cfw:subconverter-status',
  subconverterStart: 'cfw:subconverter-start',
  subconverterStop: 'cfw:subconverter-stop',
  openPath: 'cfw:open-path',
  openExternal: 'cfw:open-external',
  openTerminal: 'cfw:open-terminal',
  openLoopback: 'cfw:open-loopback',
  windowControl: 'cfw:window-control',
} as const;

export type ServiceAction = 'install' | 'reinstall' | 'uninstall' | 'start' | 'stop';
export type WindowAction = 'minimize' | 'maximize' | 'close' | 'pin';

export interface CfwBridge {
  getSnapshot(): Promise<RuntimeSnapshot>;
  onSnapshotChanged(listener: (snapshot: RuntimeSnapshot) => void): () => void;
  setSetting(key: string, value: unknown): Promise<void>;
  setLocale(locale: Locale): Promise<void>;
  settingsRead(): Promise<SettingsMap>;
  settingsPatch(patch: SettingsMap): Promise<SettingsMap>;
  settingsReset(): Promise<SettingsMap>;
  appQuit(force?: boolean): Promise<void>;
  getControllerInfo(): Promise<ControllerInfo>;
  controllerUpdate(patch: { host: string; port: number; secret: string }): Promise<ControllerInfo>;
  mihomoRequest<T = unknown>(
    method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE',
    endpoint: string,
    body?: unknown,
  ): Promise<T>;
  coreRestart(): Promise<void>;
  coreValidate(): Promise<{ ok: boolean; output: string }>;
  coreFlushFakeIp(): Promise<void>;
  coreFlushDns(): Promise<void>;
  coreUpdateGeo(): Promise<void>;
  coreCheckLatest(): Promise<{ latest: string }>;
  getProfiles(): Promise<ProfileCatalog>;
  profilesDownload(url: string): Promise<ProfileCatalog>;
  profilesConvertDownload(rawUrl: string, target?: string): Promise<ProfileCatalog>;
  profilesImportFile(): Promise<ProfileCatalog | null>;
  profilesImportPath(filePath: string): Promise<ProfileCatalog>;
  profilesSelect(index: number): Promise<ProfileCatalog>;
  profilesUpdate(index: number): Promise<ProfileCatalog>;
  profilesUpdateAll(): Promise<ProfileCatalog>;
  profilesUpdateMeta(
    index: number,
    patch: { name?: string; url?: string; interval?: number; home?: string },
  ): Promise<ProfileCatalog>;
  profilesReorder(fromIndex: number, toIndex: number): Promise<ProfileCatalog>;
  profilesDelete(index: number): Promise<ProfileCatalog>;
  profilesDuplicate(index: number): Promise<ProfileCatalog>;
  profilesRead(time: string): Promise<string>;
  profilesWrite(time: string, content: string): Promise<void>;
  profilesOpenExternal(time: string): Promise<void>;
  profilesExport(time: string): Promise<string | null>;
  serviceAction(action: ServiceAction): Promise<void>;
  getTrayStatus(): Promise<{ created: boolean; iconEmpty: boolean; iconPath: string }>;
  getLanIps(): Promise<string[]>;
  backupExport(): Promise<{ path: string }>;
  backupImport(): Promise<{ profiles: number; files: number } | null>;
  subconverterStatus(): Promise<SubconverterStatus>;
  subconverterStart(): Promise<SubconverterStatus>;
  subconverterStop(): Promise<SubconverterStatus>;
  openPath(target: 'home' | 'logs'): Promise<void>;
  openExternal(url: string): Promise<void>;
  openTerminal(): Promise<void>;
  openLoopback(): Promise<void>;
  windowControl(action: WindowAction): Promise<void>;
}

declare global {
  interface Window {
    cfw?: CfwBridge;
  }
}
