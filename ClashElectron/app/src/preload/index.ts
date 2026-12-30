import { contextBridge, ipcRenderer } from 'electron';
import { IPC, type CfwBridge, type ServiceAction, type WindowAction } from '@shared/ipc';
import type { Locale, RuntimeSnapshot, SettingsMap } from '@shared/types';

const bridge: CfwBridge = {
  getSnapshot: () => ipcRenderer.invoke(IPC.getSnapshot),
  onSnapshotChanged: (listener) => {
    const handler = (_event: unknown, snapshot: RuntimeSnapshot) => listener(snapshot);
    ipcRenderer.on(IPC.snapshotChanged, handler);
    return () => ipcRenderer.removeListener(IPC.snapshotChanged, handler);
  },
  setSetting: (key, value) => ipcRenderer.invoke(IPC.setSetting, key, value),
  setLocale: (locale: Locale) => ipcRenderer.invoke(IPC.setLocale, locale),
  settingsRead: () => ipcRenderer.invoke(IPC.settingsRead),
  settingsPatch: (patch: SettingsMap) => ipcRenderer.invoke(IPC.settingsPatch, patch),
  settingsReset: () => ipcRenderer.invoke(IPC.settingsReset),
  appQuit: (force?: boolean) => ipcRenderer.invoke(IPC.appQuit, force),
  getControllerInfo: () => ipcRenderer.invoke(IPC.getControllerInfo),
  controllerUpdate: (patch) => ipcRenderer.invoke(IPC.controllerUpdate, patch),
  mihomoRequest: (method, endpoint, body) =>
    ipcRenderer.invoke(IPC.mihomoRequest, method, endpoint, body),
  coreRestart: () => ipcRenderer.invoke(IPC.coreRestart),
  coreValidate: () => ipcRenderer.invoke(IPC.coreValidate),
  coreFlushFakeIp: () => ipcRenderer.invoke(IPC.coreFlushFakeIp),
  coreFlushDns: () => ipcRenderer.invoke(IPC.coreFlushDns),
  coreUpdateGeo: () => ipcRenderer.invoke(IPC.coreUpdateGeo),
  coreCheckLatest: () => ipcRenderer.invoke(IPC.coreCheckLatest),
  getProfiles: () => ipcRenderer.invoke(IPC.getProfiles),
  profilesDownload: (url: string) => ipcRenderer.invoke(IPC.profilesDownload, url),
  profilesConvertDownload: (rawUrl: string, target?: string) =>
    ipcRenderer.invoke(IPC.profilesConvertDownload, rawUrl, target),
  profilesImportFile: () => ipcRenderer.invoke(IPC.profilesImportFile),
  profilesImportPath: (filePath: string) => ipcRenderer.invoke(IPC.profilesImportPath, filePath),
  profilesSelect: (index: number) => ipcRenderer.invoke(IPC.profilesSelect, index),
  profilesUpdate: (index: number) => ipcRenderer.invoke(IPC.profilesUpdate, index),
  profilesUpdateAll: () => ipcRenderer.invoke(IPC.profilesUpdateAll),
  profilesUpdateMeta: (index, patch) => ipcRenderer.invoke(IPC.profilesUpdateMeta, index, patch),
  profilesReorder: (fromIndex, toIndex) =>
    ipcRenderer.invoke(IPC.profilesReorder, fromIndex, toIndex),
  profilesDelete: (index: number) => ipcRenderer.invoke(IPC.profilesDelete, index),
  profilesDuplicate: (index: number) => ipcRenderer.invoke(IPC.profilesDuplicate, index),
  profilesRead: (time: string) => ipcRenderer.invoke(IPC.profilesRead, time),
  profilesWrite: (time: string, content: string) =>
    ipcRenderer.invoke(IPC.profilesWrite, time, content),
  profilesOpenExternal: (time: string) => ipcRenderer.invoke(IPC.profilesOpenExternal, time),
  profilesExport: (time: string) => ipcRenderer.invoke(IPC.profilesExport, time),
  serviceAction: (action: ServiceAction) => ipcRenderer.invoke(IPC.serviceAction, action),
  getTrayStatus: () => ipcRenderer.invoke(IPC.getTrayStatus),
  getLanIps: () => ipcRenderer.invoke(IPC.getLanIps),
  backupExport: () => ipcRenderer.invoke(IPC.backupExport),
  backupImport: () => ipcRenderer.invoke(IPC.backupImport),
  subconverterStatus: () => ipcRenderer.invoke(IPC.subconverterStatus),
  subconverterStart: () => ipcRenderer.invoke(IPC.subconverterStart),
  subconverterStop: () => ipcRenderer.invoke(IPC.subconverterStop),
  openPath: (target) => ipcRenderer.invoke(IPC.openPath, target),
  openExternal: (url: string) => ipcRenderer.invoke(IPC.openExternal, url),
  openTerminal: () => ipcRenderer.invoke(IPC.openTerminal),
  openLoopback: () => ipcRenderer.invoke(IPC.openLoopback),
  windowControl: (action: WindowAction) => ipcRenderer.invoke(IPC.windowControl, action),
};

contextBridge.exposeInMainWorld('cfw', bridge);
