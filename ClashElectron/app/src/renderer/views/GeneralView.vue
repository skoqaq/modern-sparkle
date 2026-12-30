<script setup lang="ts">
import { computed, ref } from 'vue';
import CfwSwitch from '../components/CfwSwitch.vue';
import CodeEditorModal from '../components/CodeEditorModal.vue';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const portEditing = ref(false);
const portDraft = ref('7890');
const mixinOpen = ref(false);
const mixinDraft = ref('');
const lanOpen = ref(false);
const lanIps = ref<string[]>([]);
const serviceOpen = ref(false);
const tunOpen = ref(false);
const tunStack = ref('system');
const tunAutoRoute = ref(true);
const tunAutoDetect = ref(true);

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

async function copyProxyEnv() {
  const p = app.snapshot.port;
  const cmd = `$env:HTTP_PROXY="http://127.0.0.1:${p}"; $env:HTTPS_PROXY="http://127.0.0.1:${p}"; $env:ALL_PROXY="socks5://127.0.0.1:${p}"`;
  await navigator.clipboard?.writeText(cmd).catch(() => undefined);
  app.notify(`${app.t('Copied')} · ${cmd}`);
}

async function openLanModal() {
  lanIps.value = (await window.cfw?.getLanIps()) ?? [];
  lanOpen.value = true;
}

function openMixinEditor() {
  mixinDraft.value = typeof app.settings.mixin === 'string' ? app.settings.mixin : '';
  mixinOpen.value = true;
}

async function saveMixin(text: string) {
  await app.patchSettings({ mixin: text });
  app.notify(app.t('Save'));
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

async function runService(action: 'install' | 'reinstall' | 'uninstall' | 'start' | 'stop') {
  await app.runTask(() => app.serviceAction(action));
}

async function restartCore() {
  await app.runTask(() => window.cfw!.coreRestart(), app.t('Core restarted'));
}

async function updateGeo() {
  await app.runTask(() => window.cfw!.coreUpdateGeo(), app.t('GeoIP updated'));
}

async function openLoopback() {
  await app.runTask(() => app.openLoopback());
}
</script>

<template>
  <div>
    <section class="cfw-card">
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Port') }}</span>
        <div class="cfw-row-right">
          <button class="cfw-icon-btn" :title="app.t('Open Terminal')" @click="app.openTerminal()">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <path d="M4 17l6-5-6-5M12 19h8" />
            </svg>
          </button>
          <button class="cfw-icon-btn" :title="app.t('Copy Proxy Env')" @click="copyProxyEnv">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <rect x="9" y="9" width="13" height="13" rx="2" />
              <path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1" />
            </svg>
          </button>
          <input
            v-if="portEditing"
            v-model="portDraft"
            class="cfw-input"
            style="width: 84px; padding: 4px 8px; text-align: right"
            @blur="commitPort"
            @keyup.enter="commitPort"
          />
          <button v-else class="cfw-link" @click="startEditPort">{{ app.snapshot.port }}</button>
        </div>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Random Port') }}</span>
        <CfwSwitch :checked="app.snapshot.randomPort" @change="(v) => app.setSetting('randomPort', v)" />
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Allow LAN') }}</span>
        <div class="cfw-row-right">
          <button class="cfw-icon-btn" :title="app.t('LAN Addresses')" @click="openLanModal">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <circle cx="12" cy="5" r="2.5" />
              <circle cx="5" cy="19" r="2.5" />
              <circle cx="19" cy="19" r="2.5" />
              <path d="M12 7.5V12M12 12l-5.5 4.8M12 12l5.5 4.8" />
            </svg>
          </button>
          <CfwSwitch :checked="app.snapshot.allowLan" @change="(v) => app.setSetting('allowLan', v)" />
        </div>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Log Level') }}</span>
        <select
          class="cfw-select"
          :value="app.snapshot.logLevel"
          @change="app.setSetting('logLevel', ($event.target as HTMLSelectElement).value)"
        >
          <option value="info">info</option>
          <option value="warning">warning</option>
          <option value="error">error</option>
          <option value="debug">debug</option>
          <option value="silent">silent</option>
        </select>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('IPv6') }}</span>
        <CfwSwitch :checked="app.snapshot.ipv6" @change="(v) => app.setSetting('ipv6', v)" />
      </div>

      <div class="cfw-row">
        <div class="cfw-row-label">
          <span class="cfw-row-title">{{ app.t('Clash Core') }}</span>
          <span class="cfw-row-sub">{{ app.snapshot.coreVersion }}</span>
        </div>
        <div class="cfw-row-right">
          <span
            style="width: 9px; height: 9px; border-radius: 50%; display: inline-block"
            :style="{ background: app.snapshot.connected ? 'var(--mi-success)' : 'var(--mi-error)' }"
          />
          <button class="cfw-btn sm" @click="restartCore">{{ app.t('Restart Core') }}</button>
        </div>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">GeoIP / GeoSite</span>
        <button class="cfw-btn sm" :disabled="app.working" @click="updateGeo">{{ app.t('Update GeoIP') }}</button>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Home Directory') }}</span>
        <button class="cfw-btn sm" @click="app.openPath('home')">{{ app.t('Open Folder') }}</button>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('UWP Loopback') }}</span>
        <button class="cfw-btn sm" @click="openLoopback">{{ app.t('Launch Helper') }}</button>
      </div>
    </section>

    <section class="cfw-card">
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Service Mode') }}</span>
        <div class="cfw-row-right">
          <span
            class="cfw-badge"
            :class="app.snapshot.serviceState === 'running' ? (app.snapshot.serviceNeedUpdate ? 'warning' : 'success') : ''"
          >
            <span
              style="width: 7px; height: 7px; border-radius: 50%; display: inline-block"
              :style="{ background: app.globeColor }"
            />
            {{ serviceLabel }}
          </span>
          <button class="cfw-btn sm" @click="serviceOpen = true">{{ app.t('Manage') }}</button>
        </div>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('TUN Mode') }}</span>
        <div class="cfw-row-right">
          <button class="cfw-btn sm" @click="openTunModal">{{ app.t('Manage') }}</button>
          <CfwSwitch :checked="app.snapshot.tunEnable" @change="(v) => app.setSetting('tunEnable', v)" />
        </div>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Mixin') }}</span>
        <div class="cfw-row-right">
          <button class="cfw-btn sm" @click="openMixinEditor">{{ app.t('Edit') }}</button>
          <CfwSwitch :checked="app.snapshot.mixinEnable" @change="(v) => app.setSetting('mixinEnable', v)" />
        </div>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('System Proxy') }}</span>
        <div class="cfw-row-right">
          <span class="cfw-badge">{{ app.snapshot.proxyType.toUpperCase() }}</span>
          <CfwSwitch :checked="app.snapshot.systemProxy" @change="(v) => app.setSetting('systemProxy', v)" />
        </div>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Lightweight Mode') }}</span>
        <CfwSwitch :checked="app.snapshot.lightweightMode" @change="(v) => app.setSetting('lightweightMode', v)" />
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Start with Windows') }}</span>
        <CfwSwitch :checked="app.snapshot.autoLaunch" @change="(v) => app.setSetting('autoLaunch', v)" />
      </div>
    </section>

    <section class="cfw-card">
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Backup & Restore') }}</span>
        <div class="cfw-row-right">
          <button class="cfw-btn sm primary" @click="app.exportBackup()">{{ app.t('Export Backup') }}</button>
          <button class="cfw-btn sm" @click="app.importBackup()">{{ app.t('Import Backup') }}</button>
        </div>
      </div>
    </section>

    <div v-if="lanOpen" class="cfw-modal-backdrop" @click.self="lanOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('LAN Addresses') }}</h3>
        <div v-if="lanIps.length === 0" class="cfw-row-sub">No IPv4 interfaces detected.</div>
        <div v-for="ip in lanIps" :key="ip" class="cfw-row" style="padding-inline: 0">
          <code style="user-select: text">{{ ip }}:{{ app.snapshot.port }}</code>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn primary" @click="lanOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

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
