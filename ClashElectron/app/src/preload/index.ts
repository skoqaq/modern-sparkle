import { contextBridge, ipcRenderer, webUtils } from 'electron';
import {
  type CfwCapabilityBridge,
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
  type CfwBridge,
  type TapConfig,
} from '@shared/ipc';
import type { RuntimeSnapshot } from '@shared/types';

const INVOKE_CHANNELS = new Set<string>([
  IPC.getSnapshot,
  IPC.setSetting,
  IPC.setLocale,
  IPC.settingsRead,
  IPC.settingsPatch,
  IPC.settingsReset,
  IPC.appQuit,
  IPC.appRelaunch,
  IPC.getControllerInfo,
  IPC.controllerUpdate,
  IPC.mihomoRequest,
  IPC.coreRestart,
  IPC.coreValidate,
  IPC.coreFlushFakeIp,
  IPC.coreFlushDns,
  IPC.coreUpdateGeo,
  IPC.coreCheckLatest,
  IPC.coreUpdate,
  IPC.coreRollback,
  IPC.coreReadLogs,
  IPC.getProfiles,
  IPC.profilesDownload,
  IPC.profilesConvertDownload,
  IPC.profilesImportFile,
  IPC.profilesImportPath,
  IPC.profilesSelect,
  IPC.profilesSaveSelected,
  IPC.profilesUpdate,
  IPC.profilesUpdateAll,
  IPC.profilesUpdateMeta,
  IPC.profilesReorder,
  IPC.profilesDelete,
  IPC.profilesDuplicate,
  IPC.profilesRead,
  IPC.profilesWrite,
  IPC.profilesOpenExternal,
  IPC.profilesShowInFolder,
  IPC.profilesLinkLegacy,
  IPC.profilesExport,
  IPC.serviceAction,
  IPC.tapAction,
  IPC.getTrayStatus,
  IPC.dismissAlert,
  IPC.exportDiagnostics,
  IPC.getLanIps,
  IPC.firewallStatus,
  IPC.firewallToggle,
  IPC.backupExport,
  IPC.backupImport,
  IPC.subconverterStatus,
  IPC.subconverterStart,
  IPC.subconverterStop,
  IPC.openPath,
  IPC.openExternal,
  IPC.openTerminal,
  IPC.openLoopback,
  IPC.windowControl,
]);

const EVENT_CHANNELS = new Set<string>([IPC.snapshotChanged, IPC.protocolInstall]);

function invoke<T = unknown>(channel: string, ...args: unknown[]): Promise<T> {
  if (!INVOKE_CHANNELS.has(channel)) {
    return Promise.reject(new Error(`Blocked preload IPC channel: ${channel}`));
  }
  return ipcRenderer.invoke(channel, ...args) as Promise<T>;
}

function subscribe<T>(channel: string, listener: (payload: T) => void): () => void {
  if (!EVENT_CHANNELS.has(channel)) {
    throw new Error(`Blocked preload IPC event channel: ${channel}`);
  }
  const handler = (_event: unknown, payload: T) => listener(payload);
  ipcRenderer.on(channel, handler);
  return () => ipcRenderer.removeListener(channel, handler);
}

function guarded<T>(work: () => Promise<T>): Promise<T> {
  try {
    return work();
  } catch (err) {
    return Promise.reject(err);
  }
}

type ReadOnlyCapability =
  | 'getSnapshot'
  | 'onSnapshotChanged'
  | 'onProtocolInstall'
  | 'getPathForFile'
  | 'settingsRead'
  | 'getControllerInfo'
  | 'coreValidate'
  | 'coreCheckLatest'
  | 'coreReadLogs'
  | 'getProfiles'
  | 'getTrayStatus'
  | 'dismissAlert'
  | 'exportDiagnostics'
  | 'getLanIps'
  | 'firewallStatus'
  | 'subconverterStatus';

type ProfileCapability =
  | 'profilesDownload'
  | 'profilesConvertDownload'
  | 'profilesImportFile'
  | 'profilesImportPath'
  | 'profilesSelect'
  | 'profilesSaveSelected'
  | 'profilesUpdate'
  | 'profilesUpdateAll'
  | 'profilesUpdateMeta'
  | 'profilesRead'
  | 'profilesReorder'
  | 'profilesDelete'
  | 'profilesDuplicate'
  | 'profilesWrite'
  | 'profilesOpenExternal'
  | 'profilesShowInFolder'
  | 'profilesLinkLegacy'
  | 'profilesExport';

type PrivilegedCapability =
  | 'setSetting'
  | 'setLocale'
  | 'settingsPatch'
  | 'settingsReset'
  | 'appQuit'
  | 'appRelaunch'
  | 'controllerUpdate'
  | 'mihomoRequest'
  | 'coreRestart'
  | 'coreFlushFakeIp'
  | 'coreFlushDns'
  | 'coreUpdateGeo'
  | 'coreUpdate'
  | 'coreRollback'
  | 'serviceAction'
  | 'tapAction'
  | 'firewallToggle'
  | 'backupExport'
  | 'backupImport'
  | 'subconverterStart'
  | 'subconverterStop'
  | 'openPath'
  | 'openExternal'
  | 'openTerminal'
  | 'openLoopback'
  | 'windowControl';

const readOnlyBridge: Pick<CfwBridge, ReadOnlyCapability> = {
  getSnapshot: () => invoke(IPC.getSnapshot),
  onSnapshotChanged: (listener) => subscribe<RuntimeSnapshot>(IPC.snapshotChanged, listener),
  onProtocolInstall: (listener) => subscribe<string>(IPC.protocolInstall, listener),
  getPathForFile: (file: File) => {
    try {
      return webUtils.getPathForFile(file);
    } catch {
      return '';
    }
  },
  settingsRead: () => invoke(IPC.settingsRead),
  getControllerInfo: () => invoke(IPC.getControllerInfo),
  coreValidate: () => invoke(IPC.coreValidate),
  coreCheckLatest: () => invoke(IPC.coreCheckLatest),
  coreReadLogs: (maxLines: number) =>
    guarded(() => invoke(IPC.coreReadLogs, assertCoreReadLogs(maxLines))),
  getProfiles: () => invoke(IPC.getProfiles),
  getTrayStatus: () => invoke(IPC.getTrayStatus),
  dismissAlert: () => invoke(IPC.dismissAlert),
  exportDiagnostics: () => invoke(IPC.exportDiagnostics),
  getLanIps: () => invoke(IPC.getLanIps),
  firewallStatus: () => invoke(IPC.firewallStatus),
  subconverterStatus: () => invoke(IPC.subconverterStatus),
};

const profileBridge: Pick<CfwBridge, ProfileCapability> = {
  profilesDownload: (url: string) =>
    guarded(() => invoke(IPC.profilesDownload, assertSubscriptionUrl(url))),
  profilesConvertDownload: (rawUrl: string, target?: string) =>
    guarded(() =>
      invoke(
        IPC.profilesConvertDownload,
        assertSubscriptionUrl(rawUrl, 'raw subscription URL'),
        target === undefined ? 'clash' : assertConvertTarget(target),
      ),
    ),
  profilesImportFile: () => invoke(IPC.profilesImportFile),
  profilesImportPath: (filePath: string) =>
    guarded(() => invoke(IPC.profilesImportPath, assertImportPath(filePath))),
  profilesSelect: (index: number) =>
    guarded(() => invoke(IPC.profilesSelect, assertProfileIndex(index))),
  profilesSaveSelected: (groupName: string, proxyName: string) =>
    guarded(() =>
      invoke(
        IPC.profilesSaveSelected,
        assertString(groupName, 'group name', { max: 1024 }),
        assertString(proxyName, 'proxy name', { max: 1024 }),
      ),
    ),
  profilesUpdate: (index: number) =>
    guarded(() => invoke(IPC.profilesUpdate, assertProfileIndex(index))),
  profilesUpdateAll: () => invoke(IPC.profilesUpdateAll),
  profilesUpdateMeta: (index, patch) =>
    guarded(() =>
      invoke(
        IPC.profilesUpdateMeta,
        assertProfileIndex(index),
        assertProfileMetaPatch(patch),
      ),
    ),
  profilesReorder: (fromIndex, toIndex) =>
    guarded(() =>
      invoke(
        IPC.profilesReorder,
        assertProfileIndex(fromIndex, 'from index'),
        assertProfileIndex(toIndex, 'to index'),
      ),
    ),
  profilesDelete: (index: number) =>
    guarded(() => invoke(IPC.profilesDelete, assertProfileIndex(index))),
  profilesDuplicate: (index: number) =>
    guarded(() => invoke(IPC.profilesDuplicate, assertProfileIndex(index))),
  profilesRead: (time: string) =>
    guarded(() => invoke(IPC.profilesRead, assertProfileFilename(time))),
  profilesWrite: (time: string, content: string) =>
    guarded(() =>
      invoke(IPC.profilesWrite, assertProfileFilename(time), assertProfileContent(content)),
    ),
  profilesOpenExternal: (time: string) =>
    guarded(() => invoke(IPC.profilesOpenExternal, assertProfileFilename(time))),
  profilesShowInFolder: (time: string) =>
    guarded(() => invoke(IPC.profilesShowInFolder, assertProfileFilename(time))),
  profilesLinkLegacy: () => invoke(IPC.profilesLinkLegacy),
  profilesExport: (time: string) =>
    guarded(() => invoke(IPC.profilesExport, assertProfileFilename(time))),
};

const privilegedBridge: Pick<CfwBridge, PrivilegedCapability> = {
  setSetting: (key, value) =>
    guarded(() => {
      const args = assertSetSettingArgs(key, value);
      return invoke(IPC.setSetting, args.key, args.value);
    }),
  setLocale: (locale) => guarded(() => invoke(IPC.setLocale, assertLocale(locale))),
  settingsPatch: (patch) =>
    guarded(() => invoke(IPC.settingsPatch, assertSettingsPatch(patch))),
  settingsReset: () => invoke(IPC.settingsReset),
  appQuit: (force?: boolean) =>
    guarded(() => invoke(IPC.appQuit, assertAppQuitForce(force))),
  appRelaunch: () => invoke(IPC.appRelaunch),
  controllerUpdate: (patch) =>
    guarded(() => invoke(IPC.controllerUpdate, assertControllerPatch(patch))),
  mihomoRequest: <T = unknown>(
    method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE',
    endpoint: string,
    body?: unknown,
  ) =>
    guarded(() => {
      const args = assertMihomoRequestArgs(method, endpoint);
      return invoke<T>(IPC.mihomoRequest, args.method, args.endpoint, body);
    }),
  coreRestart: () => invoke(IPC.coreRestart),
  coreFlushFakeIp: () => invoke(IPC.coreFlushFakeIp),
  coreFlushDns: () => invoke(IPC.coreFlushDns),
  coreUpdateGeo: () => invoke(IPC.coreUpdateGeo),
  coreUpdate: (tag: string) =>
    guarded(() => invoke(IPC.coreUpdate, assertAppVersionTag(tag))),
  coreRollback: () => invoke(IPC.coreRollback),
  serviceAction: (action) =>
    guarded(() => invoke(IPC.serviceAction, assertServiceAction(action))),
  tapAction: (action: 'install' | 'remove', config?: TapConfig) =>
    guarded(() => {
      const args = assertTapActionArgs(action, config);
      return invoke(IPC.tapAction, args.action, args.config);
    }),
  firewallToggle: (enable: boolean) =>
    guarded(() => invoke(IPC.firewallToggle, assertFirewallEnable(enable))),
  backupExport: (options?: string | BackupExportOptions) =>
    guarded(() => invoke(IPC.backupExport, assertBackupExportOptions(options))),
  backupImport: (options?: string | BackupImportOptions) =>
    guarded(() => invoke(IPC.backupImport, assertBackupImportOptions(options))),
  subconverterStart: () => invoke(IPC.subconverterStart),
  subconverterStop: () => invoke(IPC.subconverterStop),
  openPath: (target) => guarded(() => invoke(IPC.openPath, assertOpenPathTarget(target))),
  openExternal: (url: string) =>
    guarded(() => invoke(IPC.openExternal, assertExternalUrl(url))),
  openTerminal: (options) =>
    guarded(() => invoke(IPC.openTerminal, assertTerminalOptions(options))),
  openLoopback: () => invoke(IPC.openLoopback),
  windowControl: (action) =>
    guarded(() => invoke(IPC.windowControl, assertWindowAction(action))),
};

const bridge: CfwBridge = {
  ...readOnlyBridge,
  ...profileBridge,
  ...privilegedBridge,
};

// Legacy flat surface kept for the existing renderer; frozen so capabilities
// cannot be mutated at runtime.
contextBridge.exposeInMainWorld('cfw', Object.freeze(bridge));

// Capability-scoped surface: preferred API for new renderer code.
const capabilityBridge: CfwCapabilityBridge = Object.freeze({
  readonly: Object.freeze(readOnlyBridge),
  profile: Object.freeze(profileBridge),
  privileged: Object.freeze(privilegedBridge),
});
contextBridge.exposeInMainWorld('cfwCap', capabilityBridge);
