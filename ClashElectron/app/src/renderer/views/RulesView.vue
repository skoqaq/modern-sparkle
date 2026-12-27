<script setup lang="ts">
import { computed, onMounted, ref } from 'vue';
import type { MihomoRule, MihomoRuleProvider } from '@shared/types';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const rules = ref<MihomoRule[]>([]);
const providers = ref<MihomoRuleProvider[]>([]);
const query = ref('');

async function refresh() {
  if (!window.cfw) return;
  try {
    const [rRes, pRes] = await Promise.all([
      window.cfw.mihomoRequest<{ rules?: MihomoRule[] }>('GET', '/rules'),
      window.cfw.mihomoRequest<{ providers?: Record<string, MihomoRuleProvider> }>('GET', '/providers/rules'),
    ]);
    rules.value = rRes?.rules ?? [];
    providers.value = Object.entries(pRes?.providers ?? {}).map(([name, val]) => ({
      ...val,
      name,
    }));
  } catch {
    rules.value = [];
    providers.value = [];
  }
}

async function updateProvider(name: string) {
  await app.runTask(async () => {
    await window.cfw?.mihomoRequest('PUT', `/providers/rules/${encodeURIComponent(name)}`);
    await refresh();
  });
}

const filtered = computed(() => {
  const q = query.value.trim().toLowerCase();
  if (!q) return rules.value;
  return rules.value.filter(
    (r) =>
      r.payload.toLowerCase().includes(q) ||
      r.proxy.toLowerCase().includes(q) ||
      r.type.toLowerCase().includes(q),
  );
});

onMounted(() => {
  void refresh();
});
</script>

<template>
  <div>
    <div style="display: flex; gap: 8px; margin-bottom: 10px">
      <input
        v-model="query"
        type="text"
        :placeholder="app.t('Filter')"
        style="flex: 1; padding: 5px 8px; border: 1px solid var(--cfw-border); border-radius: var(--cfw-radius); background: var(--cfw-surface); color: var(--cfw-text)"
      />
      <button class="cfw-btn" @click="refresh">{{ app.t('Refresh') }}</button>
    </div>

    <div v-if="providers.length > 0" style="display: flex; gap: 6px; flex-wrap: wrap; margin-bottom: 10px">
      <button
        v-for="p in providers"
        :key="p.name"
        class="cfw-btn"
        @click="updateProvider(p.name)"
      >
        {{ p.name }} ({{ p.ruleCount ?? 0 }}) ↻
      </button>
    </div>

    <section class="cfw-card">
      <div v-if="filtered.length === 0" class="cfw-row">
        <span style="color: var(--cfw-text-muted)">{{ app.t('No rules') }}</span>
      </div>
      <div v-for="(r, i) in filtered.slice(0, 300)" :key="i" class="cfw-row">
        <div>
          <strong>{{ r.payload || '-' }}</strong>
          <div style="font-size: 11px; color: var(--cfw-text-muted)">{{ r.type }}</div>
        </div>
        <span style="font-size: 12px; color: var(--cfw-accent)">{{ r.proxy }}</span>
      </div>
    </section>
  </div>
</template>
