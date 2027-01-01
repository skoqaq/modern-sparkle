<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from 'vue';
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
const filterQuery = ref('');
const scrollRef = ref<HTMLElement | null>(null);
const DENSITY_STORAGE_KEY = 'cfw.proxyDensity';
const density = ref<'compact' | 'comfortable'>(
  (() => {
    try {
      return localStorage.getItem(DENSITY_STORAGE_KEY) === 'comfortable' ? 'comfortable' : 'compact';
    } catch {
      return 'compact';
    }
  })(),
);
const globalSort = ref<'default' | 'latency' | 'name'>('default');
const testingAll = ref(false);
const scrollTop = ref(0);
const viewportHeight = ref(600);
const containerWidth = ref(720);
let resizeObserver: ResizeObserver | null = null;

function toggleDensity() {
  density.value = density.value === 'compact' ? 'comfortable' : 'compact';
  try {
    localStorage.setItem(DENSITY_STORAGE_KEY, density.value);
  } catch {
    // ignore storage errors
  }
}

function cycleGlobalSort() {
  globalSort.value =
    globalSort.value === 'default'
      ? 'latency'
      : globalSort.value === 'latency'
        ? 'name'
        : 'default';
}

const EXPANDED_STORAGE_KEY = 'cfw.proxyExpandedGroups';

const modes: Array<{ key: ProxyMode | 'script'; label: string }> = [
  { key: 'global', label: 'Global' },
  { key: 'rule', label: 'Rule' },
  { key: 'direct', label: 'Direct' },
  { key: 'script', label: 'Script' },
];

const proxyItemWidthPx = computed(() => {
  const n = Number(app.settings.proxyItemWidth);
  const base = Number.isFinite(n) && n >= 140 && n <= 480 ? n : 220;
  return density.value === 'compact' ? Math.min(base, 185) : Math.max(base, 250);
});

const tileHeightPx = computed(() => (density.value === 'compact' ? 46 : 58));
const tileGapPx = computed(() => (density.value === 'compact' ? 6 : 8));
const showProxyFilterBar = computed(() => app.settings.showProxyFilter !== false);

const miniListWidthPx = computed(() => {
  const raw = app.settings.miniListWidth;
  if (raw === undefined || raw === null || raw === '') return 150;
  const n = Number(raw);
  if (!Number.isFinite(n) || n < 0) return 150;
  return Math.min(320, n);
});

const showMiniRail = computed(() => miniListWidthPx.value > 0);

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

function formatLeafLabel(leaf: MihomoProxyItem): string {
  if (/^\[[^\]]+\]\s*/.test(leaf.name)) {
    return leaf.name;
  }
  return `[${leaf.type}] ${leaf.name}`;
}

function describeNode(name: string): { text: string; udp: boolean } {
  const item = allProxies.value[name];
  if (!item) return { text: '', udp: false };
  const leaf = resolveLeaf(name);
  const udp = Boolean(item.udp || leaf?.udp);
  if (Array.isArray(item.all) && item.all.length > 0 && item.now) {
    if (leaf && leaf.name !== name) {
      return { text: `${item.type} - ${formatLeafLabel(leaf)}`, udp };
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
  if (delay === undefined) return app.t('Check');
  if (delay <= 0) return app.t('delay timeout');
  return `${delay} ms`;
}

function railShort(name: string): string {
  const trimmed = name.trim();
  const m = trimmed.match(/[\p{L}\p{N}]/u);
  if (m) return m[0];
  return Array.from(trimmed)[0] ?? '·';
}

function persistExpanded() {
  try {
    localStorage.setItem(EXPANDED_STORAGE_KEY, JSON.stringify(expanded.value));
  } catch {
    // ignore storage errors
  }
}

function loadSavedExpanded(): Record<string, boolean> | null {
  try {
    const raw = localStorage.getItem(EXPANDED_STORAGE_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as unknown;
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
      return parsed as Record<string, boolean>;
    }
  } catch {
    // ignore
  }
  return null;
}

const orderedRawGroups = computed(() => {
  const isGlobal = app.snapshot.proxyMode === 'global';
  const hideAuto = Boolean(app.settings.hideUnselectableGroup);
  const globalOrder = allProxies.value['GLOBAL']?.all ?? [];
  const orderIdx = new Map<string, number>();
  globalOrder.forEach((n, i) => orderIdx.set(n, i));

  const list = Object.values(allProxies.value).filter((p) => {
    if (!Array.isArray(p.all) || p.all.length === 0) return false;
    if (!isGlobal && p.name === 'GLOBAL') return false;
    if (hideAuto) {
      const t = (p.type || '').toLowerCase();
      if (t === 'urltest' || t === 'url-test' || t === 'fallback' || t === 'loadbalance' || t === 'load-balance') {
        return false;
      }
    }
    return true;
  });

  list.sort((a, b) => {
    if (a.name === 'GLOBAL') return -1;
    if (b.name === 'GLOBAL') return 1;
    const ia = orderIdx.has(a.name) ? orderIdx.get(a.name)! : Number.MAX_SAFE_INTEGER;
    const ib = orderIdx.has(b.name) ? orderIdx.get(b.name)! : Number.MAX_SAFE_INTEGER;
    if (ia !== ib) return ia - ib;
    return a.name.localeCompare(b.name);
  });
  return list;
});

function defaultSortOrder(): 'default' | 'latency' | 'name' {
  if (globalSort.value !== 'default') return globalSort.value;
  const raw = app.settings.proxyOrderBy;
  if (raw === 'latency' || raw === 'name' || raw === 'default') return raw;
  return 'default';
}

const groups = computed(() => {
  const q = showProxyFilterBar.value ? filterQuery.value.trim().toLowerCase() : '';
  const fallbackSort = defaultSortOrder();
  const result = orderedRawGroups.value.map((g) => {
    const hide = Boolean(hideUnavailable.value[g.name]);
    const sort = sortOrder.value[g.name] ?? fallbackSort;
    let members = (g.all ?? []).filter((name) => {
      if (hide && latestDelay(name) === 0) return false;
      if (q && !name.toLowerCase().includes(q) && !g.name.toLowerCase().includes(q)) return false;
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
      g.now && leaf && leaf.name !== g.now ? formatLeafLabel(leaf) : g.now || '';
    return { ...g, members, activeDesc, badge: typeLetter(g.type) };
  });
  return q ? result.filter((g) => g.members.length > 0 || g.name.toLowerCase().includes(q)) : result;
});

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

    if (Object.keys(expanded.value).length === 0) {
      const saved = loadSavedExpanded();
      if (saved && Object.keys(saved).length > 0) {
        expanded.value = saved;
      } else {
        const firstTwo = orderedRawGroups.value.slice(0, 2);
        for (const grp of firstTwo) {
          expanded.value[grp.name] = true;
        }
      }
      if (orderedRawGroups.value[0]) activeJump.value = orderedRawGroups.value[0].name;
    }
  } catch {
    allProxies.value = {};
    providers.value = [];
  }
}

async function onModeClick(key: ProxyMode | 'script') {
  if (key === 'script') {
    app.notify(app.t('Mihomo core does not support legacy script mode.'), true);
    return;
  }
  await app.setMode(key);
}

function contentTop(el: HTMLElement, scroller: HTMLElement): number {
  return el.getBoundingClientRect().top - scroller.getBoundingClientRect().top + scroller.scrollTop;
}

function revealOffset(el: HTMLElement, scroller: HTMLElement, inset: number): number {
  const max = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
  return Math.min(Math.max(0, contentTop(el, scroller) - inset), max);
}

type VirtualRow =
  | { kind: 'header'; key: string; group: (typeof groups.value)[number]; top: number; height: number }
  | {
      kind: 'nodes';
      key: string;
      groupName: string;
      groupNow?: string;
      nodes: string[];
      top: number;
      height: number;
    };

const columnsCount = computed(() => {
  const pad = showMiniRail.value ? 56 : 40;
  const avail = Math.max(200, containerWidth.value - pad);
  return Math.max(1, Math.floor((avail + tileGapPx.value) / (proxyItemWidthPx.value + tileGapPx.value)));
});

const totalVisibleNodes = computed(() =>
  groups.value.reduce((sum, g) => sum + (expanded.value[g.name] ? g.members.length : 0), 0),
);

const useVirtualization = computed(() => totalVisibleNodes.value > 60);

const virtualLayout = computed(() => {
  const rows: VirtualRow[] = [];
  const cols = columnsCount.value;
  const headerH = 44;
  const nodeRowH = tileHeightPx.value + tileGapPx.value;
  let y = 12;
  for (const g of groups.value) {
    rows.push({ kind: 'header', key: `h:${g.name}`, group: g, top: y, height: headerH });
    y += headerH + 6;
    if (expanded.value[g.name]) {
      for (let i = 0; i < g.members.length; i += cols) {
        rows.push({
          kind: 'nodes',
          key: `n:${g.name}:${i}`,
          groupName: g.name,
          groupNow: g.now,
          nodes: g.members.slice(i, i + cols),
          top: y,
          height: nodeRowH,
        });
        y += nodeRowH;
      }
      y += 10;
    }
  }
  return { rows, totalHeight: y + 12 };
});

const visibleVirtualRows = computed(() => {
  const rows = virtualLayout.value.rows;
  if (!useVirtualization.value) return rows;
  const minY = scrollTop.value - 260;
  const maxY = scrollTop.value + viewportHeight.value + 260;
  return rows.filter((r) => r.top + r.height >= minY && r.top <= maxY);
});

async function testAllGroups() {
  if (testingAll.value) return;
  testingAll.value = true;
  try {
    for (const g of groups.value) {
      await testGroup(g.name);
    }
  } finally {
    testingAll.value = false;
  }
}

function onScrollGroups() {
  const scroller = scrollRef.value;
  if (!scroller) return;
  scrollTop.value = scroller.scrollTop;
  viewportHeight.value = scroller.clientHeight;
  if (useVirtualization.value) {
    const line = scroller.scrollTop + 20;
    let current = '';
    for (const r of virtualLayout.value.rows) {
      if (r.kind === 'header' && r.top <= line) current = r.group.name;
    }
    if (current) activeJump.value = current;
    return;
  }
  const blocks = scroller.querySelectorAll<HTMLElement>('.group-block[data-group]');
  const line = scroller.scrollTop + 12;
  let current = '';
  for (const el of blocks) {
    if (contentTop(el, scroller) <= line) {
      current = el.dataset.group || '';
    }
  }
  if (current) activeJump.value = current;
}

function toggleGroup(name: string) {
  expanded.value[name] = !expanded.value[name];
  activeJump.value = name;
  persistExpanded();
}

function jumpTo(name: string) {
  activeJump.value = name;
  expanded.value[name] = true;
  persistExpanded();
  void nextTick(() => {
    const scroller = scrollRef.value;
    if (!scroller) return;
    if (useVirtualization.value) {
      const hdr = virtualLayout.value.rows.find((r) => r.kind === 'header' && r.group.name === name);
      if (hdr) scroller.scrollTop = Math.max(0, hdr.top - 8);
      return;
    }
    const el = scroller.querySelector<HTMLElement>(`[data-group="${CSS.escape(name)}"]`);
    if (el) {
      scroller.scrollTop = revealOffset(el, scroller, 8);
    }
  });
}

function locateActiveNode(groupName: string) {
  expanded.value[groupName] = true;
  persistExpanded();
  void nextTick(() => {
    const scroller = scrollRef.value;
    if (!scroller) return;
    if (useVirtualization.value) {
      const grp = groups.value.find((g) => g.name === groupName);
      if (!grp?.now) return;
      const row = virtualLayout.value.rows.find(
        (r) => r.kind === 'nodes' && r.groupName === groupName && r.nodes.includes(grp.now!),
      );
      if (row) scroller.scrollTop = Math.max(0, row.top - 120);
      return;
    }
    const groupEl = scroller.querySelector<HTMLElement>(`[data-group="${CSS.escape(groupName)}"]`);
    const active = groupEl?.querySelector<HTMLElement>('.proxy-card.selected');
    if (active) {
      scroller.scrollTop = revealOffset(active, scroller, 160);
    }
  });
}

function cycleSort(name: string) {
  const cur = sortOrder.value[name] ?? defaultSortOrder();
  const next = cur === 'default' ? 'latency' : cur === 'latency' ? 'name' : 'default';
  sortOrder.value[name] = next;
  const label = next === 'default' ? app.t('Default') : next === 'latency' ? app.t('Latency') : app.t('Name');
  app.notify(`${name} · ${app.t('Sort')}: ${label}`);
}

async function selectProxy(groupName: string, proxyName: string) {
  if (!window.cfw) return;
  await app.runTask(async () => {
    await window.cfw!.mihomoRequest('PUT', `/proxies/${encodeURIComponent(groupName)}`, {
      name: proxyName,
    });
    await window.cfw!.profilesSaveSelected(groupName, proxyName).catch(() => undefined);

    const breakMode =
      typeof app.settings.breakConnectionsMode === 'string'
        ? app.settings.breakConnectionsMode
        : app.settings.breakConnections
          ? 'all'
          : 'none';
    if (breakMode === 'all') {
      await window.cfw!.mihomoRequest('DELETE', '/connections').catch(() => undefined);
    } else if (breakMode === 'chain') {
      const res = await window.cfw!
        .mihomoRequest<{ connections?: Array<{ id: string; chains?: string[] }> }>(
          'GET',
          '/connections',
        )
        .catch(() => ({ connections: [] }));
      const matching = (res?.connections ?? []).filter(
        (c) => Array.isArray(c.chains) && c.chains.includes(groupName),
      );
      await Promise.all(
        matching.map((c) =>
          window.cfw!
            .mihomoRequest('DELETE', `/connections/${encodeURIComponent(c.id)}`)
            .catch(() => undefined),
        ),
      );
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
    // Match CFW 0.20.21: a delay timeout is shown on the card, not as a toast.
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

async function healthCheckProvider(name: string) {
  await app.runTask(async () => {
    await window.cfw!.mihomoRequest(
      'GET',
      `/providers/proxies/${encodeURIComponent(name)}/healthcheck`,
    );
    await refresh();
  });
}

onMounted(() => {
  void refresh();
  const el = scrollRef.value;
  if (el && typeof ResizeObserver !== 'undefined') {
    viewportHeight.value = el.clientHeight || 600;
    containerWidth.value = el.clientWidth || 720;
    resizeObserver = new ResizeObserver((entries) => {
      const rect = entries[0]?.contentRect;
      if (rect) {
        viewportHeight.value = rect.height || 600;
        containerWidth.value = rect.width || 720;
      }
    });
    resizeObserver.observe(el);
  }
});

onBeforeUnmount(() => {
  resizeObserver?.disconnect();
  resizeObserver = null;
});
</script>

<template>
  <div class="proxies-page">
    <!-- Top 4-button Mode Switcher -->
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
      <div v-if="showProxyFilterBar" class="proxy-filter-bar">
        <input
          v-model="filterQuery"
          class="cfw-input proxy-filter-input"
          :placeholder="app.t('Filter proxies...')"
        />
        <button
          v-if="filterQuery"
          type="button"
          class="cfw-icon-btn"
          :title="app.t('Clear')"
          @click="filterQuery = ''"
        >
          ×
        </button>
        <button
          type="button"
          class="cfw-btn sm"
          :title="app.t('Sort')"
          @click="cycleGlobalSort"
        >
          {{ globalSort === 'latency' ? app.t('Latency') : globalSort === 'name' ? app.t('Name') : app.t('Default') }}
        </button>
        <button
          type="button"
          class="cfw-btn sm"
          :disabled="testingAll || groups.length === 0"
          :title="app.t('Test latency')"
          @click="testAllGroups"
        >
          {{ testingAll ? '...' : app.t('Test latency') }}
        </button>
        <button
          type="button"
          class="cfw-btn sm"
          :title="density === 'compact' ? 'Comfortable' : 'Compact'"
          @click="toggleDensity"
        >
          {{ density === 'compact' ? (app.snapshot.locale === 'zh-CN' ? '紧凑' : 'Compact') : (app.snapshot.locale === 'zh-CN' ? '舒适' : 'Comfort') }}
        </button>
      </div>
    </div>

    <div class="proxies-body">
      <div
        ref="scrollRef"
        class="groups-scroll"
        :style="{ paddingRight: showMiniRail ? '36px' : '20px' }"
        @scroll="onScrollGroups"
      >
        <div
          v-if="groups.length === 0"
          class="cfw-empty"
        >
          {{ app.t('No proxy group in this profile') }}
        </div>
        <div
          v-else-if="useVirtualization"
          class="virtual-list"
          :style="{ height: `${virtualLayout.totalHeight}px`, position: 'relative' }"
        >
          <template v-for="row in visibleVirtualRows" :key="row.key">
            <div
              v-if="row.kind === 'header'"
              class="group-header virtual-row"
              :style="{ top: `${row.top}px`, height: `${row.height}px` }"
              role="button"
              tabindex="0"
              :aria-expanded="Boolean(expanded[row.group.name])"
              @click="toggleGroup(row.group.name)"
              @keydown.enter.prevent="toggleGroup(row.group.name)"
              @keydown.space.prevent="toggleGroup(row.group.name)"
            >
              <div class="group-header-left">
                <span class="group-name">{{ row.group.name }}</span>
                <span class="type-pill" :class="row.group.badge.cls">{{ row.group.badge.ch }}</span>
                <span class="group-now">{{ row.group.activeDesc }}</span>
              </div>
              <div class="group-header-right" @click.stop>
                <button class="cfw-icon-btn" :title="app.t('Locate active node')" @click="locateActiveNode(row.group.name)">
                  <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
                    <circle cx="11" cy="11" r="7" />
                    <line x1="21" y1="21" x2="16.65" y2="16.65" />
                  </svg>
                </button>
                <button v-if="expanded[row.group.name]" class="cfw-icon-btn" :title="app.t('Sort')" @click="cycleSort(row.group.name)">
                  <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
                    <path d="M3 6h18M6 12h12M10 18h4" />
                  </svg>
                </button>
                <button class="cfw-icon-btn" :disabled="testing[row.group.name]" :title="app.t('Test latency')" @click="testGroup(row.group.name)">
                  <svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
                    <path d="M13 2L3 14h7l-1 8 10-12h-7l1-8z" />
                  </svg>
                </button>
              </div>
            </div>
            <div
              v-else
              class="proxy-grid virtual-row"
              :style="{
                top: `${row.top}px`,
                height: `${tileHeightPx}px`,
                gap: `${tileGapPx}px`,
                gridTemplateColumns: `repeat(${columnsCount}, minmax(0, 1fr))`,
              }"
            >
              <div
                v-for="name in row.nodes"
                :key="name"
                class="proxy-card"
                :class="{ selected: row.groupNow === name }"
                :style="{ height: `${tileHeightPx}px`, minHeight: `${tileHeightPx}px` }"
                role="button"
                tabindex="0"
                @click="selectProxy(row.groupName, name)"
                @keydown.enter.prevent="selectProxy(row.groupName, name)"
                @keydown.space.prevent="selectProxy(row.groupName, name)"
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
          </template>
        </div>
        <template v-else>
        <div
          v-for="g in groups"
          :key="g.name"
          class="group-block"
          :data-group="g.name"
        >
          <div
            class="group-header"
            role="button"
            tabindex="0"
            :aria-expanded="Boolean(expanded[g.name])"
            @click="toggleGroup(g.name)"
            @keydown.enter.prevent="toggleGroup(g.name)"
            @keydown.space.prevent="toggleGroup(g.name)"
          >
            <div class="group-header-left">
              <span class="group-name">{{ g.name }}</span>
              <span class="type-pill" :class="g.badge.cls">{{ g.badge.ch }}</span>
              <span class="group-now">{{ g.activeDesc }}</span>
            </div>
            <div class="group-header-right" @click.stop>
              <button
                class="cfw-icon-btn"
                :title="app.t('Locate active node')"
                @click="locateActiveNode(g.name)"
              >
                <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
                  <circle cx="11" cy="11" r="7" />
                  <line x1="21" y1="21" x2="16.65" y2="16.65" />
                </svg>
              </button>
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
                :title="app.t('Test latency')"
                :aria-label="app.t('Test latency')"
                @click="testGroup(g.name)"
              >
                <svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
                  <path d="M5.015625 12.984375Q8.015625 9.984375 12.328125 10.125L11.015625 12.984375Q10.03125 13.125 8.859375 13.7109375Q7.6875 14.296875 6.984375 15.0ZM17.015625 15.0Q16.5 14.484375 15.796875 14.015625L16.359375 11.109375Q17.859375 11.859375 18.984375 12.984375ZM21.0 11.015625Q19.171875 9.1875 16.875 8.25L17.390625 5.4375Q18.75 5.953125 20.390625 6.984375Q22.03125 8.015625 23.015625 9.0ZM0.984375 9.0Q3.75 6.234375 7.3828125 5.1328125Q11.015625 4.03125 14.71875 4.6875L13.546875 7.359375Q10.6875 6.984375 7.8984375 7.9453125Q5.109375 8.90625 3.0 11.015625ZM15.890625 5.015625Q16.40625 5.015625 16.40625 5.484375L13.96875 18.375V18.421875Q13.828125 19.078125 13.265625 19.546875Q12.703125 20.015625 12.0 20.015625Q11.15625 20.015625 10.5703125 19.4296875Q9.984375 18.84375 9.984375 18.0Q9.984375 17.484375 10.21875 17.015625L15.421875 5.390625Q15.5625 5.015625 15.890625 5.015625Z" />
                </svg>
              </button>
            </div>
          </div>

          <div
            v-if="expanded[g.name]"
            class="proxy-grid"
            :style="{ gridTemplateColumns: `repeat(auto-fill, minmax(${proxyItemWidthPx}px, 1fr))` }"
          >
            <div
              v-for="name in g.members"
              :key="name"
              class="proxy-card"
              :class="{ selected: g.now === name }"
              role="button"
              tabindex="0"
              @click="selectProxy(g.name, name)"
              @keydown.enter.prevent="selectProxy(g.name, name)"
              @keydown.space.prevent="selectProxy(g.name, name)"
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
        </template>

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
                  {{ p.proxies?.length ?? 0 }} {{ app.t('nodes') }}
                  <template v-if="p.subscriptionInfo?.Total">
                    · {{ formatBytes((p.subscriptionInfo.Upload ?? 0) + (p.subscriptionInfo.Download ?? 0)) }} / {{ formatBytes(p.subscriptionInfo.Total) }}
                  </template>
                </span>
              </div>
              <div class="cfw-row-right">
                <button class="cfw-btn sm" @click="healthCheckProvider(p.name)">
                  {{ app.t('Health check') }}
                </button>
                <button class="cfw-btn sm primary" @click="updateProvider(p.name)">
                  {{ app.t('Update') }}
                </button>
              </div>
            </div>
          </div>
        </template>
      </div>

      <!-- Right vertical quick-jump group rail -->
      <aside
        v-if="showMiniRail"
        class="group-rail"
        :class="{ expanded: railHovered }"
        :style="railHovered ? { width: `${miniListWidthPx}px` } : undefined"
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
  min-height: 80px;
  flex: 0 0 auto;
  padding: 16px 20px;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  border-bottom: 1px solid var(--bc);
}

.mode-btns {
  display: flex;
  align-items: center;
  justify-content: space-between;
  width: 100%;
  max-width: 600px;
  background: var(--mi-secondary-variant);
  border-radius: 10px;
  padding: 4px;
  gap: 8px;
}

.mode-btn {
  border: 0;
  border-radius: 6px;
  width: 120px;
  height: 40px;
  background: var(--mi-surface-container);
  color: var(--fgc);
  font-size: 15px;
  font-weight: 500;
  cursor: pointer;
  transition: background 0.14s ease, color 0.14s ease;
}

.mode-btn:hover:not(.selected) {
  background: var(--mi-surface-container-high);
}

.mode-btn.selected {
  background: var(--mi-primary);
  color: var(--mi-on-primary);
}

.virtual-row {
  position: absolute;
  left: 0;
  right: 0;
}

.proxy-filter-bar {
  display: flex;
  align-items: center;
  gap: 6px;
  margin-top: 8px;
  width: 100%;
  max-width: 600px;
}

.proxy-filter-input {
  flex: 1;
  height: 32px;
  font-size: 12.5px;
  padding: 4px 10px;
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
  overflow-anchor: none;
  padding: 8px 36px 20px 20px;
}

.group-block {
  margin-bottom: 4px;
}

.group-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  min-height: 44px;
  padding: 6px 10px;
  border-radius: 10px;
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
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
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
  grid-template-columns: repeat(auto-fill, minmax(220px, 1fr));
  gap: 10px;
  padding: 4px 6px 12px;
}

.proxy-card {
  position: relative;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  background: var(--mi-surface-container);
  border-radius: 12px;
  padding: 11px 14px 11px 16px;
  cursor: pointer;
  overflow: hidden;
  border: 1px solid var(--bc);
  transition: border-color 0.12s ease;
}

.proxy-card:hover {
  border-color: var(--mi-primary);
}

.proxy-card.selected::before {
  content: '';
  position: absolute;
  left: 0;
  top: 0;
  bottom: 0;
  width: 3.5px;
  background: var(--mi-primary);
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
  flex-wrap: wrap;
  gap: 6px;
  font-size: 11.5px;
  line-height: 1.4;
  color: var(--mi-muted);
}

.proxy-card-chain {
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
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
  right: 10px;
  bottom: 0;
  width: 24px;
  display: flex;
  flex-direction: column;
  gap: 1px;
  overflow-y: auto;
  scrollbar-width: none;
  padding: 4px 2px;
  background: transparent;
  transition: width 0.14s ease, background 0.14s ease;
  z-index: 20;
}

.group-rail::-webkit-scrollbar {
  display: none;
}

.group-rail.expanded {
  width: 150px;
  background: var(--mi-surface-container);
  border-left: 1px solid var(--bc);
  padding: 6px 6px;
}

.rail-item {
  border: 0;
  background: transparent;
  color: var(--mi-muted);
  font-size: 12px;
  line-height: 18px;
  height: 22px;
  padding: 0 4px;
  border-radius: 6px;
  cursor: pointer;
  text-align: center;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  flex: 0 0 auto;
}

.group-rail.expanded .rail-item {
  color: var(--fgc);
  font-size: 12.5px;
  height: 25px;
  line-height: 25px;
  text-align: left;
  padding: 0 8px;
}

.rail-item:hover {
  background: var(--mi-field);
}

.rail-item.active {
  color: var(--fgc);
  font-weight: 650;
}

.proxy-card:focus-visible,
.group-header:focus-visible,
.mode-btn:focus-visible,
.rail-item:focus-visible,
.cfw-icon-btn:focus-visible {
  outline: 2px solid var(--mi-primary);
  outline-offset: 2px;
}

.virtual-row {
  position: absolute;
  left: 0;
  right: 0;
}

.proxy-filter-bar {
  display: flex;
  align-items: center;
  gap: 6px;
  width: 100%;
  max-width: 720px;
  margin-top: 8px;
}
</style>
