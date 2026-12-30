<script setup lang="ts">
import { computed, onMounted, ref } from 'vue';
import type { MihomoProxyItem, MihomoProxyProvider, ProxyMode } from '@shared/types';
import { formatBytes, useAppStore } from '../stores/app';

const app = useAppStore();
const allProxies = ref<Record<string, MihomoProxyItem>>({});
const providers = ref<MihomoProxyProvider[]>([]);
const expanded = ref<Record<string, boolean>>({});
const hideUnavailable = ref<Record<string, boolean>>({});
const sortOrder = ref<Record<string, 'default' | 'latency' | 'name'>>({});
const testing = ref<Record<string, boolean>>({});
const testingNode = ref<Record<string, boolean>>({});
const activeJump = ref('');
const railHovered = ref(false);

const modes: Array<{ key: ProxyMode | 'script'; label: string }> = [
  { key: 'global', label: 'Global' },
  { key: 'rule', label: 'Rule' },
  { key: 'direct', label: 'Direct' },
  { key: 'script', label: 'Script' },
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

function typeLetter(type?: string): { ch: string; cls: string } {
  const t = (type || '').toLowerCase();
  if (t.includes('url')) return { ch: 'U', cls: 'u' };
  if (t.includes('fallback')) return { ch: 'F', cls: 'f' };
  if (t.includes('load')) return { ch: 'L', cls: 'l' };
  return { ch: 'S', cls: 's' };
}

function resolveLeaf(name: string, depth = 0): MihomoProxyItem | undefined {
  const item = allProxies.value[name];
  if (!item || depth >= 6) return item;
  if (item.now && allProxies.value[item.now]) {
    return resolveLeaf(item.now, depth + 1);
  }
  return item;
}

function describeNode(name: string): { text: string; udp: boolean } {
  const item = allProxies.value[name];
  if (!item) return { text: '', udp: false };
  const leaf = resolveLeaf(name);
  const udp = Boolean(item.udp || leaf?.udp);
  if (Array.isArray(item.all) && item.all.length > 0 && item.now) {
    if (leaf && leaf.name !== name) {
      return { text: `${item.type} - [${leaf.type}] ${leaf.name}`, udp };
    }
    return { text: `${item.type} - ${item.now}`, udp };
  }
  return { text: item.type || '', udp };
}

function latestDelay(name: string): number | undefined {
  const item = allProxies.value[name];
  const hist = item?.history;
  if (hist && hist.length > 0) return hist[hist.length - 1]?.delay;
  return undefined;
}

function delayColor(delay?: number): string {
  if (delay === undefined) return 'var(--fgc)';
  if (delay <= 0) return 'var(--mi-muted)';
  if (delay < 250) return 'var(--mi-success)';
  if (delay < 600) return 'var(--mi-warning)';
  return 'var(--mi-expired)';
}

function delayText(delay?: number): string {
  if (delay === undefined) return 'Check';
  if (delay <= 0) return 'Timeout';
  return `${delay} ms`;
}

function railShort(name: string): string {
  const m = Array.from(name.trim());
  return m[0] ?? '·';
}

async function refresh() {
  if (!window.cfw) return;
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

    // Match original MIUIX: expand only the first non-GLOBAL group on initial load
    if (Object.keys(expanded.value).length === 0) {
      const firstGroup = Object.values(allProxies.value).find(
        (p) => Array.isArray(p.all) && p.all.length > 0 && p.name !== 'GLOBAL',
      );
      if (firstGroup) {
        expanded.value[firstGroup.name] = true;
        activeJump.value = firstGroup.name;
      }
    }
  } catch {
    allProxies.value = {};
    providers.value = [];
  }
}

const groups = computed(() => {
  const isGlobal = app.snapshot.proxyMode === 'global';
  const list = Object.values(allProxies.value).filter((p) => {
    if (!Array.isArray(p.all) || p.all.length === 0) return false;
    if (!isGlobal && p.name === 'GLOBAL') return false;
    return true;
  });
  return list.map((g) => {
    const hide = Boolean(hideUnavailable.value[g.name]);
    const sort = sortOrder.value[g.name] ?? 'default';
    let members = (g.all ?? []).filter((name) => {
      if (hide && latestDelay(name) === 0) return false;
      return true;
    });
    if (sort === 'name') {
      members = [...members].sort((a, b) => a.localeCompare(b));
    } else if (sort === 'latency') {
      members = [...members].sort((a, b) => {
        const da = latestDelay(a);
        const db = latestDelay(b);
        return (da && da > 0 ? da : 99999) - (db && db > 0 ? db : 99999);
      });
    }
    const leaf = g.now ? resolveLeaf(g.now) : undefined;
    const activeDesc =
      g.now && leaf && leaf.name !== g.now ? `[${leaf.type}] ${leaf.name}` : g.now || '';
    return { ...g, members, activeDesc, badge: typeLetter(g.type) };
  });
});

async function onModeClick(key: ProxyMode | 'script') {
  if (key === 'script') {
    app.notify('Mihomo core does not support legacy script mode.', true);
    return;
  }
  await app.setMode(key);
}

function toggleGroup(name: string) {
  expanded.value[name] = !expanded.value[name];
  activeJump.value = name;
}

function jumpTo(name: string) {
  activeJump.value = name;
  expanded.value[name] = true;
  window.setTimeout(() => {
    const el = document.querySelector(`[data-group="${CSS.escape(name)}"]`);
    el?.scrollIntoView({ behavior: 'smooth', block: 'start' });
  }, 40);
}

function cycleSort(name: string) {
  const cur = sortOrder.value[name] ?? 'default';
  const next = cur === 'default' ? 'latency' : cur === 'latency' ? 'name' : 'default';
  sortOrder.value[name] = next;
  app.notify(`${name} · ${app.t('Sort')}: ${next}`);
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
    await refresh();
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

async function updateProvider(name: string) {
  await app.runTask(async () => {
    await window.cfw!.mihomoRequest('PUT', `/providers/proxies/${encodeURIComponent(name)}`);
    await refresh();
  });
}

onMounted(() => {
  void refresh();
});
</script>

<template>
  <div class="proxies-page">
    <!-- Top 4-button MIUIX Mode Switcher -->
    <div id="main-mode-switcher">
      <div class="mode-btns">
        <button
          v-for="m in modes"
          :key="m.key"
          class="mode-btn"
          :class="{ selected: app.snapshot.proxyMode === m.key }"
          @click="onModeClick(m.key)"
        >
          {{ app.t(m.label) }}
        </button>
      </div>
    </div>

    <div class="proxies-body">
      <div class="groups-scroll">
        <div
          v-for="g in groups"
          :key="g.name"
          class="group-block"
          :data-group="g.name"
        >
          <div class="group-header" @click="toggleGroup(g.name)">
            <div class="group-header-left">
              <span class="group-name">{{ g.name }}</span>
              <span class="type-pill" :class="g.badge.cls">{{ g.badge.ch }}</span>
              <span class="group-now">{{ g.activeDesc }}</span>
            </div>
            <div class="group-header-right" @click.stop>
              <button
                v-if="expanded[g.name]"
                class="cfw-icon-btn"
                :class="{ active: hideUnavailable[g.name] }"
                :title="app.t('Hide Unavailable')"
                @click="hideUnavailable[g.name] = !hideUnavailable[g.name]"
              >
                <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
                  <path d="M17.94 17.94A10.94 10.94 0 0 1 12 20c-7 0-11-8-11-8a21.8 21.8 0 0 1 5.06-5.94M9.9 4.24A9.12 9.12 0 0 1 12 4c7 0 11 8 11 8a21.8 21.8 0 0 1-2.16 3.19" />
                  <line x1="1" y1="1" x2="23" y2="23" />
                </svg>
              </button>
              <button
                v-if="expanded[g.name]"
                class="cfw-icon-btn"
                :title="app.t('Sort')"
                @click="cycleSort(g.name)"
              >
                <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
                  <path d="M3 6h18M6 12h12M10 18h4" />
                </svg>
              </button>
              <button
                class="cfw-icon-btn"
                :disabled="testing[g.name]"
                :title="app.t('Latency')"
                @click="testGroup(g.name)"
              >
                <svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor">
                  <path d="M12 2L4.5 6.3v8.4L12 19l7.5-4.3V6.3L12 2zm1 12h-2v-2h2v2zm0-4h-2V6h2v4z" />
                </svg>
              </button>
            </div>
          </div>

          <div v-if="expanded[g.name]" class="proxy-grid">
            <div
              v-for="name in g.members"
              :key="name"
              class="proxy-card"
              :class="{ selected: g.now === name }"
              @click="selectProxy(g.name, name)"
            >
              <div class="proxy-card-left">
                <div class="proxy-card-name">{{ name }}</div>
                <div class="proxy-card-sub">
                  <span class="proxy-card-chain">{{ describeNode(name).text }}</span>
                  <span v-if="describeNode(name).udp" class="udp-box">UDP</span>
                </div>
              </div>
              <button
                type="button"
                class="proxy-delay-btn"
                :style="{ color: delayColor(latestDelay(name)) }"
                @click.stop="testNode(name)"
              >
                {{ testingNode[name] ? '...' : delayText(latestDelay(name)) }}
              </button>
            </div>
          </div>
        </div>

        <template v-if="providers.length > 0">
          <div class="cfw-section-title" style="margin-top: 16px">{{ app.t('Proxy Providers') }}</div>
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

      <!-- Right vertical quick-jump group rail -->
      <aside
        class="group-rail"
        :class="{ expanded: railHovered }"
        @mouseenter="railHovered = true"
        @mouseleave="railHovered = false"
      >
        <button
          v-for="g in groups"
          :key="g.name"
          type="button"
          class="rail-item"
          :class="{ active: activeJump === g.name }"
          :title="g.name"
          @click="jumpTo(g.name)"
        >
          {{ railHovered ? g.name : railShort(g.name) }}
        </button>
      </aside>
    </div>
  </div>
</template>

<style scoped>
.proxies-page {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
}

#main-mode-switcher {
  padding: 2px 0 12px;
  flex: 0 0 auto;
}

.mode-btns {
  display: grid;
  grid-template-columns: repeat(4, minmax(0, 1fr));
  gap: 12px;
  background: var(--mi-secondary-variant);
  border-radius: 14px;
  padding: 6px;
}

.mode-btn {
  border: 0;
  border-radius: 11px;
  height: 44px;
  background: var(--mi-surface-container);
  color: var(--fgc);
  font-size: 16px;
  font-weight: 560;
  cursor: pointer;
  transition: background 0.14s ease, color 0.14s ease;
}

.mode-btn.selected {
  background: var(--mi-primary);
  color: var(--mi-on-primary);
}

.proxies-body {
  flex: 1;
  min-height: 0;
  position: relative;
  display: flex;
}

.groups-scroll {
  flex: 1;
  min-width: 0;
  overflow-y: auto;
  padding-right: 34px;
  padding-bottom: 18px;
}

.group-block {
  margin-bottom: 6px;
}

.group-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  min-height: 46px;
  padding: 6px 10px;
  border-radius: 12px;
  cursor: pointer;
  transition: background 0.12s ease;
}

.group-header:hover {
  background: var(--mi-surface-container-high);
}

.group-header-left {
  display: flex;
  align-items: center;
  gap: 8px;
  min-width: 0;
  flex: 1;
}

.group-name {
  font-size: 16px;
  font-weight: 580;
  color: var(--fgc);
  white-space: nowrap;
}

.type-pill {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 20px;
  height: 20px;
  border-radius: 5px;
  font-size: 11.5px;
  font-weight: 700;
  color: #fff;
  flex: 0 0 20px;
}

.type-pill.s {
  background: #2ab779;
}

.type-pill.u {
  background: #3482ff;
}

.type-pill.f {
  background: #e68a00;
}

.type-pill.l {
  background: #8b5cf6;
}

.group-now {
  font-size: 13px;
  color: var(--mi-muted);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.group-header-right {
  display: flex;
  align-items: center;
  gap: 4px;
  flex: 0 0 auto;
}

.proxy-grid {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 10px;
  padding: 4px 6px 12px;
}

@media (max-width: 560px) {
  .proxy-grid {
    grid-template-columns: minmax(0, 1fr);
  }
}

.proxy-card {
  position: relative;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  background: var(--mi-surface-container);
  border-radius: 14px;
  padding: 11px 14px 11px 16px;
  cursor: pointer;
  overflow: hidden;
  border: 1px solid transparent;
  transition: border-color 0.12s ease, box-shadow 0.12s ease;
}

.proxy-card:hover {
  border-color: var(--mi-outline);
}

.proxy-card.selected::before {
  content: '';
  position: absolute;
  left: 0;
  top: 0;
  bottom: 0;
  width: 4px;
  background: var(--mi-primary);
  border-radius: 4px 0 0 4px;
}

.proxy-card-left {
  min-width: 0;
  flex: 1;
  display: flex;
  flex-direction: column;
  gap: 4px;
}

.proxy-card-name {
  font-size: 14px;
  font-weight: 480;
  color: var(--fgc);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.proxy-card-sub {
  display: flex;
  align-items: center;
  gap: 6px;
  font-size: 11.5px;
  color: var(--mi-muted);
  min-width: 0;
}

.proxy-card-chain {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.udp-box {
  font-size: 10px;
  font-weight: 500;
  padding: 0 4px;
  border: 1px solid var(--mi-outline);
  border-radius: 4px;
  color: var(--mi-muted);
  flex: 0 0 auto;
}

.proxy-delay-btn {
  border: 0;
  background: transparent;
  padding: 4px 2px;
  font-size: 12.5px;
  font-weight: 500;
  cursor: pointer;
  white-space: nowrap;
  flex: 0 0 auto;
  font-variant-numeric: tabular-nums;
}

.proxy-delay-btn:hover {
  text-decoration: underline;
}

/* Right vertical quick-jump rail */
.group-rail {
  position: absolute;
  top: 0;
  right: -12px;
  bottom: 0;
  width: 28px;
  display: flex;
  flex-direction: column;
  gap: 1px;
  overflow-y: auto;
  padding: 2px;
  border-radius: 10px;
  background: transparent;
  transition: width 0.16s ease, background 0.16s ease, box-shadow 0.16s ease;
  z-index: 20;
}

.group-rail.expanded {
  width: 176px;
  background: var(--mi-surface-container);
  box-shadow: -4px 4px 20px rgba(0, 0, 0, 0.14);
  padding: 6px;
}

.rail-item {
  border: 0;
  background: transparent;
  color: var(--mi-muted);
  font-size: 12px;
  padding: 3px 4px;
  border-radius: 6px;
  cursor: pointer;
  text-align: center;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  flex: 0 0 auto;
}

.group-rail.expanded .rail-item {
  text-align: left;
  padding: 5px 8px;
}

.rail-item:hover {
  background: var(--mi-field);
  color: var(--fgc);
}

.rail-item.active {
  color: var(--fgc);
  font-weight: 600;
}
</style>
