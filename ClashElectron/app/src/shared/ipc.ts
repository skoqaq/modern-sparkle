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
  dismissAlert: 'cfw:dismiss-alert',
  exportDiagnostics: 'cfw:export-diagnostics',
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
  dismissAlert(): Promise<void>;
  exportDiagnostics(): Promise<{ path: string }>;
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

const CONTROL_CHARS = /[\u0000-\u001f\u007f]/;
const CONTROL_CHARS_ALLOW_NEWLINES = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/;
const MAX_PROFILE_CONTENT = 32 * 1024 * 1024;

function rejectArg(label: string): never {
  throw new Error(`Invalid IPC argument: ${label}`);
}

export function isPlainObject(value: unknown): value is Record<string, unknown> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false;
  const proto = Object.getPrototypeOf(value) as unknown;
  return proto === Object.prototype || proto === null;
}

export function assertPlainObject(
  value: unknown,
  label: string,
  allowedKeys?: ReadonlySet<string>,
): Record<string, unknown> {
  if (!isPlainObject(value)) rejectArg(label);
  if (allowedKeys) {
    for (const key of Object.keys(value)) {
      if (!allowedKeys.has(key)) rejectArg(`${label} key`);
    }
  }
  return value;
}

export function assertBoolean(value: unknown, label: string): boolean {
  if (typeof value !== 'boolean') rejectArg(label);
  return value;
}

export function assertString(
  value: unknown,
  label: string,
  opts: {
    min?: number;
    max?: number;
    allowNewlines?: boolean;
    pattern?: RegExp;
  } = {},
): string {
  if (typeof value !== 'string') rejectArg(label);
  const min = opts.min ?? 0;
  const max = opts.max ?? 8192;
  if (value.length < min || value.length > max) rejectArg(label);
  if ((opts.allowNewlines ? CONTROL_CHARS_ALLOW_NEWLINES : CONTROL_CHARS).test(value)) {
    rejectArg(label);
  }
  if (opts.pattern && !opts.pattern.test(value)) rejectArg(label);
  return value;
}

export function assertNumber(
  value: unknown,
  label: string,
  opts: { min?: number; max?: number; integer?: boolean } = {},
): number {
  if (typeof value !== 'number' || !Number.isFinite(value)) rejectArg(label);
  if (opts.integer && !Number.isInteger(value)) rejectArg(label);
  if (opts.min !== undefined && value < opts.min) rejectArg(label);
  if (opts.max !== undefined && value > opts.max) rejectArg(label);
  return value;
}

export function assertEnum<T extends string>(
  value: unknown,
  label: string,
  allowed: readonly T[],
): T {
  if (typeof value !== 'string' || !(allowed as readonly string[]).includes(value)) {
    rejectArg(label);
  }
  return value as T;
}

export function assertAppVersionTag(value: unknown): string {
  const tag = assertString(value, 'core version tag', { min: 1, max: 64 });
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(tag)) rejectArg('core version tag');
  return tag;
}

export function assertLocale(value: unknown): Locale {
  return assertEnum(value, 'locale', ['en', 'zh-CN'] as const);
}

export function assertProfileFilename(value: unknown): string {
  const name = assertString(value, 'profile filename', { min: 1, max: 255 });
  if (
    name === '.' ||
    name === '..' ||
    name.includes('/') ||
    name.includes('\\') ||
    name.includes('..') ||
    name.trim() !== name
  ) {
    rejectArg('profile filename');
  }
  return name;
}

export function assertProfileIndex(value: unknown, label = 'profile index'): number {
  return assertNumber(value, label, { min: 0, max: 1_000_000, integer: true });
}

export function assertPort(value: unknown, label = 'port', min = 1): number {
  return assertNumber(value, label, { min, max: 65535, integer: true });
}

export function assertProfileContent(value: unknown): string {
  if (typeof value !== 'string' || value.length > MAX_PROFILE_CONTENT) {
    rejectArg('profile content');
  }
  return value;
}

export function assertSubscriptionUrl(value: unknown, label = 'subscription URL'): string {
  return assertString(value, label, { min: 1, max: 8192 });
}

export function assertConvertTarget(value: unknown): string {
  return assertString(value, 'convert target', { min: 1, max: 32, pattern: /^[A-Za-z0-9_-]+$/ });
}

export function assertImportPath(value: unknown): string {
  return assertString(value, 'profile import path', { min: 1, max: 4096 });
}

export function assertProfileMetaPatch(value: unknown): {
  name?: string;
  url?: string;
  interval?: number;
  home?: string;
  headers?: string;
} {
  const patch = assertPlainObject(
    value,
    'profile metadata',
    new Set(['name', 'url', 'interval', 'home', 'headers']),
  );
  const out: {
    name?: string;
    url?: string;
    interval?: number;
    home?: string;
    headers?: string;
  } = {};
  if (patch.name !== undefined) out.name = assertString(patch.name, 'profile name', { max: 1024 });
  if (patch.url !== undefined) out.url = assertString(patch.url, 'profile URL', { max: 8192 });
  if (patch.home !== undefined) out.home = assertString(patch.home, 'profile home', { max: 8192 });
  if (patch.interval !== undefined) {
    out.interval = assertNumber(patch.interval, 'profile interval', { min: 0, max: 1_000_000_000 });
  }
  if (patch.headers !== undefined) {
    out.headers = assertString(patch.headers, 'profile headers', {
      max: 64 * 1024,
      allowNewlines: true,
    });
  }
  return out;
}

export function assertSetSettingArgs(
  key: unknown,
  value: unknown,
): { key: string; value: unknown } {
  const k = assertString(key, 'setting key', { min: 1, max: 64 });
  const BOOLEAN_KEYS = new Set([
    'allowLan',
    'ipv6',
    'systemProxy',
    'randomPort',
    'closeToTray',
    'silentStart',
    'lightweightMode',
    'tunEnable',
    'mixinEnable',
    'autoLaunch',
    'dark',
    'hideTrayIcon',
  ]);
  if (BOOLEAN_KEYS.has(k)) {
    return { key: k, value: assertBoolean(value, `setting ${k}`) };
  }
  if (k === 'proxyType') return { key: k, value: assertEnum(value, 'proxy type', ['http', 'pac'] as const) };
  if (k === 'themeMode') {
    return { key: k, value: assertEnum(value, 'theme mode', ['light', 'dark', 'red', 'system'] as const) };
  }
  if (k === 'mode') return { key: k, value: assertEnum(value, 'mode', ['rule', 'global', 'direct'] as const) };
  if (k === 'logLevel') {
    return {
      key: k,
      value: assertEnum(value, 'log level', ['silent', 'error', 'warning', 'info', 'debug'] as const),
    };
  }
  if (k === 'port') return { key: k, value: assertPort(value, 'mixed port', 0) };
  rejectArg('setting key');
}

export function assertSettingsPatch(value: unknown): SettingsMap {
  const patch = assertPlainObject(value, 'settings patch');
  for (const key of Object.keys(patch)) {
    if (key === '__proto__' || key === 'constructor' || key === 'prototype' || key.length > 128) {
      rejectArg('settings patch key');
    }
  }
  return patch as SettingsMap;
}

export function assertAppQuitForce(value: unknown): boolean {
  return value === undefined ? false : assertBoolean(value, 'force quit');
}

export function assertControllerPatch(value: unknown): { host: string; port: number; secret: string } {
  const patch = assertPlainObject(value, 'controller patch', new Set(['host', 'port', 'secret']));
  const host = assertString(patch.host, 'controller host', {
    max: 255,
    pattern: /^[A-Za-z0-9.:\[\]\s-]*$/,
  }).trim();
  if (/\s/.test(host)) rejectArg('controller host');
  let normalizedHost = host === '' ? '127.0.0.1' : host;
  // only loopback controller listeners are supported by ownership verification
  const loopbackV4 = /^127(?:\.\d{1,3}){3}$/.test(normalizedHost);
  if (/^(?:localhost|\[::1\]|::1)$/i.test(normalizedHost)) {
    if (/^(?:\[::1\]|::1)$/i.test(normalizedHost)) normalizedHost = '[::1]';
  } else if (!loopbackV4) {
    rejectArg('controller host');
  }
  const port = assertPort(patch.port, 'controller port', 1);
  const secret =
    patch.secret === undefined
      ? ''
      : assertString(patch.secret, 'controller secret', { max: 4096 });
  return { host: normalizedHost, port, secret };
}

export function assertMihomoRequestArgs(
  method: unknown,
  endpoint: unknown,
): { method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE'; endpoint: string } {
  const safeMethod = assertEnum(method, 'mihomo method', ['GET', 'POST', 'PUT', 'PATCH', 'DELETE'] as const);
  const safeEndpoint = assertString(endpoint, 'mihomo endpoint', { min: 1, max: 2048 });
  return { method: safeMethod, endpoint: safeEndpoint };
}

export function assertCoreReadLogs(value: unknown): number {
  const lines = assertNumber(value, 'log line count', { min: 0, max: Number.MAX_SAFE_INTEGER });
  return Math.min(100000, Math.floor(lines));
}

export function assertServiceAction(value: unknown): ServiceAction {
  return assertEnum(value, 'service action', [
    'install',
    'reinstall',
    'uninstall',
    'start',
    'stop',
  ] as const);
}

export function assertWindowAction(value: unknown): WindowAction {
  return assertEnum(value, 'window action', ['minimize', 'maximize', 'close', 'pin'] as const);
}

export function assertTerminalOptions(
  value: unknown,
): { terminal?: TerminalKind; admin?: boolean } | undefined {
  if (value === undefined) return undefined;
  const opts = assertPlainObject(value, 'terminal options', new Set(['terminal', 'admin']));
  const out: { terminal?: TerminalKind; admin?: boolean } = {};
  if (opts.terminal !== undefined) {
    out.terminal = assertEnum(opts.terminal, 'terminal kind', [
      'CMD',
      'PowerShell',
      'Windows Terminal',
    ] as const);
  }
  if (opts.admin !== undefined) out.admin = assertBoolean(opts.admin, 'terminal admin');
  return out;
}

export function assertTapActionArgs(
  action: unknown,
  config: unknown,
): { action: 'install' | 'remove'; config: TapConfig } {
  const safeAction = assertEnum(action, 'tap action', ['install', 'remove'] as const);
  if (config === undefined) return { action: safeAction, config: {} };
  const raw = assertPlainObject(config, 'tap config', new Set(['ip', 'subnet', 'gateway']));
  const safeConfig: TapConfig = {};
  for (const key of ['ip', 'subnet', 'gateway'] as const) {
    const value = raw[key];
    if (value === undefined) continue;
    safeConfig[key] = assertString(value, `tap ${key}`, {
      max: 64,
      pattern: /^[0-9a-fA-F:.]*$/,
    });
  }
  return { action: safeAction, config: safeConfig };
}

export function assertFirewallEnable(value: unknown): boolean {
  return assertBoolean(value, 'firewall enable');
}

export function assertBackupExportOptions(
  value: unknown,
): string | BackupExportOptions | undefined {
  if (value === undefined) return undefined;
  if (typeof value === 'string') {
    if (value.length > 4096) rejectArg('backup passphrase');
    return value;
  }
  const opts = assertPlainObject(value, 'backup export options', new Set(['passphrase', 'recipient']));
  const out: BackupExportOptions = {};
  if (opts.passphrase !== undefined) {
    if (typeof opts.passphrase !== 'string' || opts.passphrase.length > 4096) {
      rejectArg('backup passphrase');
    }
    out.passphrase = opts.passphrase;
  }
  if (opts.recipient !== undefined) {
    const recipient = assertString(opts.recipient, 'backup recipient', { max: 4096 });
    out.recipient = recipient;
  }
  if (out.passphrase && out.recipient?.trim()) rejectArg('backup options');
  return out;
}

export function assertBackupImportOptions(
  value: unknown,
): string | BackupImportOptions | undefined {
  if (value === undefined) return undefined;
  if (typeof value === 'string') {
    if (value.length > 4096) rejectArg('backup passphrase');
    return value;
  }
  const opts = assertPlainObject(value, 'backup import options', new Set(['passphrase', 'identity']));
  const out: BackupImportOptions = {};
  if (opts.passphrase !== undefined) {
    if (typeof opts.passphrase !== 'string' || opts.passphrase.length > 4096) {
      rejectArg('backup passphrase');
    }
    out.passphrase = opts.passphrase;
  }
  if (opts.identity !== undefined) {
    if (
      typeof opts.identity !== 'string' ||
      opts.identity.length > 65536 ||
      opts.identity.includes('\u0000')
    ) {
      rejectArg('backup identity');
    }
    out.identity = opts.identity;
  }
  if (out.passphrase && out.identity?.trim()) rejectArg('backup options');
  return out;
}

export function assertExternalUrl(value: unknown): string {
  const raw = assertString(value, 'external URL', { min: 1, max: 8192 });
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch {
    rejectArg('external URL');
  }
  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
    rejectArg('external URL scheme');
  }
  if (parsed.username || parsed.password) rejectArg('external URL credentials');
  return parsed.toString();
}

export function assertOpenPathTarget(value: unknown): 'home' | 'logs' {
  return assertEnum(value, 'open path target', ['home', 'logs'] as const);
}

// ---------------------------------------------------------------------------
// Capability-scoped bridge namespaces (window.cfwCap).
//
// window.cfw is the legacy full-capability flat bridge kept for backwards
// compatibility with the existing renderer. New renderer code should prefer
// window.cfwCap.{readonly,profile,privileged}; this lets a future phase drop
// individual capabilities from the flat surface without touching call sites.
// ---------------------------------------------------------------------------

export type ReadonlyBridge = Pick<
  CfwBridge,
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
  | 'getLanIps'
  | 'firewallStatus'
  | 'subconverterStatus'
>;

export type ProfileBridge = Pick<
  CfwBridge,
  | 'profilesDownload'
  | 'profilesConvertDownload'
  | 'profilesImportFile'
  | 'profilesImportPath'
  | 'profilesSelect'
  | 'profilesSaveSelected'
  | 'profilesUpdate'
  | 'profilesUpdateAll'
  | 'profilesUpdateMeta'
  | 'profilesReorder'
  | 'profilesDelete'
  | 'profilesDuplicate'
  | 'profilesRead'
  | 'profilesWrite'
  | 'profilesOpenExternal'
  | 'profilesShowInFolder'
  | 'profilesLinkLegacy'
  | 'profilesExport'
>;

export type PrivilegedBridge = Pick<
  CfwBridge,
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
  | 'windowControl'
>;

export interface CfwCapabilityBridge {
  readonly: ReadonlyBridge;
  profile: ProfileBridge;
  privileged: PrivilegedBridge;
}

declare global {
  interface Window {
    /** Legacy flat bridge: full capability surface. Frozen by the preload. */
    cfw?: CfwBridge;
    /** Capability-scoped bridge; preferred over window.cfw for new code. */
    cfwCap?: CfwCapabilityBridge;
  }
}
