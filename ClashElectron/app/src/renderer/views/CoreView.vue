<script setup lang="ts">
import { computed, onMounted, ref } from 'vue';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const available = ref('');
const statusMsg = ref('');
const statusErr = ref(false);

const runningTag = computed(() =>
  app.snapshot.coreVersion.replace(/^Mihomo\s*/i, '').trim(),
);

async function runCoreTask(fn: () => Promise<string | void>) {
  statusMsg.value = '';
  statusErr.value = false;
  try {
    const out = await app.runTask(fn);
    if (typeof out === 'string' && out) {
      statusMsg.value = out;
    }
  } catch (err) {
    statusErr.value = true;
    statusMsg.value = err instanceof Error ? err.message : String(err);
  } finally {
    await app.refreshSubconverter();
  }
}

async function checkUpdates() {
  await runCoreTask(async () => {
    const res = await window.cfw!.coreCheckLatest();
    const tag = res?.latest || '';
    available.value = tag && tag !== runningTag.value ? tag : '';
    const msg = available.value
      ? `${app.t('Available')} · ${tag}`
      : app.t('Up to date');
    app.notify(msg);
    return msg;
  });
}

async function installUpdate() {
  if (!available.value) return;
  const tag = available.value;
  await runCoreTask(async () => {
    const res = await window.cfw!.coreUpdate(tag);
    available.value = '';
    const msg = `Mihomo ${res.version}`;
    app.notify(msg);
    return msg;
  });
}

async function rollbackCore() {
  if (!window.confirm(app.t('Did you mean to restore the previous core?'))) return;
  await runCoreTask(async () => {
    const res = await window.cfw!.coreRollback();
    const msg = `Mihomo ${res.version}`;
    app.notify(msg);
    return msg;
  });
}

async function linkProfilesFolder() {
  await runCoreTask(async () => {
    const res = await window.cfw!.profilesLinkLegacy();
    if (res?.linked) {
      const msg = `${app.t('Subscription profiles shared at')} ${res.target} · ${app.t('Used by CFW 0.20.21, CFW Native and ClashModern; ~/.config/mihomo is a compatibility alias.')}`;
      app.notify(app.t('Profiles folder linked'));
      return msg;
    }
  });
}

async function validate() {
  await runCoreTask(async () => {
    const res = await window.cfw!.coreValidate();
    if (!res.ok) {
      statusErr.value = true;
      app.notify(res.output, true);
      return res.output;
    }
    const msg = app.t('Configuration is valid');
    app.notify(msg);
    return msg;
  });
}

async function restartCore() {
  await runCoreTask(async () => {
    await window.cfw!.coreRestart();
    const msg = app.t('Core restarted');
    app.notify(msg);
    return msg;
  });
}

async function flushFakeIp() {
  await runCoreTask(async () => {
    await window.cfw!.coreFlushFakeIp();
    const msg = app.t('FakeIP flushed');
    app.notify(msg);
    return msg;
  });
}

async function flushDns() {
  await runCoreTask(async () => {
    await window.cfw!.coreFlushDns();
    const msg = app.t('DNS flushed');
    app.notify(msg);
    return msg;
  });
}

async function openSubconverter() {
  await runCoreTask(async () => {
    const info = await window.cfw!.subconverterStart();
    app.subconv = info;
    if (info.url) {
      await window.cfw!.openExternal(info.url);
    }
    const msg = `${app.t('Subconverter running at')} ${info.url}`;
    app.notify(msg);
    return msg;
  });
}

async function stopSubconverter() {
  await runCoreTask(async () => {
    app.subconv = await window.cfw!.subconverterStop();
    const msg = app.t('Subconverter stopped');
    app.notify(msg);
    return msg;
  });
}

onMounted(() => {
  void app.refreshSubconverter();
});
</script>

<template>
  <div class="maint-page">
    <section class="cfw-card cfw-card-pad">
      <h2>{{ app.t('Core updates') }}</h2>
      <div class="core-line">
        <span>{{ app.t('Running core') }} · {{ app.snapshot.coreVersion || app.t('Unknown') }}</span>
        <span class="proc-names">{{ app.t('Processes and service') }}: ModernSparkle-{{ app.snapshot.edition }}.exe, mihomo.exe, MihomoService.exe, CFWMihomo{{ app.snapshot.edition }}</span>
        <span v-if="available" class="cfw-badge primary">{{ app.t('Available') }} · {{ available }}</span>
      </div>
      <div class="btn-row">
        <button class="cfw-btn" :class="{ primary: !available }" :disabled="app.working" @click="checkUpdates">
          {{ app.t('Check for updates') }}
        </button>
        <button v-if="available" class="cfw-btn primary" :disabled="app.working" @click="installUpdate">
          {{ app.t('Install update') }}
        </button>
        <button v-if="app.snapshot.coreCanRollback" class="cfw-btn" :disabled="app.working" @click="rollbackCore">
          {{ app.t('Restore previous core') }}
        </button>
      </div>
    </section>

    <section class="cfw-card cfw-card-pad">
      <h2>{{ app.t('Core & Profiles') }}</h2>
      <div class="btn-row" style="margin-bottom: 8px">
        <button class="cfw-btn" :disabled="app.working" @click="validate">{{ app.t('Validate configuration') }}</button>
        <button class="cfw-btn" :disabled="app.working" @click="restartCore">{{ app.t('Restart core') }}</button>
        <button class="cfw-btn" :disabled="app.working" @click="app.openPath('logs')">{{ app.t('Open core logs') }}</button>
        <button class="cfw-btn" :disabled="app.working" @click="app.openPath('home')">{{ app.t('Open configuration folder') }}</button>
        <button class="cfw-btn" :disabled="app.working" @click="linkProfilesFolder">{{ app.t('Link subscription profiles') }}</button>
      </div>
      <div class="btn-row">
        <button class="cfw-btn" :disabled="app.working" @click="app.exportBackup()">{{ app.t('Export backup') }}</button>
        <button class="cfw-btn" :disabled="app.working" @click="app.importBackup()">{{ app.t('Import backup') }}</button>
        <button class="cfw-btn" :disabled="app.working" @click="flushFakeIp">{{ app.t('Flush FakeIP') }}</button>
        <button class="cfw-btn" :disabled="app.working" @click="flushDns">{{ app.t('Flush DNS') }}</button>
        <button
          v-if="app.subconv.available"
          class="cfw-btn"
          :disabled="app.working"
          @click="openSubconverter"
        >
          {{ app.subconv.running ? app.t('Open Subconverter') : app.t('Local Subconverter') }}
        </button>
        <button
          v-if="app.subconv.running"
          class="cfw-btn danger"
          :disabled="app.working"
          @click="stopSubconverter"
        >
          {{ app.t('Stop Subconverter') }}
        </button>
      </div>
    </section>

    <section class="cfw-card cfw-card-pad">
      <h2>{{ app.t('Language') }}</h2>
      <select
        class="cfw-select"
        :value="app.snapshot.locale"
        @change="app.setLocale(($event.target as HTMLSelectElement).value as 'en' | 'zh-CN')"
      >
        <option value="en">English</option>
        <option value="zh-CN">简体中文</option>
      </select>
    </section>

    <p class="font-credit">{{ app.snapshot.locale === 'zh-CN' ? app.t('font credit') : 'MiSans typeface by Xiaomi.' }}</p>

    <p v-if="app.working || statusMsg" class="status-banner" :class="{ 'is-error': statusErr }">
      {{ app.working ? app.t('Working…') : statusMsg }}
    </p>
  </div>
</template>

<style scoped>
.maint-page {
  padding: 16px 20px 24px;
}

.maint-page h2 {
  margin: 0 0 12px;
  font-size: 19px;
  font-weight: 560;
  letter-spacing: -0.02em;
  color: var(--fgc);
}

.core-line {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 8px;
  margin-bottom: 12px;
  font-size: 14px;
  color: var(--fgc);
}

.proc-names {
  flex-basis: 100%;
  font-size: 12px;
  color: var(--mi-muted, var(--fgc));
}

.btn-row {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
}

.font-credit {
  margin: 6px 4px 0;
  font-size: 12px;
  color: var(--mi-muted);
}

.status-banner {
  margin-top: 12px;
  padding: 10px 14px;
  border-radius: 12px;
  border: 1px solid var(--bc);
  background: var(--mi-surface-container);
  color: var(--fgc);
  font-size: 12.5px;
  white-space: pre-wrap;
  word-break: break-word;
  user-select: text;
}

.status-banner.is-error {
  background: var(--mi-error-container);
  border-color: var(--mi-error);
  color: var(--mi-expired);
}
</style>
