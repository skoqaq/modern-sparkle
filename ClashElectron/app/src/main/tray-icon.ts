import fs from 'node:fs';
import path from 'node:path';

/** CFW 0.20.21 tray tooltip; independent of window-title branding. */
export const CFW_TRAY_TOOLTIP = 'Clash for Windows';

/** Select an existing .ico; never resample bundled app.ico. Mode overlays are NEEDS_CONFIRM. */
export function resolveTrayIconPath(opts: {
  clashPath: string;
  bundled: string[];
  systemProxy: boolean;
  iconDefault?: unknown;
  iconSystemProxy?: unknown;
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
  return custom || bundled;
}
