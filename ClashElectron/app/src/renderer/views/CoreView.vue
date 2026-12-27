<script setup lang="ts">
import { ref } from 'vue';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const latest = ref('');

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
    <section class="cfw-card">
      <div class="cfw-row">
        <strong>{{ app.t('Core updates') }}</strong>
        <span style="color: var(--cfw-text-muted)">{{ app.snapshot.coreVersion }}</span>
      </div>
      <div class="cfw-row">
        <span>{{ latest ? `${app.t('Available')} · ${latest}` : app.t('Running core') }}</span>
        <div style="display: flex; gap: 8px">
          <button class="cfw-btn primary" :disabled="app.working" @click="checkUpdates">
            {{ app.t('Check for updates') }}
          </button>
          <button class="cfw-btn" :disabled="app.working" @click="restartCore">
            {{ app.t('Restart core') }}
          </button>
        </div>
      </div>
    </section>

    <section class="cfw-card">
      <div class="cfw-row">
        <strong>{{ app.t('Core & Profiles') }}</strong>
        <div style="display: flex; gap: 8px; flex-wrap: wrap">
          <button class="cfw-btn" :disabled="app.working" @click="validate">
            {{ app.t('Validate configuration') }}
          </button>
          <button class="cfw-btn" :disabled="app.working" @click="flushFakeIp">
            {{ app.t('Flush FakeIP') }}
          </button>
          <button class="cfw-btn" :disabled="app.working" @click="flushDns">
            {{ app.t('Flush DNS') }}
          </button>
          <button class="cfw-btn" @click="app.openPath('logs')">{{ app.t('Open core logs') }}</button>
          <button class="cfw-btn" @click="app.openPath('home')">{{ app.t('Open configuration folder') }}</button>
          <button class="cfw-btn primary" :disabled="app.working" @click="app.exportBackup()">
            {{ app.t('Export backup') }}
          </button>
          <button class="cfw-btn" :disabled="app.working" @click="app.importBackup()">
            {{ app.t('Import backup') }}
          </button>
          <button v-if="app.subconv.available" class="cfw-btn" @click="toggleSubconv">
            {{ app.subconv.running ? 'Stop Subconverter' : 'Local Subconverter' }}
          </button>
        </div>
      </div>
    </section>
  </div>
</template>
