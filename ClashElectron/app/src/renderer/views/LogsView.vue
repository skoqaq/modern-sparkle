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

function connect() {
  disconnect();
  const c = app.controller;
  if (!c.port) return;
  const token = c.secret ? `&token=${encodeURIComponent(c.secret)}` : '';
  const url = `${c.wsBaseUrl}/logs?level=${encodeURIComponent(level.value)}${token}`;
  try {
    ws = new WebSocket(url);
    ws.onmessage = (ev) => {
      if (paused.value) return;
      try {
        const data = JSON.parse(String(ev.data)) as { type?: string; payload?: string };
        logs.value.unshift({
          type: data.type ?? 'info',
          payload: data.payload ?? '',
          time: new Date().toLocaleTimeString(),
        });
        if (logs.value.length > 500) logs.value.length = 500;
      } catch {
        // ignore malformed frames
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
  if (!q) return logs.value;
  return logs.value.filter(
    (l) => l.payload.toLowerCase().includes(q) || l.type.toLowerCase().includes(q),
  );
});

onMounted(connect);
onBeforeUnmount(disconnect);
</script>

<template>
  <div>
    <div style="display: flex; gap: 8px; margin-bottom: 10px; flex-wrap: wrap">
      <input
        v-model="query"
        type="text"
        :placeholder="app.t('Filter')"
        style="flex: 1; min-width: 150px; padding: 5px 8px; border: 1px solid var(--cfw-border); border-radius: var(--cfw-radius); background: var(--cfw-surface); color: var(--cfw-text)"
      />
      <select v-model="level" class="cfw-btn" @change="connect">
        <option value="info">info</option>
        <option value="debug">debug</option>
        <option value="warning">warning</option>
        <option value="error">error</option>
      </select>
      <button class="cfw-btn" @click="paused = !paused">
        {{ paused ? app.t('Resume') : app.t('Pause') }}
      </button>
      <button class="cfw-btn" @click="logs = []">{{ app.t('Clear') }}</button>
    </div>

    <section class="cfw-card">
      <div v-if="filtered.length === 0" class="cfw-row">
        <span style="color: var(--cfw-text-muted)">{{ app.t('No logs') }}</span>
      </div>
      <div
        v-for="(entry, i) in filtered"
        :key="i"
        class="cfw-row"
        style="display: block; font-family: Consolas, monospace; font-size: 12px"
      >
        <div style="display: flex; justify-content: space-between; margin-bottom: 2px">
          <strong style="color: var(--cfw-accent)">{{ entry.type }}</strong>
          <span style="color: var(--cfw-text-muted)">{{ entry.time }}</span>
        </div>
        <div style="word-break: break-all">{{ entry.payload }}</div>
      </div>
    </section>
  </div>
</template>
