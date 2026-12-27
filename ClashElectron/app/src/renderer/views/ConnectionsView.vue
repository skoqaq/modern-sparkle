<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue';
import type { MihomoConnection } from '@shared/types';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const connections = ref<MihomoConnection[]>([]);
const uploadTotal = ref(0);
const downloadTotal = ref(0);
const query = ref('');
const sortBy = ref<'time' | 'upload' | 'download' | 'host'>('time');
const selected = ref<MihomoConnection | null>(null);
let ws: WebSocket | null = null;

function formatBytes(n: number): string {
  if (!n || n <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  const i = Math.min(units.length - 1, Math.floor(Math.log(n) / Math.log(1024)));
  return `${(n / Math.pow(1024, i)).toFixed(i === 0 ? 0 : 1)} ${units[i]}`;
}

function hostOf(c: MihomoConnection): string {
  return c.metadata.host || c.metadata.destinationIP || '-';
}

function connect() {
  disconnect();
  const c = app.controller;
  if (!c.port) return;
  const token = c.secret ? `?token=${encodeURIComponent(c.secret)}` : '';
  try {
    ws = new WebSocket(`${c.wsBaseUrl}/connections${token}`);
    ws.onmessage = (ev) => {
      try {
        const data = JSON.parse(String(ev.data)) as {
          connections?: MihomoConnection[];
          uploadTotal?: number;
          downloadTotal?: number;
        };
        connections.value = data.connections ?? [];
        uploadTotal.value = data.uploadTotal ?? 0;
        downloadTotal.value = data.downloadTotal ?? 0;
      } catch {
        // ignore
      }
    };
  } catch {
    // offline
  }
}

function disconnect() {
  ws?.close();
  ws = null;
}

const filtered = computed(() => {
  const q = query.value.trim().toLowerCase();
  const list = q
    ? connections.value.filter(
        (c) =>
          hostOf(c).toLowerCase().includes(q) ||
          c.chains.join(' ').toLowerCase().includes(q) ||
          c.rule.toLowerCase().includes(q),
      )
    : [...connections.value];
  list.sort((a, b) => {
    if (sortBy.value === 'upload') return b.upload - a.upload;
    if (sortBy.value === 'download') return b.download - a.download;
    if (sortBy.value === 'host') return hostOf(a).localeCompare(hostOf(b));
    return b.start.localeCompare(a.start);
  });
  return list;
});

async function closeAll() {
  await window.cfw?.mihomoRequest('DELETE', '/connections');
}

async function closeOne(id: string) {
  await window.cfw?.mihomoRequest('DELETE', `/connections/${encodeURIComponent(id)}`);
  if (selected.value?.id === id) selected.value = null;
}

onMounted(connect);
onBeforeUnmount(disconnect);
</script>

<template>
  <div>
    <div style="display: flex; gap: 8px; margin-bottom: 10px; align-items: center; flex-wrap: wrap">
      <input
        v-model="query"
        type="text"
        :placeholder="app.t('Filter')"
        style="flex: 1; min-width: 140px; padding: 5px 8px; border: 1px solid var(--cfw-border); border-radius: var(--cfw-radius); background: var(--cfw-surface); color: var(--cfw-text)"
      />
      <select v-model="sortBy" class="cfw-btn">
        <option value="time">{{ app.t('Time') }}</option>
        <option value="upload">{{ app.t('Upload') }}</option>
        <option value="download">{{ app.t('Download') }}</option>
        <option value="host">{{ app.t('Host') }}</option>
      </select>
      <span style="font-size: 11px; color: var(--cfw-text-muted)">
        ↑ {{ formatBytes(uploadTotal) }} ↓ {{ formatBytes(downloadTotal) }}
      </span>
      <button class="cfw-btn" @click="closeAll">{{ app.t('Close All') }}</button>
    </div>

    <section class="cfw-card">
      <div v-if="filtered.length === 0" class="cfw-row">
        <span style="color: var(--cfw-text-muted)">{{ app.t('No active connections') }}</span>
      </div>
      <div
        v-for="c in filtered"
        :key="c.id"
        class="cfw-row"
        style="cursor: pointer"
        @click="selected = c"
      >
        <div style="min-width: 0">
          <div style="font-weight: 500; overflow: hidden; text-overflow: ellipsis; white-space: nowrap">
            {{ hostOf(c) }}:{{ c.metadata.destinationPort || '' }}
          </div>
          <div style="font-size: 11px; color: var(--cfw-text-muted)">
            {{ c.rule }} · {{ c.chains.join(' → ') }}
          </div>
        </div>
        <div style="display: flex; align-items: center; gap: 10px">
          <span style="font-size: 11px; color: var(--cfw-text-muted); font-variant-numeric: tabular-nums">
            ↑{{ formatBytes(c.upload) }} ↓{{ formatBytes(c.download) }}
          </span>
          <button class="cfw-btn" @click.stop="closeOne(c.id)">×</button>
        </div>
      </div>
    </section>

    <section v-if="selected" class="cfw-card">
      <div class="cfw-row">
        <strong>{{ hostOf(selected) }}</strong>
        <button class="cfw-btn" @click="selected = null">×</button>
      </div>
      <div class="cfw-row" style="font-family: Consolas, monospace; font-size: 11.5px; display: block; white-space: pre-wrap">
        {{ JSON.stringify(selected, null, 2) }}
      </div>
    </section>
  </div>
</template>
