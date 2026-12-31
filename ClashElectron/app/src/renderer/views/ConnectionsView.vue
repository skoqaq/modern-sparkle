<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import { RE2JS } from 're2js';
import type { MihomoConnection } from '@shared/types';
import { formatBytes, formatSpeed, useAppStore } from '../stores/app';

const ROW_HEIGHT = 56;

const app = useAppStore();
const connections = ref<MihomoConnection[]>([]);
const uploadTotal = ref(0);
const downloadTotal = ref(0);
const searchInput = ref('');
const query = ref('');
const sortBy = ref<'ulSpeed' | 'dlSpeed' | 'upload' | 'download' | 'time' | 'host'>('time');
const reverse = ref(false);
const paused = ref(false);
const selected = ref<MihomoConnection | null>(null);
const speeds = ref<Record<string, { up: number; down: number }>>({});

const listRef = ref<HTMLElement | null>(null);
const scrollTop = ref(0);
const viewportHeight = ref(500);
let resizeObserver: ResizeObserver | null = null;
let searchTimer = 0;

let prevBytes = new Map<string, { up: number; down: number }>();
let prevTs = Date.now();
let ws: WebSocket | null = null;
let disposed = false;
let reconnectTimer = 0;
const searchCache = new WeakMap<MihomoConnection, { text: string; lower: string }>();

function flattenValues(input: unknown): string {
  if (input === null || input === undefined) return '';
  if (typeof input !== 'object') return String(input);
  return Object.values(input as Record<string, unknown>)
    .map(flattenValues)
    .join('\n');
}

function hostOf(c: MihomoConnection): string {
  return c.metadata.host || c.metadata.destinationIP || '-';
}

function protoOf(c: MihomoConnection): string {
  const t = (c.metadata.type || '').toUpperCase();
  if (t.includes('HTTPS')) return 'HTTPS';
  if (t.includes('HTTP')) return 'HTTP';
  const port = String(c.metadata.destinationPort || '');
  if (port === '443') return 'HTTPS';
  if (port === '80') return 'HTTP';
  return c.metadata.type || '';
}

function relativeTime(iso: string): string {
  const ms = Date.parse(iso);
  if (!Number.isFinite(ms)) return '';
  const diffSec = Math.max(0, Math.floor((Date.now() - ms) / 1000));
  if (diffSec < 60) return app.t('Just now');
  const mins = Math.floor(diffSec / 60);
  if (mins < 60) return `${mins} ${app.t('min ago')}`;
  const hrs = Math.floor(mins / 60);
  if (hrs < 24) return `${hrs} ${app.t('hr ago')}`;
  return `${Math.floor(hrs / 24)} ${app.t('d ago')}`;
}

function formatChain(chains: string[]): string {
  if (!chains || chains.length === 0) return '';
  const mode = app.settings.chainDisplayType || 'first';
  if (mode === 'all') return chains.join(' → ');
  if (mode === 'last') return chains[chains.length - 1] ?? '';
  return chains[0] ?? '';
}

function disconnect() {
  if (ws) {
    ws.close();
    ws = null;
  }
}

function connect() {
  disconnect();
  const c = app.controller;
  if (!c.port) return;
  const token = c.secret ? `?token=${encodeURIComponent(c.secret)}` : '';
  try {
    ws = new WebSocket(`${c.wsBaseUrl}/connections${token}`);
    ws.onmessage = (ev) => {
      if (paused.value) return;
      try {
        const data = JSON.parse(String(ev.data)) as {
          connections?: MihomoConnection[];
          uploadTotal?: number;
          downloadTotal?: number;
        };
        const now = Date.now();
        const dt = Math.max(0.2, (now - prevTs) / 1000);
        const list = data.connections ?? [];
        const nextBytes = new Map<string, { up: number; down: number }>();
        const nextSpeeds: Record<string, { up: number; down: number }> = {};
        for (const item of list) {
          const prev = prevBytes.get(item.id);
          nextSpeeds[item.id] = {
            up: prev ? Math.max(0, Math.round((item.upload - prev.up) / dt)) : 0,
            down: prev ? Math.max(0, Math.round((item.download - prev.down) / dt)) : 0,
          };
          nextBytes.set(item.id, { up: item.upload, down: item.download });
        }
        prevBytes = nextBytes;
        prevTs = now;
        speeds.value = nextSpeeds;
        connections.value = list;
        uploadTotal.value = data.uploadTotal ?? 0;
        downloadTotal.value = data.downloadTotal ?? 0;
      } catch {
        // ignore
      }
    };
    ws.onerror = () => {
      ws?.close();
    };
    ws.onclose = () => {
      if (disposed) return;
      window.clearTimeout(reconnectTimer);
      reconnectTimer = window.setTimeout(() => {
        if (!disposed) connect();
      }, 3000);
    };
  } catch {
    // ignore
  }
}

watch(searchInput, (val) => {
  window.clearTimeout(searchTimer);
  searchTimer = window.setTimeout(() => {
    query.value = val;
    scrollTop.value = 0;
    if (listRef.value) listRef.value.scrollTop = 0;
  }, 100);
});

const filtered = computed(() => {
  const q = query.value.trim();
  let list = [...connections.value];

  if (q) {
    const word = q.toLowerCase();
    let pattern: ReturnType<typeof RE2JS.compile> | null = null;
    if (/[.*+?^$()[\]{}|\\]/.test(q)) {
      try {
        pattern = RE2JS.compile(q, RE2JS.CASE_INSENSITIVE);
      } catch {
        pattern = null;
      }
    }
    list = list.filter((row) => {
      let entry = searchCache.get(row);
      if (!entry) {
        const text = flattenValues(row);
        entry = { text, lower: text.toLowerCase() };
        searchCache.set(row, entry);
      }
      return pattern ? pattern.matcher(entry.text).find() : entry.lower.includes(word);
    });
  }

  if (sortBy.value === 'download') list.sort((a, b) => b.download - a.download);
  else if (sortBy.value === 'upload') list.sort((a, b) => b.upload - a.upload);
  else if (sortBy.value === 'dlSpeed')
    list.sort((a, b) => (speeds.value[b.id]?.down ?? 0) - (speeds.value[a.id]?.down ?? 0));
  else if (sortBy.value === 'ulSpeed')
    list.sort((a, b) => (speeds.value[b.id]?.up ?? 0) - (speeds.value[a.id]?.up ?? 0));
  else if (sortBy.value === 'host') list.sort((a, b) => hostOf(a).localeCompare(hostOf(b)));
  else list.sort((a, b) => b.start.localeCompare(a.start));

  if (reverse.value) list.reverse();
  return list;
});

const firstRow = computed(() =>
  Math.max(0, Math.min(Math.max(0, filtered.value.length - 1), Math.floor(scrollTop.value / ROW_HEIGHT) - 5)),
);

const visibleRows = computed(() => {
  const count = Math.ceil(viewportHeight.value / ROW_HEIGHT) + 12;
  return filtered.value.slice(firstRow.value, firstRow.value + count);
});

const topPad = computed(() => firstRow.value * ROW_HEIGHT);
const bottomPad = computed(
  () => Math.max(0, filtered.value.length - firstRow.value - visibleRows.value.length) * ROW_HEIGHT,
);

function onListScroll(ev: Event) {
  scrollTop.value = (ev.target as HTMLElement).scrollTop;
}

async function copyDomainPort(c: MihomoConnection) {
  const text = c.metadata.destinationPort ? `${hostOf(c)}:${c.metadata.destinationPort}` : hostOf(c);
  await navigator.clipboard?.writeText(text).catch(() => undefined);
  app.notify(`${app.t('Copied')}: ${text}`);
}

async function closeAll() {
  await window.cfw?.mihomoRequest('DELETE', '/connections').catch(() => undefined);
}

async function closeOne(id: string) {
  await window.cfw?.mihomoRequest('DELETE', `/connections/${encodeURIComponent(id)}`).catch(() => undefined);
}

onMounted(() => {
  connect();
  if (listRef.value) {
    viewportHeight.value = listRef.value.clientHeight || 500;
    resizeObserver = new ResizeObserver(() => {
      if (listRef.value) viewportHeight.value = listRef.value.clientHeight || 500;
    });
    resizeObserver.observe(listRef.value);
  }
});

onBeforeUnmount(() => {
  disposed = true;
  window.clearTimeout(searchTimer);
  window.clearTimeout(reconnectTimer);
  resizeObserver?.disconnect();
  disconnect();
});
</script>

<template>
  <div class="conn-page">
    <div class="conn-top">
      <div class="conn-title">
        {{ app.t('Connections') }} <span class="conn-count">({{ filtered.length }})</span>
      </div>
      <input v-model="searchInput" class="cfw-input conn-search" :placeholder="app.t('Search')" />
      <button class="cfw-btn conn-pause" @click="paused = !paused">
        {{ paused ? app.t('Resume') : app.t('Pause') }}
      </button>
      <div class="conn-total">
        {{ app.t('Total:') }} ↑{{ formatBytes(uploadTotal) }} ↓{{ formatBytes(downloadTotal) }}
      </div>
    </div>

    <div class="conn-controls">
      <div class="sort-row">
        <button class="sort-btn" :class="{ active: sortBy === 'ulSpeed' }" @click="sortBy = 'ulSpeed'">↑ {{ app.t('Upload Speed') }}</button>
        <button class="sort-btn" :class="{ active: sortBy === 'dlSpeed' }" @click="sortBy = 'dlSpeed'">↓ {{ app.t('Download Speed') }}</button>
        <button class="sort-btn" :class="{ active: sortBy === 'upload' }" @click="sortBy = 'upload'">↑ {{ app.t('Upload') }}</button>
        <button class="sort-btn" :class="{ active: sortBy === 'download' }" @click="sortBy = 'download'">↓ {{ app.t('Download') }}</button>
        <button class="sort-btn" :class="{ active: sortBy === 'time' }" @click="sortBy = 'time'">{{ app.t('Time') }}</button>
        <button class="sort-btn" :class="{ active: sortBy === 'host' }" @click="sortBy = 'host'">{{ app.t('Host') }}</button>
        <button class="sort-btn" :class="{ active: reverse }" @click="reverse = !reverse">{{ app.t('Reverse') }}</button>
      </div>
      <button class="cfw-btn close-all-btn" @click="closeAll">{{ app.t('Close All') }}</button>
    </div>

    <div ref="listRef" class="conn-list" @scroll="onListScroll">
      <div v-if="filtered.length === 0" class="cfw-empty">{{ app.t('No connections') }}</div>
      <template v-else>
        <div :style="{ height: `${topPad}px` }" />
        <div
          v-for="c in visibleRows"
          :key="c.id"
          class="conn-item"
          role="button"
          tabindex="0"
          @click="selected = c"
          @keydown.enter.prevent="selected = c"
          @keydown.space.prevent="selected = c"
        >
          <div class="conn-left">
            <div class="conn-host">{{ hostOf(c) }}:{{ c.metadata.destinationPort || '' }}</div>
            <div class="conn-labels">
              <span class="conn-chip orange">{{ (c.metadata.network || 'tcp').toUpperCase() }}</span>
              <span v-if="protoOf(c)" class="conn-chip yellow">{{ protoOf(c) }}</span>
              <span v-if="app.settings.showProcess !== false && c.metadata.process" class="conn-chip green">{{ c.metadata.process }}</span>
              <span v-if="formatChain(c.chains)" class="conn-chip blue conn-chain-chip">{{ formatChain(c.chains) }}</span>
              <span v-if="c.start" class="conn-chip">{{ relativeTime(c.start) }}</span>
            </div>
          </div>
          <div class="conn-right" @click.stop>
            <span class="conn-stats">
              ↑ {{ formatBytes(c.upload) }} ({{ formatSpeed(speeds[c.id]?.up ?? 0) }})<br />
              ↓ {{ formatBytes(c.download) }} ({{ formatSpeed(speeds[c.id]?.down ?? 0) }})
            </span>
            <button class="cfw-icon-btn danger" :title="app.t('Close')" @click="closeOne(c.id)">×</button>
          </div>
        </div>
        <div :style="{ height: `${bottomPad}px` }" />
      </template>
    </div>

    <div v-if="selected" class="cfw-modal-backdrop" @click.self="selected = null">
      <div class="cfw-modal">
        <h3>{{ app.t('Connection Details') }}</h3>
        <div class="detail-grid">
          <span class="detail-k">{{ app.t('Host') }}</span>
          <span class="detail-v">{{ hostOf(selected) }}:{{ selected.metadata.destinationPort }}</span>
          <span class="detail-k">{{ app.t('Network') }}</span>
          <span class="detail-v">{{ selected.metadata.network }} / {{ selected.metadata.type }}</span>
          <span class="detail-k">{{ app.t('Rule') }}</span>
          <span class="detail-v">{{ selected.rule }} {{ selected.rulePayload }}</span>
          <span class="detail-k">{{ app.t('Chains') }}</span>
          <span class="detail-v">{{ selected.chains.join(' → ') }}</span>
          <span class="detail-k">{{ app.t('Process') }}</span>
          <span class="detail-v">{{ selected.metadata.processPath || selected.metadata.process || '-' }}</span>
          <span class="detail-k">{{ app.t('Upload') }} / {{ app.t('Download') }}</span>
          <span class="detail-v">{{ formatBytes(selected.upload) }} / {{ formatBytes(selected.download) }}</span>
          <span class="detail-k">{{ app.t('Time') }}</span>
          <span class="detail-v">{{ selected.start }}</span>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="copyDomainPort(selected)">{{ app.t('Copy Domain:Port') }}</button>
          <button class="cfw-btn danger" @click="closeOne(selected.id); selected = null">{{ app.t('Close') }}</button>
          <button class="cfw-btn primary" @click="selected = null">{{ app.t('Cancel') }}</button>
        </div>
      </div>
    </div>
  </div>
</template>

<style scoped>
.conn-page {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
}

.conn-top {
  display: flex;
  align-items: center;
  gap: 10px;
  min-height: 40px;
  flex: 0 0 auto;
  padding: 10px 20px 4px;
  flex-wrap: wrap;
}

.conn-title {
  font-size: 18px;
  font-weight: 560;
  color: var(--fgc);
}

.conn-count {
  font-size: 13px;
  color: var(--mi-muted);
}

.conn-search {
  flex: 1 1 160px;
  height: 36px;
}

.conn-pause {
  background: var(--mi-error-btn);
  color: #fff;
  height: 34px;
}

.conn-total {
  font-size: 12.5px;
  color: var(--fgc);
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}

.conn-controls {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  padding: 8px 20px 10px;
  border-bottom: 1px solid var(--bc);
  flex-wrap: wrap;
}

.sort-row {
  display: flex;
  gap: 6px;
  flex-wrap: wrap;
}

.sort-btn {
  border: 0;
  border-radius: 10px;
  padding: 5px 10px;
  font-size: 12px;
  background: var(--mi-secondary-variant);
  color: var(--mi-on-secondary-variant);
  cursor: pointer;
}

.sort-btn.active {
  background: var(--mi-primary);
  color: var(--mi-on-primary);
}

.close-all-btn {
  background: var(--mi-error-btn);
  color: #fff;
  height: 32px;
}

.conn-list {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  background: var(--mi-surface-container);
  border: 1px solid var(--bc);
  border-radius: 14px;
  margin: 10px 20px 14px;
}

.conn-item {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  height: 56px;
  padding: 6px 14px;
  border-bottom: 1px solid var(--bc);
  cursor: pointer;
  overflow: hidden;
}

.conn-item:last-child {
  border-bottom: 0;
}

.conn-item:hover {
  background: var(--mi-surface-container-high);
}

.conn-left {
  min-width: 0;
  flex: 1;
}

.conn-host {
  font-size: 13px;
  font-weight: 500;
  color: var(--fgc);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.conn-labels {
  display: flex;
  flex-wrap: nowrap;
  gap: 5px;
  margin-top: 3px;
  overflow: hidden;
}

.conn-chip {
  font-size: 10.5px;
  padding: 1px 7px;
  border-radius: 6px;
  background: var(--mi-secondary-variant);
  color: var(--mi-muted);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.conn-chip.primary,
.conn-chip.blue {
  background: var(--mi-tertiary-container);
  color: var(--mi-on-tertiary-container);
}

.conn-chip.orange {
  background: rgba(234, 88, 12, 0.14);
  color: #c2410c;
}

.conn-chip.yellow {
  background: rgba(202, 138, 4, 0.15);
  color: #a16207;
}

.conn-chip.green {
  background: var(--mi-success-bg);
  color: var(--mi-success);
}

.conn-chain-chip {
  max-width: 280px;
}

.conn-right {
  display: flex;
  align-items: center;
  gap: 8px;
  flex: 0 0 auto;
}

.conn-stats {
  font-size: 11px;
  color: var(--mi-muted);
  text-align: right;
  line-height: 1.4;
  font-variant-numeric: tabular-nums;
}

.detail-grid {
  display: grid;
  grid-template-columns: 110px 1fr;
  gap: 8px 12px;
  font-size: 12.5px;
  user-select: text;
}

.detail-k {
  color: var(--mi-muted);
}

.detail-v {
  color: var(--fgc);
  word-break: break-all;
}
</style>
