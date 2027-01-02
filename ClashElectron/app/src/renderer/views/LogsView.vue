<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue';
import type { MihomoLogEntry } from '@shared/types';
import { useAppStore } from '../stores/app';

interface LogRow extends MihomoLogEntry {
  id: number;
}

const MAX_LOGS = 500;
const app = useAppStore();
const logs = ref<LogRow[]>([]);
const level = ref('info');
const query = ref('');
const paused = ref(false);
let ws: WebSocket | null = null;
let disposed = false;
let reconnectTimer = 0;
let nextLogId = 1;

function parseLogLine(line: string): LogRow {
  const timeMatch = /time="([^"]+)"/.exec(line);
  const levelMatch = /level=(\w+)/.exec(line);
  const msgMatch = /msg="((?:[^"\\]|\\.)*)"/.exec(line);
  return {
    id: nextLogId++,
    type: levelMatch?.[1] ?? 'info',
    payload: msgMatch ? msgMatch[1].replace(/\\"/g, '"') : line,
    time: timeMatch?.[1] ?? '',
  };
}

async function preloadLogs() {
  const count = Number(app.settings.logPreloadLines ?? 100);
  if (!window.cfw || !Number.isFinite(count) || count <= 0) return;
  try {
    const lines = await window.cfw.coreReadLogs(Math.min(count, MAX_LOGS));
    logs.value = lines.slice(-MAX_LOGS).reverse().map(parseLogLine);
  } catch {
    // ignore
  }
}

function disconnect() {
  window.clearTimeout(reconnectTimer);
  reconnectTimer = 0;
  const current = ws;
  ws = null;
  if (current) {
    current.onclose = null;
    current.onerror = null;
    current.close();
  }
}

function connect() {
  disconnect();
  const c = app.controller;
  if (!c.port || disposed) return;
  const params = new URLSearchParams({ level: level.value });
  if (c.secret) params.set('token', c.secret);
  try {
    const socket = new WebSocket(`${c.wsBaseUrl}/logs?${params.toString()}`);
    ws = socket;
    socket.onmessage = (ev) => {
      if (paused.value) return;
      try {
        const entry = JSON.parse(String(ev.data)) as { type?: string; payload?: string };
        logs.value.unshift({
          id: nextLogId++,
          type: entry.type ?? 'info',
          payload: entry.payload ?? '',
          time: new Date().toISOString(),
        });
        if (logs.value.length > MAX_LOGS) logs.value.splice(MAX_LOGS);
      } catch {
        // ignore
      }
    };
    socket.onerror = () => {
      if (ws === socket) socket.close();
    };
    socket.onclose = () => {
      if (disposed || ws !== socket) return;
      ws = null;
      window.clearTimeout(reconnectTimer);
      reconnectTimer = window.setTimeout(() => {
        if (!disposed && app.controller.port) connect();
      }, 3000);
    };
  } catch {
    // ignore
  }
}

const filtered = computed(() => {
  const q = query.value.trim().toLowerCase();
  if (!q) return logs.value;
  return logs.value.filter(
    (l) => l.payload.toLowerCase().includes(q) || l.type.toLowerCase().includes(q),
  );
});

onMounted(async () => {
  await preloadLogs();
  connect();
});
onBeforeUnmount(() => {
  disposed = true;
  window.clearTimeout(reconnectTimer);
  disconnect();
});
</script>

<template>
  <div class="log-page">
    <div class="log-head">
      <div class="log-title-wrap">
        <div class="log-title">{{ app.t('Request Logs') }}</div>
        <div class="log-mode">{{ app.t('mode:') }} {{ app.t(app.snapshot.proxyMode) }}</div>
      </div>
      <input v-model="query" class="cfw-input log-search" :placeholder="app.t('Search')" />
      <div class="cfw-segmented">
        <button
          v-for="lv in ['info', 'debug', 'warning', 'error']"
          :key="lv"
          class="cfw-seg-btn"
          :class="{ active: level === lv }"
          @click="level = lv; connect()"
        >
          {{ app.t(lv) }}
        </button>
      </div>
      <button class="cfw-btn log-clear" @click="logs = []">{{ app.t('Clear') }}</button>
      <button
        class="cfw-btn"
        :class="paused ? 'log-start' : 'log-stop'"
        @click="paused = !paused"
      >
        {{ paused ? app.t('Start') : app.t('Stop') }}
      </button>
    </div>

    <div class="log-list">
      <div v-if="filtered.length === 0" class="cfw-empty">{{ app.t('No logs') }}</div>
      <div v-for="l in filtered" :key="l.id" class="log-row">
        <div class="log-left">
          <span class="log-tag" :class="l.type">{{ l.type === 'info' ? 'MSG' : l.type.toUpperCase() }}</span>
          <span class="log-arrow">⇢</span>
          <span class="log-payload">{{ l.payload }}</span>
        </div>
        <span v-if="l.time" class="log-time">time="{{ l.time }}"</span>
      </div>
    </div>
  </div>
</template>

<style scoped>
.log-page {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
}

.log-head {
  display: flex;
  align-items: center;
  gap: 8px;
  height: 72px;
  flex: 0 0 72px;
  padding: 0 18px;
  border-bottom: 1px solid var(--bc);
  flex-wrap: nowrap;
}

.log-title-wrap {
  flex: 0 0 auto;
  white-space: nowrap;
}

.log-title {
  font-size: 17px;
  font-weight: 560;
  color: var(--fgc);
  line-height: 1.2;
}

.log-mode {
  font-size: 11.5px;
  color: var(--mi-muted);
}

.log-search {
  flex: 1 1 90px;
  min-width: 80px;
  height: 34px;
  padding: 4px 10px;
}

.log-head :deep(.cfw-seg-btn) {
  padding: 5px 9px;
  font-size: 12px;
}

.log-clear {
  background: var(--mi-success-btn);
  color: #fff;
  height: 32px;
  padding: 0 12px;
}

.log-start {
  background: var(--mi-primary);
  color: #fff;
  height: 32px;
  padding: 0 12px;
}

.log-stop {
  background: var(--mi-error-btn);
  color: #fff;
  height: 32px;
  padding: 0 12px;
}

.log-list {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  background: var(--mi-surface-container);
  border: 1px solid var(--bc);
  border-radius: 14px;
  margin: 10px 20px 14px;
}

.log-row {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 12px;
  padding: 8px 14px;
  border-bottom: 1px solid var(--bc);
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  user-select: text;
}

.log-row:last-child {
  border-bottom: 0;
}

.log-left {
  display: flex;
  align-items: baseline;
  gap: 6px;
  min-width: 0;
  flex: 1;
}

.log-tag {
  color: var(--mi-primary);
  font-weight: 600;
  flex: 0 0 auto;
}

.log-tag.error {
  color: var(--mi-error);
}

.log-tag.warning {
  color: var(--mi-warning);
}

.log-arrow {
  color: var(--mi-muted);
  flex: 0 0 auto;
}

.log-payload {
  color: var(--fgc);
  word-break: break-word;
}

.log-time {
  color: var(--mi-muted);
  font-size: 11px;
  white-space: nowrap;
  flex: 0 0 auto;
}
</style>
