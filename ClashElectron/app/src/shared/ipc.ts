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
  appRelaunch: 'cfw:app-relaunch',
  protocolInstall: 'cfw:protocol-install',
  getControllerInfo: 'cfw:controller-info',
  controllerUpdate: 'cfw:controller-update',
  mihomoRequest: 'cfw:mihomo-request',
  coreRestart: 'cfw:core-restart',
  coreValidate: 'cfw:core-validate',
  coreFlushFakeIp: 'cfw:core-flush-fakeip',
  coreFlushDns: 'cfw:core-flush-dns',
  coreUpdateGeo: 'cfw:core-update-geo',
  coreCheckLatest: 'cfw:core-check-latest',
  coreUpdate: 'cfw:core-update',
  coreRollback: 'cfw:core-rollback',
  coreReadLogs: 'cfw:core-read-logs',
  getProfiles: 'cfw:get-profiles',
  profilesDownload: 'cfw:profiles-download',
  profilesConvertDownload: 'cfw:profiles-convert-download',
  profilesImportFile: 'cfw:profiles-import-file',
  profilesImportPath: 'cfw:profiles-import-path',
  profilesSelect: 'cfw:profiles-select',
  profilesSaveSelected: 'cfw:profiles-save-selected',
  profilesUpdate: 'cfw:profiles-update',
  profilesUpdateAll: 'cfw:profiles-update-all',
  profilesUpdateMeta: 'cfw:profiles-update-meta',
  profilesReorder: 'cfw:profiles-reorder',
  profilesDelete: 'cfw:profiles-delete',
  profilesDuplicate: 'cfw:profiles-duplicate',
  profilesRead: 'cfw:profiles-read',
  profilesWrite: 'cfw:profiles-write',
  profilesOpenExternal: 'cfw:profiles-open-external',
  profilesShowInFolder: 'cfw:profiles-show-in-folder',
  profilesLinkLegacy: 'cfw:profiles-link-legacy',
  profilesExport: 'cfw:profiles-export',
  serviceAction: 'cfw:service-action',
  tapAction: 'cfw:tap-action',
  getTrayStatus: 'cfw:tray-status',
  getLanIps: 'cfw:get-lan-ips',
  firewallStatus: 'cfw:firewall-status',
  firewallToggle: 'cfw:firewall-toggle',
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
export type TerminalKind = 'CMD' | 'PowerShell' | 'Windows Terminal';

export interface TapConfig {
  ip?: string;
  subnet?: string;
  gateway?: string;
}

export interface BackupExportOptions {
  passphrase?: string;
  recipient?: string;
}

export interface BackupImportOptions {
  passphrase?: string;
  identity?: string;
}

export interface CfwBridge {
  getSnapshot(): Promise<RuntimeSnapshot>;
  onSnapshotChanged(listener: (snapshot: RuntimeSnapshot) => void): () => void;
  onProtocolInstall(listener: (url: string) => void): () => void;
  getPathForFile(file: File): string;
  setSetting(key: string, value: unknown): Promise<void>;
  setLocale(locale: Locale): Promise<void>;
  settingsRead(): Promise<SettingsMap>;
  settingsPatch(patch: SettingsMap): Promise<SettingsMap>;
  settingsReset(): Promise<SettingsMap>;
  appQuit(force?: boolean): Promise<void>;
  appRelaunch(): Promise<void>;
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
  coreUpdate(tag: string): Promise<{ version: string }>;
  coreRollback(): Promise<{ version: string }>;
  coreReadLogs(maxLines: number): Promise<string[]>;
  getProfiles(): Promise<ProfileCatalog>;
  profilesDownload(url: string): Promise<ProfileCatalog>;
  profilesConvertDownload(rawUrl: string, target?: string): Promise<ProfileCatalog>;
  profilesImportFile(): Promise<ProfileCatalog | null>;
  profilesImportPath(filePath: string): Promise<ProfileCatalog>;
  profilesSelect(index: number): Promise<ProfileCatalog>;
  profilesSaveSelected(groupName: string, proxyName: string): Promise<void>;
  profilesUpdate(index: number): Promise<ProfileCatalog>;
  profilesUpdateAll(): Promise<ProfileCatalog>;
  profilesUpdateMeta(
    index: number,
    patch: { name?: string; url?: string; interval?: number; home?: string; headers?: string },
  ): Promise<ProfileCatalog>;
  profilesReorder(fromIndex: number, toIndex: number): Promise<ProfileCatalog>;
  profilesDelete(index: number): Promise<ProfileCatalog>;
  profilesDuplicate(index: number): Promise<ProfileCatalog>;
  profilesRead(time: string): Promise<string>;
  profilesWrite(time: string, content: string): Promise<void>;
  profilesOpenExternal(time: string): Promise<void>;
  profilesShowInFolder(time: string): Promise<void>;
  profilesLinkLegacy(): Promise<{ linked: boolean; target: string }>;
  profilesExport(time: string): Promise<string | null>;
  serviceAction(action: ServiceAction): Promise<void>;
  tapAction(action: 'install' | 'remove', config?: TapConfig): Promise<void>;
  getTrayStatus(): Promise<{
    created: boolean;
    iconEmpty: boolean;
    iconPath: string;
    toolTip: string;
    leftClick: 'toggle';
    doubleClick: 'show';
  }>;
  getLanIps(): Promise<string[]>;
  firewallStatus(): Promise<boolean>;
  firewallToggle(enable: boolean): Promise<boolean>;
  backupExport(options?: string | BackupExportOptions): Promise<{ path: string }>;
  backupImport(options?: string | BackupImportOptions): Promise<{ profiles: number; files: number } | null>;
  subconverterStatus(): Promise<SubconverterStatus>;
  subconverterStart(): Promise<SubconverterStatus>;
  subconverterStop(): Promise<SubconverterStatus>;
  openPath(target: 'home' | 'logs'): Promise<void>;
  openExternal(url: string): Promise<void>;
  openTerminal(options?: { terminal?: TerminalKind; admin?: boolean }): Promise<void>;
  openLoopback(): Promise<void>;
  windowControl(action: WindowAction): Promise<void>;
}

declare global {
  interface Window {
    cfw?: CfwBridge;
  }
}
