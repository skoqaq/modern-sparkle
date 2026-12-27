<script setup lang="ts">
import { ref } from 'vue';
import CfwSwitch from '../components/CfwSwitch.vue';
import CodeEditorModal from '../components/CodeEditorModal.vue';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const portEditing = ref(false);
const portDraft = ref('7890');
const mixinOpen = ref(false);
const mixinDraft = ref('');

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

async function cycleLogLevel() {
  const levels = ['info', 'warning', 'error', 'debug', 'silent'];
  const idx = levels.indexOf(app.snapshot.logLevel);
  const next = levels[(idx + 1) % levels.length];
  await app.setSetting('logLevel', next);
}

function openMixinEditor() {
  mixinDraft.value = typeof app.settings.mixin === 'string' ? app.settings.mixin : '';
  mixinOpen.value = true;
}

async function saveMixin(text: string) {
  await app.patchSettings({ mixin: text });
  app.notify(app.t('Save'));
}

async function restartCore() {
  await app.runTask(() => window.cfw!.coreRestart(), app.t('Core restarted'));
}
</script>

<template>
  <div>
    <h1 style="margin: 0 0 12px; font-size: 20px; font-weight: 500">
      CFW Mihomo {{ app.snapshot.edition }}
      <span style="font-size: 12px; color: var(--cfw-text-muted); margin-left: 6px">
        v{{ app.snapshot.version }}
      </span>
    </h1>

    <section class="cfw-card">
      <div class="cfw-row">
        <span>{{ app.t('Port') }}</span>
        <div style="display: flex; align-items: center; gap: 8px">
          <button class="cfw-btn" @click="app.openTerminal()">&gt;_</button>
          <template v-if="portEditing">
            <input
              v-model="portDraft"
              type="number"
              style="width: 82px"
              @keyup.enter="commitPort"
              @blur="commitPort"
            />
          </template>
          <button v-else class="cfw-link" @click="startEditPort">
            {{ app.snapshot.port }}
          </button>
        </div>
      </div>
      <div class="cfw-row">
        <span>{{ app.t('Allow LAN') }}</span>
        <CfwSwitch :checked="app.snapshot.allowLan" @change="(v) => app.setSetting('allowLan', v)" />
      </div>
      <div class="cfw-row">
        <span>{{ app.t('Log Level') }}</span>
        <button class="cfw-link" @click="cycleLogLevel">{{ app.snapshot.logLevel }}</button>
      </div>
      <div class="cfw-row">
        <span>IPv6</span>
        <CfwSwitch :checked="app.snapshot.ipv6" @change="(v) => app.setSetting('ipv6', v)" />
      </div>
      <div class="cfw-row">
        <span>{{ app.t('Clash Core') }}</span>
        <div style="display: flex; align-items: center; gap: 8px">
          <span>{{ app.snapshot.coreVersion }}</span>
          <button class="cfw-btn" :disabled="app.working" @click="restartCore">
            {{ app.t('Restart core') }}
          </button>
        </div>
      </div>
      <div class="cfw-row">
        <span>{{ app.t('Home Directory') }}</span>
        <button class="cfw-link" @click="app.openPath('home')">
          {{ app.t('Open Folder') }}
        </button>
      </div>
    </section>

    <section class="cfw-card">
      <div class="cfw-row">
        <span>
          {{ app.t('Service Mode') }}
          <span :style="{ color: app.globeColor, marginLeft: '6px' }">●</span>
        </span>
        <span style="color: var(--cfw-text-muted)">{{ app.snapshot.serviceState }}</span>
      </div>
      <div class="cfw-row">
        <span>{{ app.t('TUN Mode') }}</span>
        <CfwSwitch :checked="app.snapshot.tunEnable" @change="(v) => app.setSetting('tunEnable', v)" />
      </div>
      <div class="cfw-row">
        <span>{{ app.t('Mixin') }}</span>
        <div style="display: flex; align-items: center; gap: 8px">
          <button class="cfw-btn" @click="openMixinEditor">&lt;/&gt;</button>
          <CfwSwitch :checked="app.snapshot.mixinEnable" @change="(v) => app.setSetting('mixinEnable', v)" />
        </div>
      </div>
      <div class="cfw-row">
        <span>{{ app.t('System Proxy') }}</span>
        <CfwSwitch :checked="app.snapshot.systemProxy" @change="(v) => app.setSetting('systemProxy', v)" />
      </div>
      <div class="cfw-row">
        <span>{{ app.t('Start with Windows') }}</span>
        <CfwSwitch :checked="app.snapshot.autoLaunch" @change="(v) => app.setSetting('autoLaunch', v)" />
      </div>
    </section>

    <section class="cfw-card">
      <div class="cfw-row">
        <span>{{ app.t('Backup') }}</span>
        <div style="display: flex; gap: 8px">
          <button class="cfw-btn primary" :disabled="app.working" @click="app.exportBackup()">
            {{ app.t('Export backup') }}
          </button>
          <button class="cfw-btn" :disabled="app.working" @click="app.importBackup()">
            {{ app.t('Import backup') }}
          </button>
        </div>
      </div>
    </section>

    <CodeEditorModal
      v-model:open="mixinOpen"
      title="Mixin YAML"
      :model-value="mixinDraft"
      language="yaml"
      @save="saveMixin"
    />
  </div>
</template>
