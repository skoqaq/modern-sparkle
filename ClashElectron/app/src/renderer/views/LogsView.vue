<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue';
import type { MihomoLogEntry } from '@shared/types';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const logs = ref<MihomoLogEntry[]>([]);
const level = ref('info');
const query = ref('');
const paused = ref(false);
let ws: WebSocket | null = null;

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
  const params = new URLSearchParams({ level: level.value });
  if (c.secret) params.set('token', c.secret);
  try {
    ws = new WebSocket(`${c.wsBaseUrl}/logs?${params.toString()}`);
    ws.onmessage = (ev) => {
      if (paused.value) return;
      try {
        const entry = JSON.parse(String(ev.data)) as { type?: string; payload?: string };
        logs.value.push({
          type: entry.type ?? 'info',
          payload: entry.payload ?? '',
          time: new Date().toISOString(),
        });
        const max = Math.max(100, Number(app.settings.logPreloadLines) || 500);
        if (logs.value.length > max) logs.value.splice(0, logs.value.length - max);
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
  const list = [...logs.value].reverse();
  if (!q) return list;
  return list.filter(
    (l) => l.payload.toLowerCase().includes(q) || l.type.toLowerCase().includes(q),
  );
});

onMounted(connect);
onBeforeUnmount(disconnect);
</script>

<template>
  <div class="log-page">
    <div class="log-head">
      <div class="log-title-wrap">
        <div class="log-title">{{ app.t('Request Logs') }}</div>
        <div class="log-mode">mode: {{ app.snapshot.proxyMode }}</div>
      </div>
      <input v-model="query" class="cfw-input log-search" :placeholder="app.t('Search')" />
      <div class="cfw-segmented">
        <button
          v-for="lv in ['info', 'debug']"
          :key="lv"
          class="cfw-seg-btn"
          :class="{ active: level === lv }"
          @click="level = lv; connect()"
        >
          {{ lv }}
        </button>
      </div>
      <button class="cfw-btn log-clear" @click="logs = []">{{ app.t('Clear') }}</button>
      <button class="cfw-btn log-stop" @click="paused = !paused">
        {{ paused ? app.t('Start') : app.t('Stop') }}
      </button>
    </div>

    <div class="log-list">
      <div v-if="filtered.length === 0" class="cfw-empty">{{ app.t('No logs') }}</div>
      <div v-for="(l, i) in filtered" :key="i" class="log-row">
        <div class="log-left">
          <span class="log-tag" :class="l.type">{{ l.type === 'info' ? 'MSG' : l.type.toUpperCase() }}</span>
          <span class="log-arrow">⇢</span>
          <span class="log-payload">{{ l.payload }}</span>
        </div>
        <span class="log-time">time="{{ l.time }}"</span>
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
  gap: 10px;
  padding: 2px 0 12px;
  border-bottom: 1px solid var(--bc);
  flex-wrap: wrap;
}

.log-title-wrap {
  min-width: 120px;
}

.log-title {
  font-size: 18px;
  font-weight: 560;
  color: var(--fgc);
  line-height: 1.2;
}

.log-mode {
  font-size: 12px;
  color: var(--mi-muted);
}

.log-search {
  flex: 1 1 160px;
  height: 36px;
}

.log-clear {
  background: var(--mi-success-btn);
  color: #fff;
  height: 34px;
}

.log-stop {
  background: var(--mi-error-btn);
  color: #fff;
  height: 34px;
}

.log-list {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  background: var(--mi-surface-container);
  border: 1px solid var(--bc);
  border-radius: 14px;
  margin-top: 10px;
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
