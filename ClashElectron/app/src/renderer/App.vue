<script setup lang="ts">
import { computed, onMounted } from 'vue';
import { useRoute } from 'vue-router';
import { useAppStore } from './stores/app';

const app = useAppStore();
const route = useRoute();

const navItems = [
  { path: '/home/general', label: 'General', icon: 'grid' },
  { path: '/home/proxy', label: 'Proxies', icon: 'globe' },
  { path: '/home/server', label: 'Profiles', icon: 'folder' },
  { path: '/home/log', label: 'Logs', icon: 'file' },
  { path: '/home/connection', label: 'Connections', icon: 'link' },
  { path: '/home/router', label: 'Rules', icon: 'route' },
  { path: '/home/setting', label: 'Settings', icon: 'settings' },
  { path: '/home/about', label: 'Core', icon: 'cpu' },
];

const currentTitle = computed(() => {
  const hit = navItems.find((n) => route.path.startsWith(n.path));
  return hit ? app.t(hit.label) : 'CFW Mihomo';
});

const sparkMax = computed(() =>
  Math.max(1024, ...app.downSamples, ...app.upSamples),
);

function buildPath(samples: number[]): string {
  const w = 136;
  const h = 26;
  const max = sparkMax.value;
  return samples
    .map((v, i) => {
      const x = (i / (samples.length - 1)) * w;
      const y = h - Math.min(1, v / max) * (h - 2) - 1;
      return `${i === 0 ? 'M' : 'L'}${x.toFixed(1)},${y.toFixed(1)}`;
    })
    .join(' ');
}

const downPath = computed(() => buildPath(app.downSamples));
const upPath = computed(() => buildPath(app.upSamples));

const modeLabel = computed(() => {
  const m = app.snapshot.proxyMode;
  if (m === 'global') return app.t('Global');
  if (m === 'direct') return app.t('Direct');
  return app.t('Rule');
});

onMounted(() => {
  void app.init();
});
</script>

<template>
  <div class="cfw-shell">
    <aside class="cfw-sidebar">
      <div class="cfw-brand">
        <div class="cfw-brand-icon">
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linejoin="round">
            <path d="M12 3l8 9-8 9-8-9 8-9z" />
          </svg>
        </div>
        <div>
          <div class="cfw-brand-name">CFW Mihomo</div>
          <div class="cfw-brand-sub">{{ app.snapshot.edition }} · {{ app.snapshot.version }}</div>
        </div>
      </div>

      <div class="cfw-telemetry">
        <svg class="cfw-spark" viewBox="0 0 136 26" preserveAspectRatio="none">
          <path :d="upPath" fill="none" stroke="var(--mi-warning)" stroke-width="1.4" stroke-opacity="0.7" />
          <path :d="downPath" fill="none" stroke="var(--mi-primary)" stroke-width="1.7" />
        </svg>
        <div class="cfw-rates">
          <div class="cfw-rate-row">
            <span>↑</span>
            <span class="cfw-rate-val">{{ app.formattedUp }}</span>
          </div>
          <div class="cfw-rate-row">
            <span>↓</span>
            <span class="cfw-rate-val">{{ app.formattedDown }}</span>
          </div>
        </div>
      </div>

      <nav class="cfw-nav">
        <RouterLink v-for="item in navItems" :key="item.path" :to="item.path" class="cfw-nav-item">
          <svg v-if="item.icon === 'grid'" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
            <rect x="3" y="3" width="7" height="7" rx="1.5" />
            <rect x="14" y="3" width="7" height="7" rx="1.5" />
            <rect x="3" y="14" width="7" height="7" rx="1.5" />
            <rect x="14" y="14" width="7" height="7" rx="1.5" />
          </svg>
          <svg v-else-if="item.icon === 'globe'" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
            <circle cx="12" cy="12" r="9" />
            <path d="M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18" />
          </svg>
          <svg v-else-if="item.icon === 'folder'" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
            <path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7z" />
          </svg>
          <svg v-else-if="item.icon === 'file'" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
            <path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z" />
            <path d="M14 2v6h6M8 13h8M8 17h6" />
          </svg>
          <svg v-else-if="item.icon === 'link'" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
            <path d="M7 17L17 7M17 7H9M17 7v8" />
          </svg>
          <svg v-else-if="item.icon === 'route'" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
            <circle cx="6" cy="6" r="2.5" />
            <circle cx="18" cy="18" r="2.5" />
            <path d="M8.5 6H14a4 4 0 0 1 0 8h-4a4 4 0 0 0 0 8" />
          </svg>
          <svg v-else-if="item.icon === 'settings'" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
            <circle cx="12" cy="12" r="3" />
            <path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9c.26.6.85 1 1.51 1H21a2 2 0 1 1 0 4h-.09c-.66 0-1.25.4-1.51 1z" />
          </svg>
          <svg v-else viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
            <rect x="5" y="5" width="14" height="14" rx="2" />
            <rect x="9" y="9" width="6" height="6" />
          </svg>
          <span>{{ app.t(item.label) }}</span>
        </RouterLink>
      </nav>

      <div class="cfw-status-footer">
        <div class="cfw-uptime">{{ app.formattedUptime }}</div>
        <div class="cfw-status-line">
          <span>
            <span class="cfw-dot" :class="{ active: app.snapshot.connected }" />
            {{ app.snapshot.connected ? app.t('Connected') : app.t('Disconnected') }}
          </span>
          <span class="cfw-mode-chip">{{ modeLabel }}</span>
        </div>
      </div>
    </aside>

    <div class="cfw-main-pane">
      <header class="cfw-header">
        <span class="cfw-header-title">{{ currentTitle }}</span>
        <div class="cfw-titlebar-actions">
          <button
            class="cfw-win-btn"
            :class="{ active: app.pinned }"
            title="Pin"
            @click="app.windowControl('pin')"
          >
            <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <path d="M12 17v5M9 10.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V16h14v-.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V7a1 1 0 0 1 1-1 2 2 0 0 0 0-4H8a2 2 0 0 0 0 4 1 1 0 0 1 1 1z" />
            </svg>
          </button>
          <button class="cfw-win-btn" title="Minimize" @click="app.windowControl('minimize')">
            <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <path d="M5 12h14" />
            </svg>
          </button>
          <button class="cfw-win-btn" title="Maximize" @click="app.windowControl('maximize')">
            <svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <rect x="4" y="4" width="16" height="16" rx="2" />
            </svg>
          </button>
          <button class="cfw-win-btn close" title="Close" @click="app.windowControl('close')">
            <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <path d="M6 6l12 12M18 6L6 18" />
            </svg>
          </button>
        </div>
      </header>

      <main class="cfw-content">
        <RouterView />
      </main>
    </div>

    <div v-if="app.message" class="cfw-toast" :class="{ 'is-error': app.isError }">
      {{ app.message }}
    </div>
  </div>
</template>
