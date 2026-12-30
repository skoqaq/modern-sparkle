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
          time: new Date().toLocaleTimeString(),
        });
        if (logs.value.length > 500) logs.value.splice(0, logs.value.length - 500);
      } catch {
        // ignore
      }
    };
  } catch {
    // ignore
  }
}

function badgeClass(t: string): string {
  if (t === 'error') return 'error';
  if (t === 'warning') return 'warning';
  if (t === 'debug') return 'primary';
  return '';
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
  <div style="display: flex; flex-direction: column; height: 100%">
    <div class="cfw-toolbar">
      <select v-model="level" class="cfw-select" @change="connect">
        <option value="debug">debug</option>
        <option value="info">info</option>
        <option value="warning">warning</option>
        <option value="error">error</option>
      </select>
      <input
        v-model="query"
        class="cfw-input"
        style="flex: 1 1 200px"
        :placeholder="app.t('Search')"
      />
      <button class="cfw-btn sm" :class="{ primary: paused }" @click="paused = !paused">
        {{ paused ? app.t('Resume') : app.t('Pause') }}
      </button>
      <button class="cfw-btn sm" @click="logs = []">{{ app.t('Clear') }}</button>
    </div>

    <div class="cfw-card" style="flex: 1; overflow-y: auto; margin-bottom: 0">
      <div v-if="filtered.length === 0" class="cfw-empty">{{ app.t('No logs') }}</div>
      <div v-for="(l, i) in filtered" :key="i" class="log-row">
        <span class="log-time">{{ l.time }}</span>
        <span class="cfw-badge" :class="badgeClass(l.type)">{{ l.type }}</span>
        <span class="log-payload">{{ l.payload }}</span>
      </div>
    </div>
  </div>
</template>

<style scoped>
.log-row {
  display: flex;
  align-items: flex-start;
  gap: 8px;
  padding: 6px 14px;
  border-bottom: 1px solid var(--bc);
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  user-select: text;
}

.log-row:last-child {
  border-bottom: 0;
}

.log-time {
  color: var(--mi-muted);
  flex: 0 0 auto;
}

.log-payload {
  color: var(--fgc);
  word-break: break-word;
  flex: 1;
}
</style>
