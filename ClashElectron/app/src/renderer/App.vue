<script setup lang="ts">
import { onMounted } from 'vue';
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

onMounted(() => {
  void app.init();
});
</script>

<template>
  <div class="cfw-shell">
    <header class="cfw-titlebar">
      <span>CFW Mihomo {{ app.snapshot.edition }}</span>
      <div class="cfw-titlebar-actions">
        <button class="cfw-win-btn" title="Pin" @click="app.windowControl('pin')">•</button>
        <button class="cfw-win-btn" title="Minimize" @click="app.windowControl('minimize')">—</button>
        <button class="cfw-win-btn" title="Maximize" @click="app.windowControl('maximize')">□</button>
        <button class="cfw-win-btn close" title="Close" @click="app.windowControl('close')">×</button>
      </div>
    </header>
    <div class="cfw-body">
      <aside class="cfw-sidebar">
        <div class="cfw-rates">
          <div>↑ {{ app.snapshot.uploadRate }} B/s</div>
          <div>↓ {{ app.snapshot.downloadRate }} B/s</div>
        </div>
        <nav class="cfw-nav">
          <RouterLink v-for="item in navItems" :key="item.path" :to="item.path" class="cfw-nav-item">
            {{ app.t(item.label) }}
          </RouterLink>
        </nav>
        <div class="cfw-status-footer">
          <span class="cfw-dot" :class="{ active: app.snapshot.connected }" />
          <span>{{ app.snapshot.connected ? app.t('Connected') : app.t('Disconnected') }}</span>
        </div>
      </aside>
      <main class="cfw-content">
        <div
          v-if="app.message"
          class="cfw-card"
          :style="{
            padding: '8px 12px',
            borderColor: app.isError ? 'var(--cfw-danger)' : 'var(--cfw-accent)',
            color: app.isError ? 'var(--cfw-danger)' : 'var(--cfw-accent)',
          }"
        >
          {{ app.message }}
        </div>
        <RouterView />
      </main>
    </div>
  </div>
</template>
