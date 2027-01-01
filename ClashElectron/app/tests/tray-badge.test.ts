import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { describe, expect, it } from 'vitest';
import {
  renderStatusTrayPng,
  trayBadgeColor,
  trayBadgeGlyph,
  trayBadgeStateKey,
  writeStatusTrayIcon,
} from '../src/main/tray-badge';
import { CFW_TRAY_TOOLTIP, resolveTrayIconPath } from '../src/main/tray-icon';

describe('tray-badge', () => {
  it('maps core, error, TUN, proxy, and mode states to colors and badges', () => {
    expect(
      trayBadgeColor({ connected: false, hasError: false, systemProxy: true, tunEnable: true, mode: 'rule' }),
    ).toEqual([0xd3, 0x39, 0x28]);
    expect(
      trayBadgeGlyph({ connected: true, hasError: true, systemProxy: true, tunEnable: false, mode: 'global' }),
    ).toBe('!');
    expect(
      trayBadgeColor({ connected: true, hasError: false, systemProxy: false, tunEnable: true, mode: 'rule' }),
    ).toEqual([0x16, 0xa3, 0x4a]);
    expect(
      trayBadgeGlyph({ connected: true, hasError: false, systemProxy: false, tunEnable: true, mode: 'rule' }),
    ).toBe('T');
    expect(
      trayBadgeColor({ connected: true, hasError: false, systemProxy: true, tunEnable: false, mode: 'global' }),
    ).toEqual([0x34, 0x82, 0xff]);
    expect(
      trayBadgeGlyph({ connected: true, hasError: false, systemProxy: true, tunEnable: false, mode: 'global' }),
    ).toBe('G');
    expect(
      trayBadgeColor({ connected: true, hasError: false, systemProxy: false, tunEnable: false, mode: 'direct' }),
    ).toEqual([0x6b, 0x72, 0x80]);
    expect(
      trayBadgeStateKey({ connected: true, hasError: false, systemProxy: true, tunEnable: false, mode: 'rule' }),
    ).not.toBe(
      trayBadgeStateKey({ connected: true, hasError: false, systemProxy: true, tunEnable: true, mode: 'rule' }),
    );
  });

  it('renders a valid PNG and resolves it with CFW_TRAY_TOOLTIP unchanged', () => {
    const png = renderStatusTrayPng({
      connected: true,
      hasError: false,
      systemProxy: true,
      tunEnable: false,
      mode: 'rule',
    });
    expect(png.subarray(0, 8).toString('hex')).toBe('89504e470d0a1a0a');

    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-tray-badge-'));
    try {
      const out = writeStatusTrayIcon(tmp, {
        connected: true,
        hasError: false,
        systemProxy: true,
        tunEnable: false,
        mode: 'rule',
      });
      expect(fs.existsSync(out)).toBe(true);
      const resolved = resolveTrayIconPath({
        clashPath: tmp,
        bundled: [],
        systemProxy: true,
        generatedStatusIconPath: out,
      });
      expect(resolved).toBe(out);
      expect(CFW_TRAY_TOOLTIP).toBe('Clash for Windows');
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });
});
