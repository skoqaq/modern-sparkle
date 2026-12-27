<script setup lang="ts">
import { onMounted, ref } from 'vue';
import CodeEditorModal from '../components/CodeEditorModal.vue';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const url = ref('');
const editorOpen = ref(false);
const editorTitle = ref('');
const editorFile = ref('');
const editorContent = ref('');

function formatBytes(n?: number): string {
  if (!n || n <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  const i = Math.min(units.length - 1, Math.floor(Math.log(n) / Math.log(1024)));
  return `${(n / Math.pow(1024, i)).toFixed(i === 0 ? 0 : 2)} ${units[i]}`;
}

function usageRatio(sub?: { upload?: number; download?: number; total?: number }): number {
  if (!sub?.total || sub.total <= 0) return 0;
  return Math.min(100, Math.round((((sub.upload ?? 0) + (sub.download ?? 0)) / sub.total) * 100));
}

async function download() {
  const target = url.value.trim();
  if (!target || !window.cfw) return;
  const res = await app.runTask(() => window.cfw!.profilesDownload(target));
  if (res) {
    app.profiles = res;
    url.value = '';
    app.notify(app.t('Success'));
  }
}

async function importFile() {
  const res = await window.cfw?.profilesImportFile();
  if (res) app.profiles = res;
}

async function select(index: number) {
  const res = await app.runTask(() => window.cfw!.profilesSelect(index));
  if (res) app.profiles = res;
}

async function update(index: number) {
  const res = await app.runTask(() => window.cfw!.profilesUpdate(index));
  if (res) app.profiles = res;
}

async function updateAll() {
  const res = await app.runTask(() => window.cfw!.profilesUpdateAll());
  if (res) app.profiles = res;
}

async function duplicate(index: number) {
  const res = await app.runTask(() => window.cfw!.profilesDuplicate(index));
  if (res) app.profiles = res;
}

async function remove(index: number) {
  const res = await app.runTask(() => window.cfw!.profilesDelete(index));
  if (res) app.profiles = res;
}

async function openEditor(time: string, name: string) {
  const text = await window.cfw?.profilesRead(time);
  if (typeof text === 'string') {
    editorFile.value = time;
    editorTitle.value = `${name} (${time})`;
    editorContent.value = text;
    editorOpen.value = true;
  }
}

async function saveEditor(content: string) {
  await app.runTask(() => window.cfw!.profilesWrite(editorFile.value, content), app.t('Save'));
}

onMounted(() => {
  void app.refreshProfiles();
});
</script>

<template>
  <div>
    <div style="display: flex; gap: 8px; margin-bottom: 12px; flex-wrap: wrap">
      <input
        v-model="url"
        type="text"
        :placeholder="app.t('Download from a URL')"
        style="flex: 1; min-width: 180px; padding: 6px 10px; border: 1px solid var(--cfw-border); border-radius: var(--cfw-radius); background: var(--cfw-surface); color: var(--cfw-text)"
        @keyup.enter="download"
      />
      <button class="cfw-btn primary" :disabled="app.working || !url.trim()" @click="download">
        {{ app.t('Download') }}
      </button>
      <button class="cfw-btn" :disabled="app.working" @click="updateAll">{{ app.t('Update All') }}</button>
      <button class="cfw-btn" @click="importFile">{{ app.t('Import') }}</button>
    </div>

    <div
      style="display: grid; grid-template-columns: repeat(auto-fill, minmax(240px, 1fr)); gap: 10px"
    >
      <section
        v-for="(item, idx) in app.profiles.files"
        :key="item.time"
        class="cfw-card"
        :style="{
          margin: 0,
          cursor: 'pointer',
          borderColor: app.profiles.index === idx ? 'var(--cfw-accent)' : 'var(--cfw-border)',
          borderLeftWidth: app.profiles.index === idx ? '3px' : '1px',
        }"
        @click="select(idx)"
      >
        <div style="padding: 12px">
          <div style="display: flex; justify-content: space-between; align-items: center; gap: 8px">
            <strong style="overflow: hidden; text-overflow: ellipsis; white-space: nowrap">{{ item.name }}</strong>
          </div>
          <div style="font-size: 11px; color: var(--cfw-text-muted); margin: 4px 0 8px">
            {{ item.url ? item.time : app.t('Local file') }}
          </div>
          <div v-if="item.subInfo?.total" style="margin-bottom: 8px">
            <div style="height: 4px; background: var(--cfw-border); border-radius: 2px; overflow: hidden">
              <div
                style="height: 100%; background: var(--cfw-accent)"
                :style="{ width: `${usageRatio(item.subInfo)}%` }"
              />
            </div>
            <div style="font-size: 11px; color: var(--cfw-text-muted); margin-top: 3px">
              {{ formatBytes((item.subInfo.upload ?? 0) + (item.subInfo.download ?? 0)) }} /
              {{ formatBytes(item.subInfo.total) }}
            </div>
          </div>
          <div style="display: flex; gap: 6px; flex-wrap: wrap" @click.stop>
            <button v-if="item.url" class="cfw-btn" @click="update(idx)">{{ app.t('Update') }}</button>
            <button class="cfw-btn" @click="openEditor(item.time, item.name)">YAML</button>
            <button class="cfw-btn" @click="duplicate(idx)">{{ app.t('Duplicate') }}</button>
            <button class="cfw-btn" @click="remove(idx)">{{ app.t('Delete') }}</button>
          </div>
        </div>
      </section>
    </div>

    <CodeEditorModal
      v-model:open="editorOpen"
      :title="editorTitle"
      :model-value="editorContent"
      language="yaml"
      @save="saveEditor"
    />
  </div>
</template>
