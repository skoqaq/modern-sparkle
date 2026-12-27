<script setup lang="ts">
import { ref } from 'vue';
import CfwSwitch from '../components/CfwSwitch.vue';
import CodeEditorModal from '../components/CodeEditorModal.vue';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const cssOpen = ref(false);
const mixinOpen = ref(false);
const cssDraft = ref('');
const mixinDraft = ref('');

function openCss() {
  cssDraft.value = typeof app.settings.customCSS === 'string' ? app.settings.customCSS : '';
  cssOpen.value = true;
}

function openMixin() {
  mixinDraft.value = typeof app.settings.mixin === 'string' ? app.settings.mixin : '';
  mixinOpen.value = true;
}
</script>

<template>
  <div>
    <section class="cfw-card">
      <div class="cfw-row">
        <strong>{{ app.t('Appearance') }}</strong>
      </div>
      <div class="cfw-row">
        <span>{{ app.t('Dark Theme') }}</span>
        <CfwSwitch :checked="app.snapshot.dark" @change="(v) => app.setSetting('dark', v)" />
      </div>
      <div class="cfw-row">
        <span>{{ app.t('Language') }}</span>
        <select
          class="cfw-btn"
          :value="app.snapshot.locale"
          @change="app.setLocale(($event.target as HTMLSelectElement).value as 'en' | 'zh-CN')"
        >
          <option value="en">English</option>
          <option value="zh-CN">简体中文</option>
        </select>
      </div>
      <div class="cfw-row">
        <span>Custom CSS</span>
        <button class="cfw-btn" @click="openCss">{{ app.t('Edit') }}</button>
      </div>
    </section>

    <section class="cfw-card">
      <div class="cfw-row">
        <strong>{{ app.t('Profiles') }}</strong>
      </div>
      <div class="cfw-row">
        <span>Mixin YAML</span>
        <button class="cfw-btn" @click="openMixin">{{ app.t('Edit') }}</button>
      </div>
      <div class="cfw-row">
        <span>{{ app.t('Mixin') }}</span>
        <CfwSwitch :checked="app.snapshot.mixinEnable" @change="(v) => app.setSetting('mixinEnable', v)" />
      </div>
    </section>

    <CodeEditorModal
      v-model:open="cssOpen"
      title="Custom CSS"
      :model-value="cssDraft"
      language="css"
      @save="(v) => app.patchSettings({ customCSS: v })"
    />
    <CodeEditorModal
      v-model:open="mixinOpen"
      title="Mixin YAML"
      :model-value="mixinDraft"
      language="yaml"
      @save="(v) => app.patchSettings({ mixin: v })"
    />
  </div>
</template>
