import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import type { ProxyMode } from '@shared/types';

export interface TrayBadgeState {
  connected: boolean;
  hasError: boolean;
  systemProxy: boolean;
  tunEnable: boolean;
  mode: ProxyMode;
}

export function trayBadgeStateKey(state: TrayBadgeState): string {
  return [
    state.connected ? '1' : '0',
    state.hasError ? '1' : '0',
    state.systemProxy ? '1' : '0',
    state.tunEnable ? '1' : '0',
    state.mode,
  ].join(':');
}

export function trayBadgeColor(state: TrayBadgeState): [number, number, number] {
  if (!state.connected || state.hasError) return [0xd3, 0x39, 0x28]; // red
  if (state.tunEnable) return [0x16, 0xa3, 0x4a]; // green
  if (state.systemProxy) return [0x34, 0x82, 0xff]; // blue
  return [0x6b, 0x72, 0x80]; // gray
}

export function trayBadgeGlyph(state: TrayBadgeState): string {
  if (!state.connected || state.hasError) return '!';
  if (state.tunEnable) return 'T';
  return state.mode.slice(0, 1).toUpperCase();
}

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) {
      c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    table[i] = c >>> 0;
  }
  return table;
})();

function crc32(buf: Buffer): number {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function pngChunk(type: string, data: Buffer): Buffer {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const typeBuf = Buffer.from(type, 'ascii');
  const crcBuf = Buffer.alloc(4);
  crcBuf.writeUInt32BE(crc32(Buffer.concat([typeBuf, data])), 0);
  return Buffer.concat([len, typeBuf, data, crcBuf]);
}

function encodePng(width: number, height: number, rgba: Buffer): Buffer {
  const stride = width * 4;
  const raw = Buffer.alloc((stride + 1) * height);
  for (let y = 0; y < height; y++) {
    raw[y * (stride + 1)] = 0;
    rgba.copy(raw, y * (stride + 1) + 1, y * stride, (y + 1) * stride);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 6; // RGBA
  const sig = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
  return Buffer.concat([
    sig,
    pngChunk('IHDR', ihdr),
    pngChunk('IDAT', zlib.deflateSync(raw)),
    pngChunk('IEND', Buffer.alloc(0)),
  ]);
}

function wrapIco(size: number, png: Buffer): Buffer {
  const header = Buffer.alloc(22);
  header.writeUInt16LE(1, 2); // icon type
  header.writeUInt16LE(1, 4); // count
  header[6] = size;
  header[7] = size;
  header.writeUInt16LE(1, 10); // planes
  header.writeUInt16LE(32, 12); // bpp
  header.writeUInt32LE(png.length, 14);
  header.writeUInt32LE(22, 18);
  return Buffer.concat([header, png]);
}

function setPx(rgba: Buffer, size: number, x: number, y: number, r: number, g: number, b: number, a = 255): void {
  if (x < 0 || y < 0 || x >= size || y >= size) return;
  const i = (y * size + x) * 4;
  rgba[i] = r;
  rgba[i + 1] = g;
  rgba[i + 2] = b;
  rgba[i + 3] = a;
}

const GLYPHS: Record<string, string[]> = {
  '!': ['010', '010', '010', '000', '010'],
  T: ['111', '010', '010', '010', '010'],
  R: ['110', '101', '110', '101', '101'],
  G: ['111', '100', '101', '101', '111'],
  D: ['110', '101', '101', '101', '110'],
};

/** Render a 32x32 diamond status tray icon with a corner badge (zero native deps). */
export function renderStatusTrayPng(state: TrayBadgeState, size = 32): Buffer {
  const rgba = Buffer.alloc(size * size * 4);
  const [br, bg, bb] = trayBadgeColor(state);

  // Rounded square base
  const pad = 2;
  const rad = 6;
  for (let y = pad; y < size - pad; y++) {
    for (let x = pad; x < size - pad; x++) {
      const dx = Math.max(pad + rad - x, 0, x - (size - pad - 1 - rad));
      const dy = Math.max(pad + rad - y, 0, y - (size - pad - 1 - rad));
      if (dx * dx + dy * dy <= rad * rad) {
        setPx(rgba, size, x, y, br, bg, bb, 255);
      }
    }
  }

  // White diamond outline
  const cx = 16;
  const cy = 16;
  for (let y = 5; y <= 27; y++) {
    for (let x = 5; x <= 27; x++) {
      const dist = Math.abs(x - cx) + Math.abs(y - cy);
      if (dist >= 6.5 && dist <= 9.2) {
        setPx(rgba, size, x, y, 255, 255, 255, 255);
      }
    }
  }

  // Corner badge (bottom-right)
  const bx = 24;
  const by = 24;
  const badgeColor: [number, number, number] =
    !state.connected || state.hasError
      ? [0xd3, 0x39, 0x28]
      : state.tunEnable
        ? [0x16, 0xa3, 0x4a]
        : [0x1f, 0x29, 0x37];
  for (let y = 16; y < size; y++) {
    for (let x = 16; x < size; x++) {
      const d2 = (x - bx) * (x - bx) + (y - by) * (y - by);
      if (d2 <= 64) {
        setPx(rgba, size, x, y, 255, 255, 255, 255);
      }
      if (d2 <= 49) {
        setPx(rgba, size, x, y, badgeColor[0], badgeColor[1], badgeColor[2], 255);
      }
    }
  }

  const pattern = GLYPHS[trayBadgeGlyph(state)];
  if (pattern) {
    for (let row = 0; row < pattern.length; row++) {
      for (let col = 0; col < pattern[row].length; col++) {
        if (pattern[row][col] === '1') {
          setPx(rgba, size, bx - 1 + col, by - 2 + row, 255, 255, 255, 255);
        }
      }
    }
  }

  return encodePng(size, size, rgba);
}

let cachedKey = '';
let cachedPath = '';

export function writeStatusTrayIcon(clashPath: string, state: TrayBadgeState): string {
  const key = trayBadgeStateKey(state);
  const ext = process.platform === 'win32' ? 'ico' : 'png';
  const outPath = path.join(clashPath, `tray-status.${ext}`);
  if (key === cachedKey && cachedPath === outPath && fs.existsSync(outPath)) {
    return outPath;
  }
  const png = renderStatusTrayPng(state, 32);
  const bytes = process.platform === 'win32' ? wrapIco(32, png) : png;
  fs.mkdirSync(clashPath, { recursive: true });
  fs.writeFileSync(outPath, bytes);
  cachedKey = key;
  cachedPath = outPath;
  return outPath;
}
