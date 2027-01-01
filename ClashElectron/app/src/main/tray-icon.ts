import fs from 'node:fs';
import path from 'node:path';
import type { ProxyMode } from '@shared/types';

/** CFW 0.20.21 tray tooltip; independent of window-title branding. */
export const CFW_TRAY_TOOLTIP = 'Clash for Windows';

/** User overlay vs CFW 0.20.21 show-only / no double-click. */
export const TRAY_LEFT_CLICK: 'toggle' = 'toggle';
export const TRAY_DOUBLE_CLICK: 'show' = 'show';

/** Gitignored tree populated by `tools/sync-cfw-tray-assets.ps1`. */
export function cfwLocalTrayDir(appAssetRoot: string): string {
  return path.join(appAssetRoot, 'assets', 'cfw-tray-local');
}

function modeOverlayName(connected: boolean, mode: ProxyMode): string {
  const phase = connected ? 'on' : 'off';
  return `${phase}_${mode}.png`;
}

/** Select tray image path: custom ICO, optional CFW mode PNG, local/reference ICO, then bundled. */
export function resolveTrayIconPath(opts: {
  clashPath: string;
  bundled: string[];
  systemProxy: boolean;
  iconDefault?: unknown;
  iconSystemProxy?: unknown;
  appAssetRoot?: string;
  useModeIcons?: boolean;
  mode?: ProxyMode;
  connected?: boolean;
  generatedStatusIconPath?: string;
}): string {
  const bundled = opts.bundled.find((p) => p && fs.existsSync(p)) || '';
  const pick = (raw: unknown): string => {
    if (typeof raw !== 'string' || !raw.trim()) return '';
    const trimmed = raw.trim();
    const resolved = path.isAbsolute(trimmed)
      ? path.normalize(trimmed)
      : path.normalize(path.join(opts.clashPath, trimmed));
    if (!resolved.toLowerCase().endsWith('.ico')) return '';
    const rel = path.relative(opts.clashPath, resolved);
    if (!path.isAbsolute(trimmed) && (rel.startsWith('..') || path.isAbsolute(rel))) return '';
    return fs.existsSync(resolved) ? resolved : '';
  };
  const custom = opts.systemProxy ? pick(opts.iconSystemProxy) : pick(opts.iconDefault);
  if (custom) return custom;

  const root = opts.appAssetRoot ? cfwLocalTrayDir(opts.appAssetRoot) : '';
  if (opts.useModeIcons && root && opts.mode) {
    const overlay = path.join(root, 'tray', 'win', modeOverlayName(opts.connected === true, opts.mode));
    if (fs.existsSync(overlay)) return overlay;
  }
  if (opts.generatedStatusIconPath && fs.existsSync(opts.generatedStatusIconPath)) {
    return opts.generatedStatusIconPath;
  }
  if (root) {
    for (const candidate of [
      path.join(root, 'tray', 'win', 'tray_normal.ico'),
      path.join(root, 'tray_normal.ico'),
    ]) {
      if (fs.existsSync(candidate)) return candidate;
    }
  }
  return bundled;
}
