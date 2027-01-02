import fs from 'node:fs';
import { Menu, Tray, nativeImage, type MenuItemConstructorOptions } from 'electron';
import { translate } from '@shared/i18n';
import type { Locale, ProxyMode } from '@shared/types';
import { CFW_TRAY_TOOLTIP, TRAY_DOUBLE_CLICK, TRAY_LEFT_CLICK } from './tray-icon';

export interface TrayProxyGroup {
  name: string;
  now: string;
  all: string[];
}

export interface TrayRenderState {
  locale: Locale;
  mode: ProxyMode;
  systemProxy: boolean;
  tunEnable: boolean;
  mixinEnable: boolean;
  connected: boolean;
  proxyGroupsStyle: 'flat' | 'submenu' | 'hide';
  groups: TrayProxyGroup[];
  iconPath: string;
  iconStateKey?: string;
  toolTip: string;
}

export interface TrayCallbacks {
  /** User-required: left click toggles visibility (CFW 0.20.21 was show-only). */
  onToggleWindow(): void;
  /** User-required: double-click always shows (CFW 0.20.21 had no listener). */
  onShowWindow(): void;
  onMode(mode: ProxyMode): void;
  onToggleProxy(): void;
  onToggleTun(): void;
  onToggleMixin(): void;
  onSelectProxy(groupName: string, proxyName: string): void;
  onCloseAllConnections(): void;
  onToggleDevTools(): void;
  onMoveToNearestMonitor(): void;
  onRestart(): void;
  onForceQuit(): void;
  onQuit(): void;
}

export interface TrayStatus {
  created: boolean;
  iconEmpty: boolean;
  iconPath: string;
  toolTip: string;
  leftClick: typeof TRAY_LEFT_CLICK;
  doubleClick: typeof TRAY_DOUBLE_CLICK;
}

export { resolveTrayIconPath } from './tray-icon';

function escapeMenuLabel(label: string): string {
  return label.replace(/&/g, '&&');
}

export class AppTray {
  private tray: Tray | null = null;
  private contextMenu: Menu | null = null;
  private lastIconStateKey = '';
  private status: TrayStatus = {
    created: false,
    iconEmpty: true,
    iconPath: '',
    toolTip: '',
    leftClick: TRAY_LEFT_CLICK,
    doubleClick: TRAY_DOUBLE_CLICK,
  };

  constructor(private readonly callbacks: TrayCallbacks) {}

  init(candidates: string[], _brandTitle: string, state: TrayRenderState): void {
    const found = candidates.find((p) => p && fs.existsSync(p)) || '';
    const image = found ? nativeImage.createFromPath(found) : nativeImage.createEmpty();
    const empty = image.isEmpty();
    this.tray = found && process.platform === 'win32' ? new Tray(found) : new Tray(image);
    this.tray.setToolTip(state.toolTip || CFW_TRAY_TOOLTIP);
    this.tray.on('click', () => {
      if (TRAY_LEFT_CLICK === 'toggle') this.callbacks.onToggleWindow();
      else this.callbacks.onShowWindow();
    });
    this.tray.on('double-click', () => {
      if (TRAY_DOUBLE_CLICK === 'show') this.callbacks.onShowWindow();
    });
    this.status = {
      created: true,
      iconEmpty: empty,
      iconPath: found,
      toolTip: state.toolTip || CFW_TRAY_TOOLTIP,
      leftClick: TRAY_LEFT_CLICK,
      doubleClick: TRAY_DOUBLE_CLICK,
    };
    this.applyIcon(state.iconPath || found, state.iconStateKey);
    this.refresh(state);
  }

  applyIcon(iconPath: string, stateKey?: string): void {
    if (!this.tray || !iconPath) return;
    if (stateKey !== undefined) {
      if (iconPath === this.status.iconPath && stateKey === this.lastIconStateKey) return;
    } else if (iconPath === this.status.iconPath) {
      return;
    }
    if (!fs.existsSync(iconPath)) return;
    if (process.platform === 'win32') {
      this.tray.setImage(iconPath);
    } else {
      this.tray.setImage(nativeImage.createFromPath(iconPath));
    }
    this.status.iconPath = iconPath;
    if (stateKey !== undefined) this.lastIconStateKey = stateKey;
    this.status.iconEmpty = false;
  }

  getStatus(): TrayStatus {
    return { ...this.status };
  }

  private buildMenu(state: TrayRenderState): Menu {
    const t = (k: string) => translate(k, state.locale);
    const groupItems: MenuItemConstructorOptions[] = state.groups.map((g) => ({
      label: escapeMenuLabel(g.name),
      submenu: g.all.map((proxyName) => ({
        label: escapeMenuLabel(proxyName),
        type: 'radio',
        checked: proxyName === g.now,
        click: () => this.callbacks.onSelectProxy(g.name, proxyName),
      })),
    }));

    let groupSection: MenuItemConstructorOptions[] = [];
    if (state.proxyGroupsStyle !== 'hide' && groupItems.length > 0) {
      if (state.proxyGroupsStyle === 'submenu') {
        groupSection = [{ label: t('Proxy Groups'), submenu: groupItems }, { type: 'separator' }];
      } else {
        groupSection = [
          { label: t('Proxy Groups'), enabled: false },
          ...groupItems,
          { type: 'separator' },
        ];
      }
    }

    const template: MenuItemConstructorOptions[] = [
      { label: t('Dashboard'), click: () => this.callbacks.onShowWindow() },
      { type: 'separator' },
      {
        label: t('System Proxy'),
        type: 'checkbox',
        checked: state.systemProxy,
        enabled: state.connected,
        click: () => this.callbacks.onToggleProxy(),
      },
      {
        label: t('TUN Mode'),
        type: 'checkbox',
        checked: state.tunEnable,
        enabled: state.connected,
        click: () => this.callbacks.onToggleTun(),
      },
      {
        label: t('Mixin'),
        type: 'checkbox',
        checked: state.mixinEnable,
        enabled: state.connected,
        click: () => this.callbacks.onToggleMixin(),
      },
      { type: 'separator' },
      { label: t('Proxy Mode'), enabled: false },
      {
        label: t('Global'),
        type: 'radio',
        checked: state.mode === 'global',
        enabled: state.connected,
        click: () => this.callbacks.onMode('global'),
      },
      {
        label: t('Rule'),
        type: 'radio',
        checked: state.mode === 'rule',
        enabled: state.connected,
        click: () => this.callbacks.onMode('rule'),
      },
      {
        label: t('Direct'),
        type: 'radio',
        checked: state.mode === 'direct',
        enabled: state.connected,
        click: () => this.callbacks.onMode('direct'),
      },
      { type: 'separator' },
      ...groupSection,
      { label: t('Connections'), enabled: false },
      {
        label: t('Close All'),
        enabled: state.connected,
        click: () => this.callbacks.onCloseAllConnections(),
      },
      { type: 'separator' },
      {
        label: t('More'),
        submenu: [
          { label: t('Toggle DevTools'), click: () => this.callbacks.onToggleDevTools() },
          {
            label: t('Move Dashboard To Nearest Monitor'),
            click: () => this.callbacks.onMoveToNearestMonitor(),
          },
          { label: t('Restart'), click: () => this.callbacks.onRestart() },
          { label: t('Force Quit'), click: () => this.callbacks.onForceQuit() },
        ],
      },
      { type: 'separator' },
      {
        label: t('Quit'),
        click: () => this.callbacks.onQuit(),
      },
    ];
    return Menu.buildFromTemplate(template);
  }

  refresh(state: TrayRenderState): void {
    if (!this.tray) return;
    // Use the OS-managed context menu on every platform. Building a menu inside
    // an async right-click handler (popUpContextMenu) left the native popup
    // without a retained JS owner and click handlers did not fire reliably on
    // Windows. setContextMenu keeps the menu and its callbacks alive until the
    // next refresh.
    const menu = this.buildMenu(state);
    if (this.contextMenu !== menu) {
      this.contextMenu = menu;
      this.tray.setContextMenu(menu);
    }
    const tip = state.toolTip || CFW_TRAY_TOOLTIP;
    this.tray.setToolTip(tip);
    this.status.toolTip = tip;
    this.applyIcon(state.iconPath, state.iconStateKey);
  }

  dispose(): void {
    this.tray?.destroy();
    this.tray = null;
    this.contextMenu = null;
    this.lastIconStateKey = '';
    this.status = {
      created: false,
      iconEmpty: true,
      iconPath: '',
      toolTip: '',
      leftClick: TRAY_LEFT_CLICK,
      doubleClick: TRAY_DOUBLE_CLICK,
    };
  }
}
