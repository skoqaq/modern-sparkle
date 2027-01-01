<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue';
import { useRouter } from 'vue-router';
import BackupModal from './components/BackupModal.vue';
import { useAppStore } from './stores/app';

const app = useAppStore();
const router = useRouter();

const navItems = [
  { path: '/home/general', label: 'General' },
  { path: '/home/proxy', label: 'Proxies' },
  { path: '/home/server', label: 'Profiles' },
  { path: '/home/log', label: 'Logs' },
  { path: '/home/connection', label: 'Connections' },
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
const isZh = computed(() => app.snapshot.locale === 'zh-CN');
const isConnecting = computed(() => app.initializing || Boolean(app.snapshot.coreStarting));
const activeAlert = computed(() => {
  if (app.snapshot.lastAlert) return app.snapshot.lastAlert;
  if (!isConnecting.value && !app.snapshot.connected) {
    return {
      code: 'core' as const,
      summary: isZh.value ? '未连接到内核进程。' : 'Not connected to the core process.',
      detail: '',
      timestamp: Date.now(),
    };
  }
  return null;
});
const alertExpanded = computed(() => alertDetailsOpen.value);
const alertDetailsOpen = ref(false);

function cycleMode() {
  const order = ['rule', 'global', 'direct'] as const;
  const idx = order.indexOf(app.snapshot.proxyMode);
  const next = order[(idx + 1) % order.length];
  void app.setMode(next);
}

function toggleSystemProxy() {
  void app.setSetting('systemProxy', !app.snapshot.systemProxy);
}

function openLogsFromAlert() {
  void router.push('/home/log');
}

function topModal(): HTMLElement | null {
  const modals = document.querySelectorAll<HTMLElement>('.cfw-modal-backdrop');
  return modals.length > 0 ? modals[modals.length - 1] : null;
}

function focusableIn(root: HTMLElement): HTMLElement[] {
  return Array.from(
    root.querySelectorAll<HTMLElement>(
      'button, [href], input, select, textarea, [tabindex]:not([tabindex="-1"])',
    ),
  ).filter((el) => !el.hasAttribute('disabled'));
}

function onGlobalKeydown(ev: KeyboardEvent) {
  const modal = topModal();
  if (!modal) return;
  if (ev.key === 'Escape') {
    ev.preventDefault();
    modal.click();
    return;
  }
  if (ev.key === 'Tab') {
    const items = focusableIn(modal);
    if (items.length === 0) return;
    const first = items[0];
    const last = items[items.length - 1];
    const active = document.activeElement as HTMLElement | null;
    if (!active || !modal.contains(active)) {
      ev.preventDefault();
      first.focus();
      return;
    }
    if (ev.shiftKey && active === first) {
      ev.preventDefault();
      last.focus();
    } else if (!ev.shiftKey && active === last) {
      ev.preventDefault();
      first.focus();
    }
  }
}

onMounted(() => {
  window.addEventListener('keydown', onGlobalKeydown);
  void app.init(async (subUrl) => {
    await router.push('/home/server');
    const res = await app.runTask(
      () => window.cfw!.profilesDownload(subUrl),
      app.t('Download'),
    );
    if (res) app.profiles = res;
  });
});

onBeforeUnmount(() => {
  window.removeEventListener('keydown', onGlobalKeydown);
});
</script>

<template>
  <div class="cfw-shell">
    <aside class="cfw-sidebar">
      <div class="cfw-status-capsule" role="status" aria-live="polite">
        <span
          class="cfw-cap-core"
          :class="{
            connecting: isConnecting,
            ok: !isConnecting && app.snapshot.connected,
            err: !isConnecting && !app.snapshot.connected,
          }"
        >
          <span class="cfw-cap-dot" />
          {{ isConnecting ? (isZh ? '连接中' : 'Connecting') : app.snapshot.connected ? (isZh ? '运行中' : 'Running') : (isZh ? '未连接' : 'Stopped') }}
        </span>
        <button
          type="button"
          class="cfw-cap-chip"
          :class="{ tun: app.snapshot.tunEnable, proxy: !app.snapshot.tunEnable && app.snapshot.systemProxy }"
          :disabled="!app.snapshot.connected"
          @click="toggleSystemProxy"
        >
          {{ app.snapshot.tunEnable ? 'TUN' : app.snapshot.systemProxy ? (isZh ? '代理开' : 'Proxy') : (isZh ? '代理关' : 'Off') }}
        </button>
        <button
          type="button"
          class="cfw-cap-chip"
          :disabled="!app.snapshot.connected"
          @click="cycleMode"
        >
          {{ app.t(app.snapshot.proxyMode === 'global' ? 'Global' : app.snapshot.proxyMode === 'direct' ? 'Direct' : 'Rule') }}
        </button>
      </div>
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

      <div v-if="activeAlert" class="cfw-inline-alert" role="alert">
        <div class="cfw-inline-alert-head">
          <span class="cfw-alert-badge">{{ activeAlert.code.toUpperCase() }}</span>
          <span class="cfw-alert-summary">{{ activeAlert.summary }}</span>
          <button
            v-if="activeAlert.detail"
            type="button"
            class="cfw-alert-link"
            @click="alertDetailsOpen = !alertDetailsOpen"
          >
            {{ alertExpanded ? (isZh ? '收起' : 'Hide') : (isZh ? '详情' : 'Details') }}
          </button>
          <button
            v-if="app.snapshot.lastAlert"
            type="button"
            class="cfw-alert-link"
            @click="app.dismissAlert()"
          >
            ×
          </button>
        </div>
        <pre v-if="alertExpanded && activeAlert.detail" class="cfw-alert-detail">{{ activeAlert.detail }}</pre>
        <div class="cfw-inline-alert-actions">
          <button type="button" class="cfw-btn sm primary" @click="app.retryAlert()">
            {{ isZh ? '重试' : 'Retry' }}
          </button>
          <button type="button" class="cfw-btn sm" @click="openLogsFromAlert">
            {{ isZh ? '看日志' : 'View Logs' }}
          </button>
          <button type="button" class="cfw-btn sm" @click="app.exportDiagnostics()">
            {{ isZh ? '导出诊断包' : 'Diagnostics' }}
          </button>
        </div>
      </div>

      <main class="cfw-content">
        <RouterView />
      </main>
    </div>

    <div v-if="app.message" class="cfw-toast" :class="{ 'is-error': app.isError }">
      {{ app.message }}
    </div>

    <BackupModal />
  </div>
</template>

<style scoped>
.cfw-status-capsule {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 4px;
  margin: 8px 8px 0;
  padding: 5px 6px;
  border-radius: 6px;
  border: 1px solid var(--bc);
  background: var(--mi-surface-container);
  font-size: 11px;
}

.cfw-cap-core {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  font-weight: 600;
}

.cfw-cap-core.ok {
  color: var(--mi-success, #16a34a);
}

.cfw-cap-core.connecting {
  color: var(--mi-warning, #c77700);
}

.cfw-cap-core.err {
  color: var(--mi-expired, #d33928);
}

.cfw-cap-dot {
  width: 7px;
  height: 7px;
  border-radius: 50%;
  background: currentColor;
}

.cfw-cap-chip {
  border: 0;
  border-radius: 4px;
  padding: 2px 5px;
  font-size: 10.5px;
  background: var(--mi-field);
  color: var(--fgc);
  cursor: pointer;
}

.cfw-cap-chip.tun {
  background: rgba(22, 163, 74, 0.14);
  color: #16a34a;
}

.cfw-cap-chip.proxy {
  background: rgba(52, 130, 255, 0.14);
  color: #3482ff;
}

.cfw-cap-chip:disabled {
  opacity: 0.5;
  cursor: not-allowed;
}

.cfw-cap-chip:focus-visible,
.cfw-nav-item:focus-visible,
.cfw-win-btn:focus-visible {
  outline: 2px solid var(--mi-primary);
  outline-offset: 2px;
}

.cfw-inline-alert {
  padding: 8px 14px;
  background: rgba(211, 57, 40, 0.08);
  border-bottom: 1px solid rgba(211, 57, 40, 0.35);
  color: var(--mi-expired, #d33928);
  font-size: 12.5px;
}

.cfw-inline-alert-head {
  display: flex;
  align-items: center;
  gap: 8px;
}

.cfw-alert-badge {
  font-size: 10px;
  font-weight: 700;
  padding: 1px 6px;
  border-radius: 4px;
  background: rgba(211, 57, 40, 0.15);
}

.cfw-alert-summary {
  flex: 1;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-weight: 500;
}

.cfw-alert-link {
  border: 0;
  background: transparent;
  color: inherit;
  cursor: pointer;
  font-size: 12px;
  padding: 2px 4px;
}

.cfw-alert-detail {
  margin: 6px 0 0;
  padding: 6px 8px;
  max-height: 92px;
  overflow: auto;
  border-radius: 4px;
  background: var(--mi-surface-container);
  color: var(--fgc);
  font-size: 11.5px;
  white-space: pre-wrap;
  word-break: break-word;
}

.cfw-inline-alert-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-top: 6px;
}
</style>
