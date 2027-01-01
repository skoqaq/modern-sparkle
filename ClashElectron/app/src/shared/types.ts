export type AppEdition = 'Classic' | 'MIUIX';

export type Locale = 'en' | 'zh-CN';

export type ThemeMode = 'light' | 'dark' | 'red' | 'system';

export type ProxyType = 'http' | 'pac';

export type CoreMode = 'service' | 'local';

export type ProxyMode = 'rule' | 'global' | 'direct';

export type ServiceState =
  | 'not_installed'
  | 'probe_failed'
  | 'stopped'
  | 'start_pending'
  | 'running'
  | 'stop_pending';

export interface SubscriptionUserinfo {
  upload?: number;
  download?: number;
  total?: number;
  expire?: number;
}

export interface ProfileItem {
  time: string;
  name: string;
  url?: string;
  selected?: Array<{ name: string; now: string }>;
  interval?: number;
  /** UNIX cron (5-field); optional scheduled refresh alongside interval. */
  cron?: string;
  home?: string;
  headers?: string;
  subInfo?: SubscriptionUserinfo;
}

export interface ProfileCatalog {
  files: ProfileItem[];
  index: number;
  [key: string]: unknown;
}

export interface ControllerInfo {
  host: string;
  port: number;
  secret: string;
  baseUrl: string;
  wsBaseUrl: string;
}

export interface SubconverterStatus {
  available: boolean;
  running: boolean;
  url: string;
  dir: string;
}

export interface RuntimeAlert {
  code: 'core' | 'tun' | 'port' | 'subscription';
  summary: string;
  detail?: string;
  timestamp: number;
}

export interface RuntimeSnapshot {
  edition: AppEdition;
  locale: Locale;
  version: string;
  coreVersion: string;
  connected: boolean;
  coreStarting?: boolean;
  lastAlert?: RuntimeAlert | null;
  mode: CoreMode;
  proxyMode: ProxyMode;
  proxyType: ProxyType;
  serviceState: ServiceState;
  serviceNeedUpdate: boolean;
  coreCanRollback: boolean;
  isIsolatedHome: boolean;
  clashPath: string;
  profilesPath: string;
  port: number;
  randomPort: boolean;
  allowLan: boolean;
  ipv6: boolean;
  logLevel: string;
  systemProxy: boolean;
  tunEnable: boolean;
  mixinEnable: boolean;
  autoLaunch: boolean;
  closeToTray: boolean;
  silentStart: boolean;
  lightweightMode: boolean;
  dark: boolean;
  themeMode: ThemeMode;
  uploadRate: number;
  downloadRate: number;
  uptimeSeconds: number;
}

export interface BackupManifest {
  app: 'cfw-backup' | 'clashmodern' | 'clashnative' | 'clashelectron';
  source?: 'clashmodern' | 'clashnative' | 'clashelectron';
  format: 1;
  created?: string;
  profiles: number;
}

export interface MihomoProxyItem {
  name: string;
  type: string;
  now?: string;
  all?: string[];
  udp?: boolean;
  history?: Array<{ time?: string; delay?: number }>;
}

export interface MihomoProxyProvider {
  name: string;
  type?: string;
  vehicleType?: string;
  updatedAt?: string;
  proxies?: MihomoProxyItem[];
  subscriptionInfo?: {
    Upload?: number;
    Download?: number;
    Total?: number;
    Expire?: number;
  };
}

export interface MihomoRule {
  type: string;
  payload: string;
  proxy: string;
}

export interface MihomoRuleProvider {
  name: string;
  type?: string;
  behavior?: string;
  ruleCount?: number;
  updatedAt?: string;
}

export interface MihomoConnection {
  id: string;
  metadata: {
    network?: string;
    type?: string;
    sourceIP?: string;
    destinationIP?: string;
    sourcePort?: string;
    destinationPort?: string;
    host?: string;
    process?: string;
    processPath?: string;
  };
  upload: number;
  download: number;
  start: string;
  chains: string[];
  rule: string;
  rulePayload: string;
}

export interface MihomoLogEntry {
  type: string;
  payload: string;
  time: string;
}

export type SettingsMap = Record<string, unknown>;
