import fs from 'node:fs';
import { Menu, Tray, nativeImage } from 'electron';
import { translate } from '@shared/i18n';
import type { Locale, ProxyMode } from '@shared/types';

export interface TrayCallbacks {
  onToggleWindow(): void;
  onMode(mode: ProxyMode): void;
  onToggleProxy(): void;
  onQuit(): void;
}

export interface TrayStatus {
  created: boolean;
  iconEmpty: boolean;
  iconPath: string;
}

export class AppTray {
  private tray: Tray | null = null;
  private status: TrayStatus = { created: false, iconEmpty: true, iconPath: '' };

  constructor(private readonly callbacks: TrayCallbacks) {}

  init(candidates: string[], locale: Locale, mode: ProxyMode, systemProxy: boolean): void {
    const found = candidates.find((p) => p && fs.existsSync(p)) || '';
    const image = found ? nativeImage.createFromPath(found) : nativeImage.createEmpty();
    const empty = image.isEmpty();
    this.tray = new Tray(image);
    this.tray.setToolTip('CFW Mihomo');
    this.tray.on('click', () => this.callbacks.onToggleWindow());
    this.status = { created: true, iconEmpty: empty, iconPath: found };
    this.refresh(locale, mode, systemProxy);
  }

  getStatus(): TrayStatus {
    return { ...this.status };
  }

  refresh(locale: Locale, mode: ProxyMode, systemProxy: boolean): void {
    if (!this.tray) return;
    const t = (k: string) => translate(k, locale);
    const menu = Menu.buildFromTemplate([
      { label: t('Show/Hide'), click: () => this.callbacks.onToggleWindow() },
      { type: 'separator' },
      { label: t('Rule'), type: 'radio', checked: mode === 'rule', click: () => this.callbacks.onMode('rule') },
      { label: t('Global'), type: 'radio', checked: mode === 'global', click: () => this.callbacks.onMode('global') },
      { label: t('Direct'), type: 'radio', checked: mode === 'direct', click: () => this.callbacks.onMode('direct') },
      { type: 'separator' },
      { label: t('System Proxy'), type: 'checkbox', checked: systemProxy, click: () => this.callbacks.onToggleProxy() },
      { type: 'separator' },
      { label: t('Quit'), click: () => this.callbacks.onQuit() },
    ]);
    this.tray.setContextMenu(menu);
  }

  dispose(): void {
    this.tray?.destroy();
    this.tray = null;
    this.status = { created: false, iconEmpty: true, iconPath: '' };
  }
}
