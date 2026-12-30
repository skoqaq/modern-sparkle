<script setup lang="ts">
import { computed, ref } from 'vue';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const latest = ref('');

const serviceLabel = computed(() => {
  const s = app.snapshot.serviceState;
  if (s === 'running') return app.snapshot.serviceNeedUpdate ? app.t('Needs Update') : app.t('Running');
  if (s === 'stopped') return app.t('Stopped');
  if (s === 'not_installed') return app.t('Not Installed');
  return s;
});

async function checkUpdates() {
  const res = await app.runTask(() => window.cfw!.coreCheckLatest());
  if (res?.latest) {
    latest.value = res.latest;
    app.notify(`${app.t('Available')} · ${res.latest}`);
  }
}

async function validate() {
  const res = await app.runTask(() => window.cfw!.coreValidate());
  if (res) {
    app.notify(res.ok ? app.t('Configuration is valid') : res.output, !res.ok);
  }
}

async function restartCore() {
  await app.runTask(() => window.cfw!.coreRestart(), app.t('Core restarted'));
}

async function flushFakeIp() {
  await app.runTask(() => window.cfw!.coreFlushFakeIp(), 'FakeIP flushed');
}

async function flushDns() {
  await app.runTask(() => window.cfw!.coreFlushDns(), 'DNS flushed');
}

async function updateGeo() {
  await app.runTask(() => window.cfw!.coreUpdateGeo(), app.t('GeoIP updated'));
}

async function runService(action: 'install' | 'reinstall' | 'uninstall' | 'start' | 'stop') {
  await app.runTask(() => app.serviceAction(action));
}

async function toggleSubconv() {
  if (!window.cfw) return;
  const res = await app.runTask(async () =>
    app.subconv.running ? window.cfw!.subconverterStop() : window.cfw!.subconverterStart(),
  );
  if (res) app.subconv = res;
}
</script>

<template>
  <div>
    <section class="cfw-card cfw-card-pad">
      <h2 style="margin: 0 0 8px; font-size: 18px; font-weight: 600">{{ app.t('Core Maintenance') }}</h2>
      <div style="display: flex; align-items: center; gap: 8px; margin-bottom: 14px; flex-wrap: wrap">
        <span>{{ app.snapshot.coreVersion }}</span>
        <span v-if="latest" class="cfw-badge primary">{{ app.t('Available') }} · {{ latest }}</span>
        <span class="cfw-badge" :class="app.snapshot.connected ? 'success' : 'error'">
          {{ app.snapshot.connected ? app.t('Connected') : app.t('Disconnected') }}
        </span>
      </div>
      <div style="display: flex; gap: 8px; flex-wrap: wrap">
        <button class="cfw-btn primary" @click="checkUpdates">{{ app.t('Check Latest') }}</button>
        <button class="cfw-btn" @click="restartCore">{{ app.t('Restart Core') }}</button>
        <button class="cfw-btn" @click="validate">{{ app.t('Validate Config') }}</button>
        <button class="cfw-btn" @click="updateGeo">{{ app.t('Update GeoIP') }}</button>
        <button class="cfw-btn" @click="flushFakeIp">{{ app.t('Flush FakeIP') }}</button>
        <button class="cfw-btn" @click="flushDns">{{ app.t('Flush DNS') }}</button>
        <button class="cfw-btn" @click="app.openPath('home')">{{ app.t('Open Folder') }}</button>
        <button class="cfw-btn" @click="app.openPath('logs')">{{ app.t('Open Logs') }}</button>
      </div>
    </section>

    <section class="cfw-card cfw-card-pad">
      <div style="display: flex; align-items: center; justify-content: space-between; margin-bottom: 12px">
        <h2 style="margin: 0; font-size: 16px; font-weight: 600">{{ app.t('Service Mode') }}</h2>
        <span class="cfw-badge" :class="app.snapshot.serviceState === 'running' ? 'success' : ''">
          {{ serviceLabel }}
        </span>
      </div>
      <div style="display: flex; gap: 8px; flex-wrap: wrap">
        <button class="cfw-btn primary" @click="runService('install')">{{ app.t('Install') }}</button>
        <button class="cfw-btn" @click="runService('reinstall')">{{ app.t('Reinstall') }}</button>
        <button class="cfw-btn" @click="runService('start')">{{ app.t('Start') }}</button>
        <button class="cfw-btn" @click="runService('stop')">{{ app.t('Stop') }}</button>
        <button class="cfw-btn danger" @click="runService('uninstall')">{{ app.t('Uninstall') }}</button>
      </div>
    </section>

    <section class="cfw-card cfw-card-pad">
      <div style="display: flex; align-items: center; justify-content: space-between; margin-bottom: 12px">
        <h2 style="margin: 0; font-size: 16px; font-weight: 600">{{ app.t('Subconverter') }}</h2>
        <span class="cfw-badge" :class="app.subconv.running ? 'success' : ''">
          {{ app.subconv.running ? app.t('Running') : app.t('Stopped') }}
        </span>
      </div>
      <div style="display: flex; gap: 8px; flex-wrap: wrap">
        <button class="cfw-btn" :disabled="!app.subconv.available" @click="toggleSubconv">
          {{ app.subconv.running ? app.t('Stop') : app.t('Start') }}
        </button>
        <button
          v-if="app.subconv.running && app.subconv.url"
          class="cfw-btn primary"
          @click="app.openExternal(app.subconv.url)"
        >
          {{ app.t('Open Web UI') }}
        </button>
      </div>
    </section>

    <section class="cfw-card cfw-card-pad">
      <h2 style="margin: 0 0 12px; font-size: 16px; font-weight: 600">{{ app.t('Backup & Restore') }}</h2>
      <div style="display: flex; gap: 8px; flex-wrap: wrap">
        <button class="cfw-btn primary" @click="app.exportBackup()">{{ app.t('Export Backup') }}</button>
        <button class="cfw-btn" @click="app.importBackup()">{{ app.t('Import Backup') }}</button>
      </div>
    </section>
  </div>
</template>
