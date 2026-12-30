<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue';
import type { MihomoConnection } from '@shared/types';
import { formatBytes, formatSpeed, useAppStore } from '../stores/app';

const app = useAppStore();
const connections = ref<MihomoConnection[]>([]);
const uploadTotal = ref(0);
const downloadTotal = ref(0);
const query = ref('');
const sortBy = ref<'default' | 'time' | 'download' | 'upload' | 'dlSpeed' | 'ulSpeed' | 'host'>('default');
const paused = ref(false);
const selected = ref<MihomoConnection | null>(null);
const speeds = ref<Record<string, { up: number; down: number }>>({});
let prevBytes = new Map<string, { up: number; down: number }>();
let prevTs = Date.now();
let ws: WebSocket | null = null;

function hostOf(c: MihomoConnection): string {
  return c.metadata.host || c.metadata.destinationIP || '-';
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
  } catch {
    // ignore
  }
}

const filtered = computed(() => {
  const q = query.value.trim().toLowerCase();
  let list = q
    ? connections.value.filter(
        (c) =>
          hostOf(c).toLowerCase().includes(q) ||
          c.rule.toLowerCase().includes(q) ||
          c.chains.join(' ').toLowerCase().includes(q) ||
          (c.metadata.process ?? '').toLowerCase().includes(q),
      )
    : [...connections.value];
  if (sortBy.value === 'download') list.sort((a, b) => b.download - a.download);
  else if (sortBy.value === 'upload') list.sort((a, b) => b.upload - a.upload);
  else if (sortBy.value === 'dlSpeed')
    list.sort((a, b) => (speeds.value[b.id]?.down ?? 0) - (speeds.value[a.id]?.down ?? 0));
  else if (sortBy.value === 'ulSpeed')
    list.sort((a, b) => (speeds.value[b.id]?.up ?? 0) - (speeds.value[a.id]?.up ?? 0));
  else if (sortBy.value === 'host') list.sort((a, b) => hostOf(a).localeCompare(hostOf(b)));
  else if (sortBy.value === 'time') list.sort((a, b) => b.start.localeCompare(a.start));
  return list;
});

async function closeAll() {
  await window.cfw?.mihomoRequest('DELETE', '/connections').catch(() => undefined);
}

async function closeOne(id: string) {
  await window.cfw?.mihomoRequest('DELETE', `/connections/${encodeURIComponent(id)}`).catch(() => undefined);
}

onMounted(connect);
onBeforeUnmount(disconnect);
</script>

<template>
  <div style="display: flex; flex-direction: column; height: 100%">
    <div class="cfw-toolbar" style="justify-content: space-between">
      <div style="display: flex; gap: 6px; flex-wrap: wrap">
        <span class="cfw-badge primary">{{ app.t('Active') }}: {{ connections.length }}</span>
        <span class="cfw-badge">↑ {{ formatBytes(uploadTotal) }}</span>
        <span class="cfw-badge">↓ {{ formatBytes(downloadTotal) }}</span>
      </div>
      <div style="display: flex; gap: 6px; flex-wrap: wrap">
        <input v-model="query" class="cfw-input" :placeholder="app.t('Search')" style="width: 140px; padding: 6px 10px" />
        <select v-model="sortBy" class="cfw-select" style="padding: 6px 10px">
          <option value="default">{{ app.t('Default') }}</option>
          <option value="time">{{ app.t('Time') }}</option>
          <option value="dlSpeed">{{ app.t('Download Speed') }}</option>
          <option value="ulSpeed">{{ app.t('Upload Speed') }}</option>
          <option value="download">{{ app.t('Download') }}</option>
          <option value="upload">{{ app.t('Upload') }}</option>
          <option value="host">{{ app.t('Host') }}</option>
        </select>
        <button class="cfw-btn sm" :class="{ primary: paused }" @click="paused = !paused">
          {{ paused ? app.t('Resume') : app.t('Pause') }}
        </button>
        <button class="cfw-btn sm danger" @click="closeAll">{{ app.t('Close All') }}</button>
      </div>
    </div>

    <div class="cfw-card" style="flex: 1; overflow-y: auto; margin-bottom: 0">
      <div v-if="filtered.length === 0" class="cfw-empty">{{ app.t('No connections') }}</div>
      <div
        v-for="c in filtered"
        :key="c.id"
        class="cfw-row"
        style="cursor: pointer"
        @click="selected = c"
      >
        <div class="cfw-row-label" style="flex: 1">
          <span class="cfw-row-title" style="overflow: hidden; text-overflow: ellipsis; white-space: nowrap">
            {{ hostOf(c) }}:{{ c.metadata.destinationPort || '' }}
          </span>
          <div style="display: flex; gap: 5px; flex-wrap: wrap; margin-top: 2px">
            <span class="cfw-badge">{{ c.metadata.network || 'tcp' }}</span>
            <span v-if="c.rule" class="cfw-badge">{{ c.rule }}</span>
            <span v-if="c.chains[0]" class="cfw-badge primary">{{ c.chains[0] }}</span>
            <span v-if="c.metadata.process" class="cfw-badge">{{ c.metadata.process }}</span>
          </div>
        </div>
        <div class="cfw-row-right" @click.stop>
          <span class="cfw-row-sub" style="font-variant-numeric: tabular-nums; text-align: right; line-height: 1.4">
            ↑ {{ formatBytes(c.upload) }} ({{ formatSpeed(speeds[c.id]?.up ?? 0) }})<br />
            ↓ {{ formatBytes(c.download) }} ({{ formatSpeed(speeds[c.id]?.down ?? 0) }})
          </span>
          <button class="cfw-icon-btn danger" :title="app.t('Close')" @click="closeOne(c.id)">×</button>
        </div>
      </div>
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
          <button class="cfw-btn danger" @click="closeOne(selected.id); selected = null">{{ app.t('Close') }}</button>
          <button class="cfw-btn primary" @click="selected = null">{{ app.t('Cancel') }}</button>
        </div>
      </div>
    </div>
  </div>
</template>

<style scoped>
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
