<script setup lang="ts">
import { onMounted, ref } from 'vue';
import CfwSwitch from '../components/CfwSwitch.vue';
import CodeEditorModal from '../components/CodeEditorModal.vue';
import type { ProxyType, ThemeMode } from '@shared/types';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const cssOpen = ref(false);
const mixinOpen = ref(false);
const parsersOpen = ref(false);
const pacOpen = ref(false);

const cssDraft = ref('');
const mixinDraft = ref('');
const parsersDraft = ref('');
const pacDraft = ref('');

const fontDraft = ref('');
const bypassDraft = ref('');
const testUrlDraft = ref('');
const testTimeoutDraft = ref('5000');

const ctrlHost = ref('127.0.0.1');
const ctrlPort = ref('9090');
const ctrlSecret = ref('');

const hkToggleWindow = ref('');
const hkToggleProxy = ref('');
const hkRule = ref('');
const hkGlobal = ref('');
const hkDirect = ref('');

function syncDrafts() {
  fontDraft.value = typeof app.settings.customFont === 'string' ? app.settings.customFont : '';
  bypassDraft.value = typeof app.settings.bypass === 'string' ? app.settings.bypass : '';
  testUrlDraft.value =
    typeof app.settings.latencyTestUrl === 'string'
      ? app.settings.latencyTestUrl
      : 'https://www.gstatic.com/generate_204';
  testTimeoutDraft.value = String(app.settings.latencyTestTimeout ?? 5000);
  ctrlHost.value = app.controller.host || '127.0.0.1';
  ctrlPort.value = String(app.controller.port || 9090);
  ctrlSecret.value = app.controller.secret || '';
  const hk = (app.settings.hotkeys as Record<string, string> | undefined) ?? {};
  hkToggleWindow.value = hk.toggleWindow ?? '';
  hkToggleProxy.value = hk.toggleProxy ?? '';
  hkRule.value = hk.modeRule ?? '';
  hkGlobal.value = hk.modeGlobal ?? '';
  hkDirect.value = hk.modeDirect ?? '';
}

function openCss() {
  cssDraft.value = typeof app.settings.customCSS === 'string' ? app.settings.customCSS : '';
  cssOpen.value = true;
}

function openMixin() {
  mixinDraft.value = typeof app.settings.mixin === 'string' ? app.settings.mixin : '';
  mixinOpen.value = true;
}

function openParsers() {
  parsersDraft.value = typeof app.settings.parsers === 'string' ? app.settings.parsers : '';
  parsersOpen.value = true;
}

function openPac() {
  pacDraft.value = typeof app.settings.pacScript === 'string' ? app.settings.pacScript : '';
  pacOpen.value = true;
}

async function saveFont() {
  await app.patchSettings({ customFont: fontDraft.value.trim() });
  app.notify(app.t('Save'));
}

async function saveBypass() {
  await app.patchSettings({ bypass: bypassDraft.value });
  app.notify(app.t('Save'));
}

async function saveLatency() {
  const timeout = Number(testTimeoutDraft.value);
  await app.patchSettings({
    latencyTestUrl: testUrlDraft.value.trim(),
    latencyTestTimeout: Number.isFinite(timeout) && timeout >= 500 ? timeout : 5000,
  });
  app.notify(app.t('Save'));
}

async function saveController() {
  const port = Number(ctrlPort.value);
  if (!window.cfw) return;
  const info = await app.runTask(
    () =>
      window.cfw!.controllerUpdate({
        host: ctrlHost.value.trim() || '127.0.0.1',
        port,
        secret: ctrlSecret.value,
      }),
    app.t('Core restarted'),
  );
  if (info) {
    app.controller = info;
    app.connectTraffic();
  }
}

async function saveHotkeys() {
  await app.patchSettings({
    hotkeys: {
      toggleWindow: hkToggleWindow.value.trim(),
      toggleProxy: hkToggleProxy.value.trim(),
      modeRule: hkRule.value.trim(),
      modeGlobal: hkGlobal.value.trim(),
      modeDirect: hkDirect.value.trim(),
    },
  });
  app.notify(app.t('Save'));
}

onMounted(syncDrafts);
</script>

<template>
  <div>
    <div class="cfw-section-title">{{ app.t('Appearance') }}</div>
    <section class="cfw-card">
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Theme') }}</span>
        <div class="cfw-segmented">
          <button
            v-for="mode in (['light', 'dark', 'system'] as ThemeMode[])"
            :key="mode"
            class="cfw-seg-btn"
            :class="{ active: app.snapshot.themeMode === mode }"
            @click="app.setThemeMode(mode)"
          >
            {{ app.t(mode === 'light' ? 'Light' : mode === 'dark' ? 'Dark' : 'System') }}
          </button>
        </div>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Language') }}</span>
        <select
          class="cfw-select"
          :value="app.snapshot.locale"
          @change="app.setLocale(($event.target as HTMLSelectElement).value as 'en' | 'zh-CN')"
        >
          <option value="zh-CN">简体中文</option>
          <option value="en">English</option>
        </select>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Font Family') }}</span>
        <div class="cfw-row-right">
          <input v-model="fontDraft" class="cfw-input" placeholder="CFW MiSans" style="width: 190px" />
          <button class="cfw-btn sm primary" @click="saveFont">{{ app.t('Save') }}</button>
        </div>
      </div>

      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Custom CSS') }}</span>
        <button class="cfw-btn sm" @click="openCss">{{ app.t('Edit') }}</button>
      </div>
    </section>

    <div class="cfw-section-title">{{ app.t('System Proxy') }}</div>
    <section class="cfw-card">
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Proxy Type') }}</span>
        <div class="cfw-segmented">
          <button
            v-for="pt in (['http', 'pac'] as ProxyType[])"
            :key="pt"
            class="cfw-seg-btn"
            :class="{ active: app.snapshot.proxyType === pt }"
            @click="app.setSetting('proxyType', pt)"
          >
            {{ pt.toUpperCase() }}
          </button>
        </div>
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('PAC Script') }}</span>
        <button class="cfw-btn sm" @click="openPac">{{ app.t('Edit') }}</button>
      </div>
      <div class="cfw-card-pad" style="border-top: 1px solid var(--bc)">
        <div class="cfw-row-sub" style="margin-bottom: 8px">{{ app.t('Bypass') }}</div>
        <textarea
          v-model="bypassDraft"
          class="cfw-textarea"
          rows="3"
          placeholder="localhost;127.*;192.168.*;<local>"
        />
        <div style="display: flex; justify-content: flex-end; margin-top: 8px">
          <button class="cfw-btn sm primary" @click="saveBypass">{{ app.t('Save') }}</button>
        </div>
      </div>
    </section>

    <div class="cfw-section-title">{{ app.t('Profiles') }}</div>
    <section class="cfw-card">
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Parsers') }}</span>
        <button class="cfw-btn sm" @click="openParsers">{{ app.t('Edit') }}</button>
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Mixin') }}</span>
        <button class="cfw-btn sm" @click="openMixin">{{ app.t('Edit') }}</button>
      </div>
    </section>

    <div class="cfw-section-title">{{ app.t('Shortcuts') }}</div>
    <section class="cfw-card">
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Toggle Window') }}</span>
        <input v-model="hkToggleWindow" class="cfw-input" placeholder="Alt+C" style="width: 170px" />
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Toggle Proxy') }}</span>
        <input v-model="hkToggleProxy" class="cfw-input" placeholder="Alt+P" style="width: 170px" />
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Rule') }} / {{ app.t('Global') }} / {{ app.t('Direct') }}</span>
        <div class="cfw-row-right">
          <input v-model="hkRule" class="cfw-input" placeholder="Rule" style="width: 90px" />
          <input v-model="hkGlobal" class="cfw-input" placeholder="Global" style="width: 90px" />
          <input v-model="hkDirect" class="cfw-input" placeholder="Direct" style="width: 90px" />
          <button class="cfw-btn sm primary" @click="saveHotkeys">{{ app.t('Save') }}</button>
        </div>
      </div>
    </section>

    <div class="cfw-section-title">{{ app.t('Clash Core') }}</div>
    <section class="cfw-card">
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('External Controller') }}</span>
        <div class="cfw-row-right">
          <input v-model="ctrlHost" class="cfw-input" :placeholder="app.t('Controller Host')" style="width: 120px" />
          <input v-model="ctrlPort" class="cfw-input" :placeholder="app.t('Controller Port')" style="width: 80px; text-align: right" />
          <input v-model="ctrlSecret" class="cfw-input" type="password" :placeholder="app.t('Controller Secret')" style="width: 120px" />
          <button class="cfw-btn sm primary" @click="saveController">{{ app.t('Save') }}</button>
        </div>
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Latency Test URL') }}</span>
        <input v-model="testUrlDraft" class="cfw-input" style="width: 280px" />
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Latency Timeout (ms)') }}</span>
        <div class="cfw-row-right">
          <input v-model="testTimeoutDraft" class="cfw-input" style="width: 100px; text-align: right" />
          <button class="cfw-btn sm primary" @click="saveLatency">{{ app.t('Save') }}</button>
        </div>
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Break Connections on Switch') }}</span>
        <CfwSwitch
          :checked="Boolean(app.settings.breakConnections)"
          @change="(v) => app.patchSettings({ breakConnections: v })"
        />
      </div>
    </section>

    <div class="cfw-section-title">{{ app.t('Behavior') }}</div>
    <section class="cfw-card">
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Close to Tray') }}</span>
        <CfwSwitch :checked="app.snapshot.closeToTray" @change="(v) => app.setSetting('closeToTray', v)" />
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Silent Start') }}</span>
        <CfwSwitch :checked="app.snapshot.silentStart" @change="(v) => app.setSetting('silentStart', v)" />
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Lightweight Mode') }}</span>
        <CfwSwitch :checked="app.snapshot.lightweightMode" @change="(v) => app.setSetting('lightweightMode', v)" />
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Start with Windows') }}</span>
        <CfwSwitch :checked="app.snapshot.autoLaunch" @change="(v) => app.setSetting('autoLaunch', v)" />
      </div>
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Backup & Restore') }}</span>
        <div class="cfw-row-right">
          <button class="cfw-btn sm primary" @click="app.exportBackup()">{{ app.t('Export Backup') }}</button>
          <button class="cfw-btn sm" @click="app.importBackup()">{{ app.t('Import Backup') }}</button>
        </div>
      </div>
    </section>

    <CodeEditorModal
      :open="cssOpen"
      :title="app.t('Custom CSS')"
      :model-value="cssDraft"
      lang="css"
      @close="cssOpen = false"
      @save="(t) => app.patchSettings({ customCSS: t })"
    />
    <CodeEditorModal
      :open="mixinOpen"
      :title="app.t('Mixin')"
      :model-value="mixinDraft"
      lang="yaml"
      @close="mixinOpen = false"
      @save="(t) => app.patchSettings({ mixin: t })"
    />
    <CodeEditorModal
      :open="parsersOpen"
      :title="app.t('Parsers')"
      :model-value="parsersDraft"
      lang="yaml"
      @close="parsersOpen = false"
      @save="(t) => app.patchSettings({ parsers: t })"
    />
    <CodeEditorModal
      :open="pacOpen"
      :title="app.t('PAC Script')"
      :model-value="pacDraft"
      lang="js"
      @close="pacOpen = false"
      @save="(t) => app.patchSettings({ pacScript: t })"
    />
  </div>
</template>
