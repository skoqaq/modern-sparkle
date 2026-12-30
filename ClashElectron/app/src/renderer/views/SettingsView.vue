<script setup lang="ts">
import { onMounted, ref } from 'vue';
import CfwSwitch from '../components/CfwSwitch.vue';
import CodeEditorModal from '../components/CodeEditorModal.vue';
import type { ThemeMode } from '@shared/types';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const cssOpen = ref(false);
const mixinOpen = ref(false);
const cssDraft = ref('');
const mixinDraft = ref('');
const bypassDraft = ref('');
const testUrlDraft = ref('');
const testTimeoutDraft = ref('5000');

function syncDrafts() {
  bypassDraft.value = typeof app.settings.bypass === 'string' ? app.settings.bypass : '';
  testUrlDraft.value =
    typeof app.settings.latencyTestUrl === 'string'
      ? app.settings.latencyTestUrl
      : 'https://www.gstatic.com/generate_204';
  testTimeoutDraft.value = String(app.settings.latencyTestTimeout ?? 5000);
}

function openCss() {
  cssDraft.value = typeof app.settings.customCSS === 'string' ? app.settings.customCSS : '';
  cssOpen.value = true;
}

function openMixin() {
  mixinDraft.value = typeof app.settings.mixin === 'string' ? app.settings.mixin : '';
  mixinOpen.value = true;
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
        <span class="cfw-row-title">{{ app.t('Custom CSS') }}</span>
        <button class="cfw-btn sm" @click="openCss">{{ app.t('Edit') }}</button>
      </div>
    </section>

    <div class="cfw-section-title">{{ app.t('System Proxy') }}</div>
    <section class="cfw-card cfw-card-pad">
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
    </section>

    <div class="cfw-section-title">{{ app.t('Clash Core') }}</div>
    <section class="cfw-card">
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('External Controller') }}</span>
        <code class="cfw-row-sub" style="user-select: text">{{ app.controller.baseUrl }}</code>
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
      <div class="cfw-row">
        <span class="cfw-row-title">{{ app.t('Mixin') }}</span>
        <button class="cfw-btn sm" @click="openMixin">{{ app.t('Edit') }}</button>
      </div>
    </section>

    <div class="cfw-section-title">{{ app.t('Behavior') }}</div>
    <section class="cfw-card">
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
  </div>
</template>
