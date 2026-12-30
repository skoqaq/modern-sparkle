<script setup lang="ts">
import { computed, ref } from 'vue';
import { useRouter } from 'vue-router';
import logoUrl from '../assets/logo_64.png';
import CfwSwitch from '../components/CfwSwitch.vue';
import CodeEditorModal from '../components/CodeEditorModal.vue';
import { formatBytes, useAppStore } from '../stores/app';

const app = useAppStore();
const router = useRouter();

const portEditing = ref(false);
const portDraft = ref('7890');
const logModalOpen = ref(false);
const lanOpen = ref(false);
const lanIps = ref<string[]>([]);
const memOpen = ref(false);
const memText = ref('');
const dnsOpen = ref(false);
const tapOpen = ref(false);
const serviceOpen = ref(false);
const tunOpen = ref(false);
const tunStack = ref('system');
const tunAutoRoute = ref(true);
const tunAutoDetect = ref(true);
const mixinOpen = ref(false);
const mixinDraft = ref('');

const coreDisplay = computed(() => {
  const v = app.snapshot.coreVersion || 'Mihomo';
  return v.startsWith('Meta.Core') ? v : v.replace(/^Mihomo\s*/i, 'Meta.Core ');
});

const serviceLabel = computed(() => {
  const s = app.snapshot.serviceState;
  if (s === 'running') return app.snapshot.serviceNeedUpdate ? app.t('Needs Update') : app.t('Running');
  if (s === 'stopped') return app.t('Stopped');
  if (s === 'not_installed') return app.t('Not Installed');
  return s;
});

function startEditPort() {
  portDraft.value = String(app.snapshot.port);
  portEditing.value = true;
}

async function commitPort() {
  const num = Number(portDraft.value);
  portEditing.value = false;
  if (Number.isInteger(num) && num >= 1 && num <= 65535) {
    await app.setSetting('port', num);
  }
}

async function toggleRandomPort() {
  await app.setSetting('randomPort', !app.snapshot.randomPort);
  app.notify(`${app.t('Random Port')}: ${!app.snapshot.randomPort ? 'ON' : 'OFF'}`);
}

async function openLanModal() {
  lanIps.value = (await window.cfw?.getLanIps()) ?? [];
  lanOpen.value = true;
}

async function selectLogLevel(level: string) {
  logModalOpen.value = false;
  await app.setSetting('logLevel', level);
}

async function openMemoryModal() {
  memOpen.value = true;
  memText.value = app.t('Loading...');
  try {
    const res = await window.cfw?.mihomoRequest<{ inuse?: number }>('GET', '/memory');
    memText.value = res?.inuse ? `${formatBytes(res.inuse)}` : '0 B';
  } catch {
    memText.value = '-';
  }
}

async function flushDns() {
  await app.runTask(() => window.cfw!.coreFlushDns(), app.t('DNS flushed'));
}

async function flushFakeIp() {
  await app.runTask(() => window.cfw!.coreFlushFakeIp(), app.t('FakeIP flushed'));
}

async function restartCore() {
  await app.runTask(() => window.cfw!.coreRestart(), app.t('Core restarted'));
}

function openTunModal() {
  const tun = (app.settings.tun as Record<string, unknown> | undefined) ?? {};
  tunStack.value = typeof tun.stack === 'string' ? tun.stack : 'system';
  tunAutoRoute.value = tun['auto-route'] !== false;
  tunAutoDetect.value = tun['auto-detect-interface'] !== false;
  tunOpen.value = true;
}

async function saveTun() {
  await app.patchSettings({
    tun: {
      stack: tunStack.value,
      'auto-route': tunAutoRoute.value,
      'auto-detect-interface': tunAutoDetect.value,
    },
  });
  tunOpen.value = false;
  app.notify(app.t('Save'));
}

function openMixinEditor() {
  mixinDraft.value = typeof app.settings.mixin === 'string' ? app.settings.mixin : '';
  mixinOpen.value = true;
}

async function saveMixin(text: string) {
  await app.patchSettings({ mixin: text });
  app.notify(app.t('Save'));
}

async function runService(action: 'install' | 'reinstall' | 'uninstall' | 'start' | 'stop') {
  await app.runTask(() => app.serviceAction(action));
}

async function openLoopback() {
  await app.runTask(() => app.openLoopback());
}
</script>

<template>
  <div class="gen-page">
    <div class="gen-hero">
      <img :src="logoUrl" alt="Clash" class="gen-logo" />
      <span class="gen-title">Clash for Windows</span>
      <span class="gen-version">v {{ app.snapshot.version.replace(/\.0$/, '') }}</span>
    </div>

    <div class="gen-list">
      <!-- 1. Port -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Port') }}</span>
        </div>
        <div class="gen-right">
          <button class="cfw-icon-btn" :title="app.t('Open Terminal')" @click="app.openTerminal()">
            <svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor">
              <path d="M20 4H4a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V6a2 2 0 0 0-2-2zm-8 13H6v-2h6v2zm-1.4-4.5L6.5 16l-1.4-1.4 2.7-2.6-2.7-2.6L6.5 8l4.1 4.5z" />
            </svg>
          </button>
          <button
            class="cfw-icon-btn"
            :class="{ active: app.snapshot.randomPort }"
            :title="app.t('Random Port')"
            @click="toggleRandomPort"
          >
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <path d="M17 2l4 4-4 4" />
              <path d="M3 11V9a4 4 0 0 1 4-4h14" />
              <path d="M7 22l-4-4 4-4" />
              <path d="M21 13v2a4 4 0 0 1-4 4H3" />
              <line v-if="!app.snapshot.randomPort" x1="3" y1="3" x2="21" y2="21" />
            </svg>
          </button>
          <input
            v-if="portEditing"
            v-model="portDraft"
            class="cfw-input"
            style="width: 82px; padding: 3px 8px; text-align: right"
            @blur="commitPort"
            @keyup.enter="commitPort"
          />
          <button v-else class="cfw-link" @click="startEditPort">{{ app.snapshot.port }}</button>
        </div>
      </div>

      <!-- 2. Allow LAN -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Allow LAN') }}</span>
          <button class="cfw-icon-btn" :title="app.t('LAN Addresses')" @click="openLanModal">
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <circle cx="12" cy="5" r="2.5" />
              <circle cx="5" cy="19" r="2.5" />
              <circle cx="19" cy="19" r="2.5" />
              <path d="M12 7.5V12M12 12l-5.5 4.8M12 12l5.5 4.8" />
            </svg>
          </button>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.allowLan" @change="(v) => app.setSetting('allowLan', v)" />
        </div>
      </div>

      <!-- 3. Log Level -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Log Level') }}</span>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="logModalOpen = true">{{ app.snapshot.logLevel }}</button>
        </div>
      </div>

      <!-- 4. IPv6 -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('IPv6') }}</span>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.ipv6" @change="(v) => app.setSetting('ipv6', v)" />
        </div>
      </div>

      <!-- 5. Clash Core -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Clash Core') }}</span>
          <button class="cfw-icon-btn" :title="app.t('Controller Secret')" @click="router.push('/home/setting')">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z" />
              <path d="M12 8v4M12 16h.01" />
            </svg>
          </button>
          <button class="cfw-icon-btn" :title="app.t('Memory')" @click="openMemoryModal">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <rect x="6" y="6" width="12" height="12" rx="1.5" />
              <rect x="9" y="9" width="6" height="6" />
              <path d="M9 2v4M15 2v4M9 18v4M15 18v4M2 9h4M2 15h4M18 9h4M18 15h4" />
            </svg>
          </button>
          <button class="cfw-icon-btn" title="DNS / FakeIP" @click="dnsOpen = true">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <rect x="3" y="4" width="18" height="6" rx="1.5" />
              <rect x="3" y="14" width="18" height="6" rx="1.5" />
              <circle cx="7" cy="7" r="1" fill="currentColor" />
              <circle cx="7" cy="17" r="1" fill="currentColor" />
            </svg>
          </button>
          <button class="cfw-icon-btn" :title="app.t('Restart Core')" @click="restartCore">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor">
              <path d="M8 5v14l11-7z" />
            </svg>
          </button>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="router.push('/home/about')">{{ coreDisplay }}</button>
        </div>
      </div>

      <!-- 6. Home Directory -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Home Directory') }}</span>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="app.openPath('home')">{{ app.t('Open Folder') }}</button>
        </div>
      </div>

      <!-- 7. UWP Loopback -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('UWP Loopback') }}</span>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="openLoopback">{{ app.t('Launch Helper') }}</button>
        </div>
      </div>

      <!-- 8. TAP Device -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('TAP Device') }}</span>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="tapOpen = true">{{ app.t('Manage') }}</button>
        </div>
      </div>

      <!-- 9. Service Mode -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Service Mode') }}</span>
          <svg
            width="16"
            height="16"
            viewBox="0 0 24 24"
            fill="currentColor"
            :style="{ color: app.globeColor }"
          >
            <path d="M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20zm7.9 9h-3.1a15.3 15.3 0 0 0-1.4-5 8 8 0 0 1 4.5 5zM12 4.1c.9 1.3 1.7 3.6 2 6.9h-4c.3-3.3 1.1-5.6 2-6.9zM4.1 13h3.1a15.3 15.3 0 0 0 1.4 5 8 8 0 0 1-4.5-5zm3.1-2H4.1a8 8 0 0 1 4.5-5 15.3 15.3 0 0 0-1.4 5zM12 19.9c-.9-1.3-1.7-3.6-2-6.9h4c-.3 3.3-1.1 5.6-2 6.9zm3.4-1.9a15.3 15.3 0 0 0 1.4-5h3.1a8 8 0 0 1-4.5 5z" />
          </svg>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="serviceOpen = true">{{ app.t('Manage') }}</button>
        </div>
      </div>

      <!-- 10. TUN Mode -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('TUN Mode') }}</span>
          <span class="gen-info-icon" title="Mihomo TUN virtual adapter">i</span>
          <button class="cfw-icon-btn" :title="app.t('Manage')" @click="openTunModal">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor">
              <path d="M19.14 12.94c.04-.31.06-.63.06-.94s-.02-.63-.06-.94l2.03-1.58a.5.5 0 0 0 .12-.64l-1.92-3.32a.5.5 0 0 0-.6-.22l-2.39.96a7.02 7.02 0 0 0-1.62-.94l-.36-2.54a.5.5 0 0 0-.49-.42h-3.84a.5.5 0 0 0-.49.42l-.36 2.54c-.59.24-1.13.56-1.62.94l-2.39-.96a.5.5 0 0 0-.6.22L2.71 8.84a.5.5 0 0 0 .12.64l2.03 1.58c-.04.31-.06.63-.06.94s.02.63.06.94l-2.03 1.58a.5.5 0 0 0-.12.64l1.92 3.32c.13.22.39.3.6.22l2.39-.96c.49.38 1.03.7 1.62.94l.36 2.54c.04.24.25.42.49.42h3.84c.24 0 .45-.18.49-.42l.36-2.54c.59-.24 1.13-.56 1.62-.94l2.39.96c.22.08.47 0 .6-.22l1.92-3.32a.5.5 0 0 0-.12-.64l-2.03-1.58zM12 15.5a3.5 3.5 0 1 1 0-7 3.5 3.5 0 0 1 0 7z" />
            </svg>
          </button>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.tunEnable" @change="(v) => app.setSetting('tunEnable', v)" />
        </div>
      </div>

      <!-- 11. Mixin -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Mixin') }}</span>
          <span class="gen-info-icon" title="YAML mixin merged into active profile">i</span>
          <button class="cfw-icon-btn" :title="app.t('Edit')" @click="openMixinEditor">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor">
              <path d="M19.14 12.94c.04-.31.06-.63.06-.94s-.02-.63-.06-.94l2.03-1.58a.5.5 0 0 0 .12-.64l-1.92-3.32a.5.5 0 0 0-.6-.22l-2.39.96a7.02 7.02 0 0 0-1.62-.94l-.36-2.54a.5.5 0 0 0-.49-.42h-3.84a.5.5 0 0 0-.49.42l-.36 2.54c-.59.24-1.13.56-1.62.94l-2.39-.96a.5.5 0 0 0-.6.22L2.71 8.84a.5.5 0 0 0 .12.64l2.03 1.58c-.04.31-.06.63-.06.94s.02.63.06.94l-2.03 1.58a.5.5 0 0 0-.12.64l1.92 3.32c.13.22.39.3.6.22l2.39-.96c.49.38 1.03.7 1.62.94l.36 2.54c.04.24.25.42.49.42h3.84c.24 0 .45-.18.49-.42l.36-2.54c.59-.24 1.13-.56 1.62-.94l2.39.96c.22.08.47 0 .6-.22l1.92-3.32a.5.5 0 0 0-.12-.64l-2.03-1.58zM12 15.5a3.5 3.5 0 1 1 0-7 3.5 3.5 0 0 1 0 7z" />
            </svg>
          </button>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.mixinEnable" @change="(v) => app.setSetting('mixinEnable', v)" />
        </div>
      </div>

      <!-- 12. System Proxy -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('System Proxy') }}</span>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.systemProxy" @change="(v) => app.setSetting('systemProxy', v)" />
        </div>
      </div>

      <!-- 13. Start with Windows -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Start with Windows') }}</span>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.autoLaunch" @change="(v) => app.setSetting('autoLaunch', v)" />
        </div>
      </div>
    </div>

    <!-- Log Level Modal -->
    <div v-if="logModalOpen" class="cfw-modal-backdrop" @click.self="logModalOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Log Level') }}</h3>
        <div style="display: flex; flex-direction: column; gap: 6px">
          <button
            v-for="lv in ['silent', 'error', 'warning', 'info', 'debug']"
            :key="lv"
            class="cfw-btn"
            :class="{ primary: app.snapshot.logLevel === lv }"
            @click="selectLogLevel(lv)"
          >
            {{ lv }}
          </button>
        </div>
      </div>
    </div>

    <!-- LAN IPs Modal -->
    <div v-if="lanOpen" class="cfw-modal-backdrop" @click.self="lanOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('LAN Addresses') }}</h3>
        <div v-if="lanIps.length === 0" class="cfw-row-sub">{{ app.t('No IPv4 interfaces detected.') }}</div>
        <div v-for="ip in lanIps" :key="ip" class="cfw-row" style="padding-inline: 0">
          <code style="user-select: text">{{ ip }}:{{ app.snapshot.port }}</code>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn primary" @click="lanOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

    <!-- Memory Modal -->
    <div v-if="memOpen" class="cfw-modal-backdrop" @click.self="memOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Clash Core Memory') }}</h3>
        <div style="font-size: 22px; font-weight: 600; color: var(--mi-primary); margin: 10px 0">
          {{ memText }}
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn primary" @click="memOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

    <!-- DNS Modal -->
    <div v-if="dnsOpen" class="cfw-modal-backdrop" @click.self="dnsOpen = false">
      <div class="cfw-modal">
        <h3>DNS / FakeIP</h3>
        <div style="display: flex; gap: 8px; flex-wrap: wrap">
          <button class="cfw-btn primary" @click="flushDns">{{ app.t('Flush DNS') }}</button>
          <button class="cfw-btn" @click="flushFakeIp">{{ app.t('Flush FakeIP') }}</button>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="dnsOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

    <!-- TAP Device Modal -->
    <div v-if="tapOpen" class="cfw-modal-backdrop" @click.self="tapOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('TAP Device') }}</h3>
        <p class="cfw-row-sub" style="margin: 0 0 12px; line-height: 1.5">
          Mihomo uses built-in WinTUN (TUN Mode) instead of legacy TAP-Windows adapters. Enable TUN Mode or Service Mode below for virtual NIC routing.
        </p>
        <div class="cfw-modal-actions">
          <button class="cfw-btn primary" @click="tapOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

    <!-- Service Mode Modal -->
    <div v-if="serviceOpen" class="cfw-modal-backdrop" @click.self="serviceOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Service Mode') }}</h3>
        <p class="cfw-row-sub" style="margin: 0 0 14px">{{ serviceLabel }}</p>
        <div style="display: flex; flex-wrap: wrap; gap: 8px">
          <button class="cfw-btn primary" @click="runService('install')">{{ app.t('Install') }}</button>
          <button class="cfw-btn" @click="runService('reinstall')">{{ app.t('Reinstall') }}</button>
          <button class="cfw-btn" @click="runService('start')">{{ app.t('Start') }}</button>
          <button class="cfw-btn" @click="runService('stop')">{{ app.t('Stop') }}</button>
          <button class="cfw-btn danger" @click="runService('uninstall')">{{ app.t('Uninstall') }}</button>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="serviceOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

    <!-- TUN Modal -->
    <div v-if="tunOpen" class="cfw-modal-backdrop" @click.self="tunOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('TUN Mode') }}</h3>
        <div class="cfw-row" style="padding-inline: 0">
          <span>{{ app.t('TUN Stack') }}</span>
          <select v-model="tunStack" class="cfw-select">
            <option value="system">system</option>
            <option value="gvisor">gvisor</option>
            <option value="mixed">mixed</option>
          </select>
        </div>
        <div class="cfw-row" style="padding-inline: 0">
          <span>{{ app.t('Auto Route') }}</span>
          <CfwSwitch :checked="tunAutoRoute" @change="(v) => (tunAutoRoute = v)" />
        </div>
        <div class="cfw-row" style="padding-inline: 0">
          <span>{{ app.t('Auto Detect Interface') }}</span>
          <CfwSwitch :checked="tunAutoDetect" @change="(v) => (tunAutoDetect = v)" />
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="tunOpen = false">{{ app.t('Cancel') }}</button>
          <button class="cfw-btn primary" @click="saveTun">{{ app.t('Save') }}</button>
        </div>
      </div>
    </div>

    <CodeEditorModal
      :open="mixinOpen"
      :title="app.t('Mixin')"
      :model-value="mixinDraft"
      lang="yaml"
      @close="mixinOpen = false"
      @save="saveMixin"
    />
  </div>
</template>

<style scoped>
.gen-page {
  max-width: 680px;
  margin: 0 auto;
  padding: 6px 24px 28px;
}

.gen-hero {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 14px;
  padding: 8px 0 22px;
}

.gen-logo {
  width: 48px;
  height: 48px;
  object-fit: contain;
}

.gen-title {
  font-size: 28px;
  font-weight: 420;
  letter-spacing: -0.025em;
  color: var(--fgc);
}

.gen-version {
  font-size: 14px;
  color: var(--mi-muted);
  margin-top: 8px;
}

.gen-list {
  display: flex;
  flex-direction: column;
  gap: 2px;
}

.gen-item {
  display: flex;
  align-items: center;
  justify-content: space-between;
  min-height: 39px;
  padding: 4px 12px;
  border-radius: 12px;
  transition: background 0.12s ease;
}

.gen-item:hover {
  background: color-mix(in srgb, var(--mi-surface-container) 70%, transparent);
}

.gen-left {
  display: flex;
  align-items: center;
  gap: 6px;
}

.gen-label {
  font-size: 15px;
  font-weight: 420;
  color: var(--fgc);
  margin-right: 4px;
}

.gen-right {
  display: flex;
  align-items: center;
  gap: 8px;
}

.gen-info-icon {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 15px;
  height: 15px;
  border-radius: 50%;
  background: var(--mi-muted);
  color: var(--bgc);
  font-size: 10px;
  font-weight: 700;
  font-style: normal;
  cursor: help;
}
</style>
