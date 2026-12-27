<script setup lang="ts">
import { computed, onMounted, ref } from 'vue';
import type { MihomoProxyItem, ProxyMode } from '@shared/types';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const allProxies = ref<Record<string, MihomoProxyItem>>({});
const query = ref('');
const hideUnavailable = ref(false);
const collapsed = ref<Record<string, boolean>>({});
const loading = ref(false);

const modes: Array<{ key: ProxyMode; label: string }> = [
  { key: 'global', label: 'Global' },
  { key: 'rule', label: 'Rule' },
  { key: 'direct', label: 'Direct' },
];

async function refresh() {
  if (!window.cfw) return;
  loading.value = true;
  try {
    const res = await window.cfw.mihomoRequest<{ proxies?: Record<string, MihomoProxyItem> }>(
      'GET',
      '/proxies',
    );
    allProxies.value = res?.proxies ?? {};
  } catch {
    allProxies.value = {};
  } finally {
    loading.value = false;
  }
}

const groups = computed(() => {
  const list = Object.values(allProxies.value).filter((p) => Array.isArray(p.all) && p.all.length > 0);
  const q = query.value.trim().toLowerCase();
  return list.map((g) => {
    const members = (g.all ?? []).filter((name) => {
      if (q && !name.toLowerCase().includes(q) && !g.name.toLowerCase().includes(q)) return false;
      if (hideUnavailable.value) {
        const delay = latestDelay(name);
        if (delay === 0) return false;
      }
      return true;
    });
    return { ...g, members };
  });
});

function latestDelay(name: string): number | undefined {
  const item = allProxies.value[name];
  const hist = item?.history;
  if (!hist || hist.length === 0) return undefined;
  return hist[hist.length - 1]?.delay;
}

function delayColor(delay: number | undefined): string {
  if (delay === undefined) return 'var(--cfw-text-muted)';
  if (delay <= 0) return 'var(--cfw-danger)';
  if (delay < 300) return '#41b883';
  return '#e6a23c';
}

async function selectNode(groupName: string, nodeName: string) {
  await window.cfw?.mihomoRequest('PUT', `/proxies/${encodeURIComponent(groupName)}`, {
    name: nodeName,
  });
  await refresh();
}

async function testGroup(groupName: string) {
  await app.runTask(async () => {
    await window.cfw?.mihomoRequest(
      'GET',
      `/group/${encodeURIComponent(groupName)}/delay?url=https://www.gstatic.com/generate_204&timeout=5000`,
    );
    await refresh();
  });
}

onMounted(() => {
  void refresh();
});
</script>

<template>
  <div>
    <div style="display: flex; align-items: center; gap: 8px; margin-bottom: 12px; flex-wrap: wrap">
      <div style="display: flex; gap: 4px">
        <button
          v-for="m in modes"
          :key="m.key"
          class="cfw-btn"
          :class="{ primary: app.snapshot.proxyMode === m.key }"
          @click="app.setMode(m.key)"
        >
          {{ app.t(m.label) }}
        </button>
      </div>
      <input
        v-model="query"
        type="text"
        :placeholder="app.t('Filter')"
        style="flex: 1; min-width: 140px; padding: 5px 8px; border: 1px solid var(--cfw-border); border-radius: var(--cfw-radius); background: var(--cfw-surface); color: var(--cfw-text)"
      />
      <button v-if="query" class="cfw-btn" @click="query = ''">{{ app.t('Clear') }}</button>
      <label style="font-size: 12px; display: flex; align-items: center; gap: 4px">
        <input v-model="hideUnavailable" type="checkbox" />
        {{ app.t('Hide unavailable') }}
      </label>
      <button class="cfw-btn" :disabled="loading" @click="refresh">{{ app.t('Refresh') }}</button>
    </div>

    <div v-if="groups.length === 0" class="cfw-card">
      <div class="cfw-row">
        <span style="color: var(--cfw-text-muted)">
          {{ app.snapshot.connected ? app.t('No proxy groups') : app.t('Disconnected') }}
        </span>
      </div>
    </div>

    <section v-for="g in groups" :key="g.name" class="cfw-card">
      <div class="cfw-row" style="cursor: pointer" @click="collapsed[g.name] = !collapsed[g.name]">
        <div>
          <strong>{{ g.name }}</strong>
          <span style="font-size: 11px; color: var(--cfw-text-muted); margin-left: 8px">
            {{ g.type }} · {{ g.now || '-' }} ({{ g.members.length }})
          </span>
        </div>
        <button class="cfw-btn" @click.stop="testGroup(g.name)">{{ app.t('Test') }}</button>
      </div>
      <div
        v-if="!collapsed[g.name]"
        style="display: grid; grid-template-columns: repeat(auto-fill, minmax(175px, 1fr)); gap: 8px; padding: 10px"
      >
        <button
          v-for="name in g.members"
          :key="name"
          class="cfw-btn"
          :style="{
            textAlign: 'left',
            borderColor: g.now === name ? 'var(--cfw-accent)' : 'var(--cfw-border)',
            borderLeftWidth: g.now === name ? '3px' : '1px',
          }"
          @click="selectNode(g.name, name)"
        >
          <div style="overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-weight: 500">
            {{ name }}
          </div>
          <div style="font-size: 11px; margin-top: 2px" :style="{ color: delayColor(latestDelay(name)) }">
            {{
              latestDelay(name) === undefined
                ? '-'
                : latestDelay(name)! > 0
                  ? `${latestDelay(name)} ms`
                  : 'Timeout'
            }}
          </div>
        </button>
      </div>
    </section>
  </div>
</template>
