<script setup lang="ts">
import { computed, onMounted, ref } from 'vue';
import type { MihomoProxyItem, MihomoProxyProvider, ProxyMode } from '@shared/types';
import { formatBytes, useAppStore } from '../stores/app';

const app = useAppStore();
const allProxies = ref<Record<string, MihomoProxyItem>>({});
const providers = ref<MihomoProxyProvider[]>([]);
const query = ref('');
const sortBy = ref<'default' | 'latency' | 'name'>('default');
const hideUnavailable = ref(false);
const collapsed = ref<Record<string, boolean>>({});
const loading = ref(false);
const testing = ref<Record<string, boolean>>({});
const testingNode = ref<Record<string, boolean>>({});

const modes: Array<{ key: ProxyMode; label: string }> = [
  { key: 'global', label: 'Global' },
  { key: 'rule', label: 'Rule' },
  { key: 'direct', label: 'Direct' },
];

function testUrl(): string {
  return typeof app.settings.latencyTestUrl === 'string' && app.settings.latencyTestUrl.trim()
    ? app.settings.latencyTestUrl.trim()
    : 'https://www.gstatic.com/generate_204';
}

function testTimeout(): number {
  const n = Number(app.settings.latencyTestTimeout);
  return Number.isFinite(n) && n >= 500 ? n : 5000;
}

function latestDelay(name: string): number | undefined {
  const hist = allProxies.value[name]?.history;
  if (!hist || hist.length === 0) return undefined;
  return hist[hist.length - 1]?.delay;
}

function delayColor(delay?: number): string {
  if (delay === undefined) return 'var(--mi-muted)';
  if (delay <= 0) return 'var(--mi-expired)';
  if (delay < 200) return 'var(--mi-success)';
  if (delay < 600) return 'var(--mi-warning)';
  return 'var(--mi-expired)';
}

function delayText(delay?: number): string {
  if (delay === undefined) return '';
  if (delay <= 0) return 'Timeout';
  return `${delay} ms`;
}

async function refresh() {
  if (!window.cfw) return;
  loading.value = true;
  try {
    const [pRes, provRes] = await Promise.all([
      window.cfw.mihomoRequest<{ proxies?: Record<string, MihomoProxyItem> }>('GET', '/proxies'),
      window.cfw
        .mihomoRequest<{ providers?: Record<string, MihomoProxyProvider> }>('GET', '/providers/proxies')
        .catch(() => ({ providers: {} as Record<string, MihomoProxyProvider> })),
    ]);
    allProxies.value = pRes?.proxies ?? {};
    providers.value = Object.entries(provRes?.providers ?? {})
      .filter(([, v]) => v.vehicleType && v.vehicleType !== 'Compatible')
      .map(([name, val]) => ({ ...val, name }));
  } catch {
    allProxies.value = {};
    providers.value = [];
  } finally {
    loading.value = false;
  }
}

const groups = computed(() => {
  const list = Object.values(allProxies.value).filter((p) => Array.isArray(p.all) && p.all.length > 0);
  const q = query.value.trim().toLowerCase();
  return list.map((g) => {
    let members = (g.all ?? []).filter((name) => {
      if (q && !name.toLowerCase().includes(q) && !g.name.toLowerCase().includes(q)) return false;
      if (hideUnavailable.value && latestDelay(name) === 0) return false;
      return true;
    });
    if (sortBy.value === 'name') {
      members = [...members].sort((a, b) => a.localeCompare(b));
    } else if (sortBy.value === 'latency') {
      members = [...members].sort((a, b) => {
        const da = latestDelay(a);
        const db = latestDelay(b);
        const va = da && da > 0 ? da : 99999;
        const vb = db && db > 0 ? db : 99999;
        return va - vb;
      });
    }
    return { ...g, members };
  });
});

const allCollapsed = computed(
  () => groups.value.length > 0 && groups.value.every((g) => Boolean(collapsed.value[g.name])),
);

function toggleAllGroups() {
  const next = !allCollapsed.value;
  const map: Record<string, boolean> = {};
  for (const g of groups.value) map[g.name] = next;
  collapsed.value = map;
}

function locateActive(groupName: string) {
  collapsed.value[groupName] = false;
  window.setTimeout(() => {
    const safeGroup = CSS.escape(groupName);
    const el = document.querySelector(`[data-group="${safeGroup}"] .proxy-tile.selected`);
    el?.scrollIntoView({ behavior: 'smooth', block: 'center' });
  }, 50);
}

async function selectProxy(groupName: string, proxyName: string) {
  if (!window.cfw) return;
  await app.runTask(async () => {
    await window.cfw!.mihomoRequest('PUT', `/proxies/${encodeURIComponent(groupName)}`, {
      name: proxyName,
    });
    if (app.settings.breakConnections) {
      await window.cfw!.mihomoRequest('DELETE', '/connections').catch(() => undefined);
    }
    await refresh();
  });
}

async function testNode(proxyName: string) {
  if (!window.cfw) return;
  testingNode.value[proxyName] = true;
  try {
    const url = encodeURIComponent(testUrl());
    await window.cfw.mihomoRequest(
      'GET',
      `/proxies/${encodeURIComponent(proxyName)}/delay?url=${url}&timeout=${testTimeout()}`,
    );
    await refresh();
  } catch {
    // ignore timeout
  } finally {
    testingNode.value[proxyName] = false;
  }
}

async function testGroup(groupName: string) {
  if (!window.cfw) return;
  testing.value[groupName] = true;
  try {
    const url = encodeURIComponent(testUrl());
    await window.cfw.mihomoRequest(
      'GET',
      `/group/${encodeURIComponent(groupName)}/delay?url=${url}&timeout=${testTimeout()}`,
    );
    await refresh();
  } catch {
    // ignore
  } finally {
    testing.value[groupName] = false;
  }
}

async function testAll() {
  for (const g of groups.value) {
    await testGroup(g.name);
  }
}

async function updateProvider(name: string) {
  await app.runTask(async () => {
    await window.cfw!.mihomoRequest('PUT', `/providers/proxies/${encodeURIComponent(name)}`);
    await refresh();
  });
}

function toggleGroup(name: string) {
  collapsed.value[name] = !collapsed.value[name];
}

onMounted(() => {
  void refresh();
});
</script>

<template>
  <div>
    <div class="cfw-toolbar" style="justify-content: space-between">
      <div class="cfw-segmented">
        <button
          v-for="m in modes"
          :key="m.key"
          class="cfw-seg-btn"
          :class="{ active: app.snapshot.proxyMode === m.key }"
          @click="app.setMode(m.key)"
        >
          {{ app.t(m.label) }}
        </button>
      </div>

      <div style="display: flex; align-items: center; gap: 6px; flex-wrap: wrap">
        <input v-model="query" class="cfw-input" :placeholder="app.t('Search')" style="width: 140px; padding: 6px 10px" />
        <select v-model="sortBy" class="cfw-select" style="padding: 6px 10px">
          <option value="default">{{ app.t('Default') }}</option>
          <option value="latency">{{ app.t('Latency') }}</option>
          <option value="name">{{ app.t('Name') }}</option>
        </select>
        <button class="cfw-btn sm" @click="toggleAllGroups">
          {{ allCollapsed ? app.t('Expand All') : app.t('Collapse All') }}
        </button>
        <button class="cfw-btn sm" :class="{ primary: hideUnavailable }" @click="hideUnavailable = !hideUnavailable">
          {{ app.t('Hide Unavailable') }}
        </button>
        <button class="cfw-btn sm" @click="testAll">{{ app.t('Test All') }}</button>
        <button class="cfw-btn sm" :disabled="loading" @click="refresh">{{ app.t('Refresh') }}</button>
      </div>
    </div>

    <div v-for="g in groups" :key="g.name" class="cfw-card" :data-group="g.name">
      <div class="cfw-row" style="cursor: pointer" @click="toggleGroup(g.name)">
        <div style="display: flex; align-items: center; gap: 8px; min-width: 0">
          <strong style="font-size: 14px">{{ g.name }}</strong>
          <span class="cfw-badge">{{ g.type }}</span>
          <span v-if="g.now" class="cfw-badge primary">{{ g.now }}</span>
          <span class="cfw-row-sub">{{ g.members.length }}</span>
        </div>
        <div class="cfw-row-right" @click.stop>
          <button v-if="g.now" class="cfw-btn sm" :title="app.t('Locate')" @click="locateActive(g.name)">
            {{ app.t('Locate') }}
          </button>
          <button class="cfw-btn sm" :disabled="testing[g.name]" @click="testGroup(g.name)">
            ⚡ {{ testing[g.name] ? '...' : app.t('Latency') }}
          </button>
          <span style="color: var(--mi-muted); font-size: 12px">{{ collapsed[g.name] ? '▸' : '▾' }}</span>
        </div>
      </div>

      <div v-if="!collapsed[g.name]" class="proxy-grid">
        <div
          v-for="name in g.members"
          :key="name"
          class="proxy-tile"
          :class="{ selected: g.now === name }"
          @click="selectProxy(g.name, name)"
        >
          <div class="proxy-tile-name">{{ name }}</div>
          <div class="proxy-tile-meta">
            <span style="display: inline-flex; align-items: center; gap: 4px">
              {{ allProxies[name]?.type ?? '' }}
              <span v-if="allProxies[name]?.udp" class="udp-tag">UDP</span>
            </span>
            <button
              type="button"
              class="delay-btn"
              :style="{ color: delayColor(latestDelay(name)) }"
              @click.stop="testNode(name)"
            >
              {{ testingNode[name] ? '...' : (delayText(latestDelay(name)) || '⚡') }}
            </button>
          </div>
        </div>
      </div>
    </div>

    <template v-if="providers.length > 0">
      <div class="cfw-section-title">{{ app.t('Proxy Providers') }}</div>
      <div class="cfw-card">
        <div v-for="p in providers" :key="p.name" class="cfw-row">
          <div class="cfw-row-label">
            <span class="cfw-row-title">
              {{ p.name }}
              <span class="cfw-badge" style="margin-left: 6px">{{ p.vehicleType }}</span>
            </span>
            <span class="cfw-row-sub">
              {{ p.proxies?.length ?? 0 }} nodes
              <template v-if="p.subscriptionInfo?.Total">
                · {{ formatBytes((p.subscriptionInfo.Upload ?? 0) + (p.subscriptionInfo.Download ?? 0)) }} / {{ formatBytes(p.subscriptionInfo.Total) }}
              </template>
            </span>
          </div>
          <button class="cfw-btn sm" @click="updateProvider(p.name)">{{ app.t('Update') }}</button>
        </div>
      </div>
    </template>
  </div>
</template>

<style scoped>
.proxy-grid {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(185px, 1fr));
  gap: 8px;
  padding: 12px 14px 14px;
}

.proxy-tile {
  text-align: left;
  border: 1px solid var(--mi-outline);
  background: var(--mi-surface-container);
  border-radius: 13px;
  padding: 9px 11px;
  cursor: pointer;
  display: flex;
  flex-direction: column;
  gap: 6px;
  transition: border-color 0.14s ease, background 0.14s ease;
}

.proxy-tile:hover {
  border-color: var(--mi-primary-container);
}

.proxy-tile.selected {
  background: var(--mi-active);
  border-color: var(--mi-primary);
}

.proxy-tile-name {
  font-size: 13px;
  font-weight: 500;
  color: var(--fgc);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.proxy-tile-meta {
  display: flex;
  align-items: center;
  justify-content: space-between;
  font-size: 11px;
  color: var(--mi-muted);
  font-variant-numeric: tabular-nums;
}

.udp-tag {
  font-size: 9.5px;
  font-weight: 600;
  padding: 0 4px;
  border-radius: 4px;
  background: var(--mi-secondary-variant);
  color: var(--mi-muted);
}

.delay-btn {
  border: 0;
  background: transparent;
  padding: 0 2px;
  cursor: pointer;
  font-size: 11px;
  font-weight: 500;
}

.delay-btn:hover {
  text-decoration: underline;
}
</style>
