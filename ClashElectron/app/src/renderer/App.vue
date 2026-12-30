<script setup lang="ts">
import { computed, onMounted } from 'vue';
import { useAppStore } from './stores/app';

const app = useAppStore();

const navItems = [
  { path: '/home/general', label: 'General' },
  { path: '/home/proxy', label: 'Proxies' },
  { path: '/home/server', label: 'Profiles' },
  { path: '/home/log', label: 'Logs' },
  { path: '/home/connection', label: 'Connections' },
  { path: '/home/router', label: 'Rules' },
  { path: '/home/setting', label: 'Settings' },
  { path: '/home/about', label: 'Core' },
];

function splitRate(bytes: number): { num: string; unit: string } {
  if (!bytes || bytes <= 0) return { num: '0', unit: 'B/s' };
  if (bytes < 1024) return { num: String(bytes), unit: 'B/s' };
  if (bytes < 1024 * 1024) return { num: (bytes / 1024).toFixed(1), unit: 'KB/s' };
  return { num: (bytes / (1024 * 1024)).toFixed(2), unit: 'MB/s' };
}

const up = computed(() => splitRate(app.snapshot.uploadRate));
const down = computed(() => splitRate(app.snapshot.downloadRate));

onMounted(() => {
  void app.init();
});
</script>

<template>
  <div class="cfw-shell">
    <aside class="cfw-sidebar">
      <div class="cfw-rates">
        <div class="cfw-rate-row">
          <span class="cfw-rate-arrow">↑</span>
          <span class="cfw-rate-num">{{ up.num }}</span>
          <span class="cfw-rate-unit">{{ up.unit }}</span>
        </div>
        <div class="cfw-rate-row">
          <span class="cfw-rate-arrow">↓</span>
          <span class="cfw-rate-num">{{ down.num }}</span>
          <span class="cfw-rate-unit">{{ down.unit }}</span>
        </div>
      </div>

      <nav class="cfw-nav">
        <RouterLink v-for="item in navItems" :key="item.path" :to="item.path" class="cfw-nav-item">
          {{ app.t(item.label) }}
        </RouterLink>
      </nav>

      <div class="cfw-status-footer">
        <div class="cfw-uptime">{{ app.formattedUptime }}</div>
        <div class="cfw-status-line">
          <span class="cfw-dot" :class="{ active: app.snapshot.connected }" />
          <span>{{ app.snapshot.connected ? app.t('Connected') : app.t('Disconnected') }}</span>
        </div>
      </div>
    </aside>

    <div class="cfw-main-pane">
      <header class="cfw-header">
        <div class="cfw-titlebar-actions">
          <button
            class="cfw-win-btn"
            :class="{ active: app.pinned }"
            :title="app.t('Pin')"
            @click="app.windowControl('pin')"
          >
            <svg width="13" height="13" viewBox="0 0 24 24" fill="currentColor">
              <path d="M16 12V4h1V2H7v2h1v8l-2 2v2h5.2v6h1.6v-6H18v-2l-2-2z" />
            </svg>
          </button>
          <button class="cfw-win-btn" :title="app.t('Minimize')" @click="app.windowControl('minimize')">
            <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <path d="M5 12h14" />
            </svg>
          </button>
          <button class="cfw-win-btn" :title="app.t('Maximize')" @click="app.windowControl('maximize')">
            <svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <rect x="4" y="4" width="16" height="16" rx="1.5" />
            </svg>
          </button>
          <button class="cfw-win-btn close" :title="app.t('Close')" @click="app.windowControl('close')">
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
