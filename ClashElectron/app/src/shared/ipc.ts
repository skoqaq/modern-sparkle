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
  getControllerInfo: 'cfw:controller-info',
  mihomoRequest: 'cfw:mihomo-request',
  coreRestart: 'cfw:core-restart',
  coreValidate: 'cfw:core-validate',
  coreFlushFakeIp: 'cfw:core-flush-fakeip',
  coreFlushDns: 'cfw:core-flush-dns',
  coreCheckLatest: 'cfw:core-check-latest',
  getProfiles: 'cfw:get-profiles',
  profilesDownload: 'cfw:profiles-download',
  profilesImportFile: 'cfw:profiles-import-file',
  profilesSelect: 'cfw:profiles-select',
  profilesUpdate: 'cfw:profiles-update',
  profilesUpdateAll: 'cfw:profiles-update-all',
  profilesDelete: 'cfw:profiles-delete',
  profilesDuplicate: 'cfw:profiles-duplicate',
  profilesRead: 'cfw:profiles-read',
  profilesWrite: 'cfw:profiles-write',
  serviceAction: 'cfw:service-action',
  getTrayStatus: 'cfw:tray-status',
  backupExport: 'cfw:backup-export',
  backupImport: 'cfw:backup-import',
  subconverterStatus: 'cfw:subconverter-status',
  subconverterStart: 'cfw:subconverter-start',
  subconverterStop: 'cfw:subconverter-stop',
  openPath: 'cfw:open-path',
  openExternal: 'cfw:open-external',
  openTerminal: 'cfw:open-terminal',
  windowControl: 'cfw:window-control',
} as const;

export type ServiceAction = 'install' | 'remove' | 'update' | 'start' | 'stop';
export type WindowAction = 'minimize' | 'maximize' | 'close' | 'pin';

export interface CfwBridge {
  getSnapshot(): Promise<RuntimeSnapshot>;
  onSnapshotChanged(listener: (snapshot: RuntimeSnapshot) => void): () => void;
  setSetting(key: string, value: unknown): Promise<void>;
  setLocale(locale: Locale): Promise<void>;
  settingsRead(): Promise<SettingsMap>;
  settingsPatch(patch: SettingsMap): Promise<SettingsMap>;
  getControllerInfo(): Promise<ControllerInfo>;
  mihomoRequest<T = unknown>(
    method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE',
    endpoint: string,
    body?: unknown,
  ): Promise<T>;
  coreRestart(): Promise<void>;
  coreValidate(): Promise<{ ok: boolean; output: string }>;
  coreFlushFakeIp(): Promise<void>;
  coreFlushDns(): Promise<void>;
  coreCheckLatest(): Promise<{ latest: string }>;
  getProfiles(): Promise<ProfileCatalog>;
  profilesDownload(url: string): Promise<ProfileCatalog>;
  profilesImportFile(): Promise<ProfileCatalog | null>;
  profilesSelect(index: number): Promise<ProfileCatalog>;
  profilesUpdate(index: number): Promise<ProfileCatalog>;
  profilesUpdateAll(): Promise<ProfileCatalog>;
  profilesDelete(index: number): Promise<ProfileCatalog>;
  profilesDuplicate(index: number): Promise<ProfileCatalog>;
  profilesRead(time: string): Promise<string>;
  profilesWrite(time: string, content: string): Promise<void>;
  serviceAction(action: ServiceAction): Promise<void>;
  getTrayStatus(): Promise<{ created: boolean; iconEmpty: boolean; iconPath: string }>;
  backupExport(): Promise<{ path: string }>;
  backupImport(): Promise<{ profiles: number; files: number } | null>;
  subconverterStatus(): Promise<SubconverterStatus>;
  subconverterStart(): Promise<SubconverterStatus>;
  subconverterStop(): Promise<SubconverterStatus>;
  openPath(target: 'home' | 'logs'): Promise<void>;
  openExternal(url: string): Promise<void>;
  openTerminal(): Promise<void>;
  windowControl(action: WindowAction): Promise<void>;
}

declare global {
  interface Window {
    cfw?: CfwBridge;
  }
}
