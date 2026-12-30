<script setup lang="ts">
import { onMounted, ref } from 'vue';
import CodeEditorModal from '../components/CodeEditorModal.vue';
import { formatBytes, useAppStore } from '../stores/app';

const app = useAppStore();
const url = ref('');
const dragging = ref(false);
const dragIndex = ref<number | null>(null);
const editorOpen = ref(false);
const editorTitle = ref('');
const editorFile = ref('');
const editorContent = ref('');

const metaOpen = ref(false);
const metaIndex = ref(-1);
const metaName = ref('');
const metaUrl = ref('');
const metaInterval = ref('');
const metaHome = ref('');

const convOpen = ref(false);
const convUrl = ref('');
const convTarget = ref('clash');

function usageRatio(sub?: { upload?: number; download?: number; total?: number }): number {
  if (!sub?.total || sub.total <= 0) return 0;
  return Math.min(100, Math.round((((sub.upload ?? 0) + (sub.download ?? 0)) / sub.total) * 100));
}

function isExpired(expire?: number): boolean {
  if (!expire || expire <= 0) return false;
  return expire * 1000 < Date.now();
}

function formatExpire(expire?: number): string {
  if (!expire || expire <= 0) return '';
  return new Date(expire * 1000).toISOString().slice(0, 10);
}

async function download() {
  const target = url.value.trim();
  if (!target || !window.cfw) return;
  const res = await app.runTask(() => window.cfw!.profilesDownload(target));
  if (res) {
    app.profiles = res;
    url.value = '';
    app.notify(app.t('Download'));
  }
}

async function runConvert() {
  const raw = convUrl.value.trim();
  if (!raw || !window.cfw) return;
  const res = await app.runTask(() => window.cfw!.profilesConvertDownload(raw, convTarget.value));
  if (res) {
    app.profiles = res;
    convUrl.value = '';
    convOpen.value = false;
    app.notify(app.t('Download'));
  }
}

async function importFile() {
  const res = await window.cfw?.profilesImportFile();
  if (res) app.profiles = res;
}

function onRootDragOver() {
  if (dragIndex.value === null) dragging.value = true;
}

async function onDropFile(ev: DragEvent) {
  dragging.value = false;
  if (dragIndex.value !== null) {
    dragIndex.value = null;
    return;
  }
  const file = ev.dataTransfer?.files?.[0] as (File & { path?: string }) | undefined;
  if (!file?.path || !window.cfw) return;
  const res = await app.runTask(() => window.cfw!.profilesImportPath(file.path!));
  if (res) app.profiles = res;
}

function onCardDragStart(idx: number) {
  dragIndex.value = idx;
}

async function onCardDrop(targetIdx: number) {
  const from = dragIndex.value;
  dragIndex.value = null;
  if (from === null || from === targetIdx || !window.cfw) return;
  const res = await window.cfw.profilesReorder(from, targetIdx);
  app.profiles = res;
}

async function select(index: number) {
  const res = await app.runTask(() => window.cfw!.profilesSelect(index));
  if (res) app.profiles = res;
}

async function updateOne(index: number) {
  const res = await app.runTask(() => window.cfw!.profilesUpdate(index), app.t('Update'));
  if (res) app.profiles = res;
}

async function updateAll() {
  const res = await app.runTask(() => window.cfw!.profilesUpdateAll(), app.t('Update All'));
  if (res) app.profiles = res;
}

function openMeta(idx: number) {
  const item = app.profiles.files[idx];
  if (!item) return;
  metaIndex.value = idx;
  metaName.value = item.name;
  metaUrl.value = item.url ?? '';
  metaInterval.value = item.interval ? String(item.interval) : '';
  metaHome.value = item.home ?? '';
  metaOpen.value = true;
}

async function saveMeta() {
  if (!window.cfw || metaIndex.value < 0) return;
  const intervalNum = Number(metaInterval.value);
  const res = await app.runTask(() =>
    window.cfw!.profilesUpdateMeta(metaIndex.value, {
      name: metaName.value,
      url: metaUrl.value,
      interval: Number.isFinite(intervalNum) && intervalNum > 0 ? intervalNum : undefined,
      home: metaHome.value,
    }),
  );
  if (res) {
    app.profiles = res;
    metaOpen.value = false;
    app.notify(app.t('Save'));
  }
}

async function editProfile(time: string, name: string) {
  const content = await window.cfw?.profilesRead(time);
  if (content !== undefined) {
    editorTitle.value = name;
    editorFile.value = time;
    editorContent.value = content;
    editorOpen.value = true;
  }
}

async function saveProfile(text: string) {
  await window.cfw?.profilesWrite(editorFile.value, text);
  app.notify(app.t('Save'));
}

async function openExternal(time: string) {
  await window.cfw?.profilesOpenExternal(time);
}

async function duplicate(index: number) {
  const res = await app.runTask(() => window.cfw!.profilesDuplicate(index));
  if (res) app.profiles = res;
}

async function remove(index: number) {
  const res = await app.runTask(() => window.cfw!.profilesDelete(index));
  if (res) app.profiles = res;
}

onMounted(() => {
  void app.refreshProfiles();
});
</script>

<template>
  <div
    class="profiles-root"
    @dragover.prevent="onRootDragOver"
    @dragleave.prevent="dragging = false"
    @drop.prevent="onDropFile"
  >
    <div class="cfw-toolbar">
      <div style="position: relative; flex: 1 1 220px; min-width: 180px">
        <input
          v-model="url"
          class="cfw-input"
          style="width: 100%; padding-right: 32px"
          placeholder="https://example.com/sub.yaml"
          @keyup.enter="download"
        />
        <button
          v-if="url"
          class="cfw-icon-btn"
          style="position: absolute; right: 2px; top: 2px; width: 28px; height: 28px"
          @click="url = ''"
        >
          ×
        </button>
      </div>
      <button class="cfw-btn primary" @click="download">{{ app.t('Download') }}</button>
      <button class="cfw-btn" @click="importFile">{{ app.t('Import') }}</button>
      <button class="cfw-btn" @click="updateAll">{{ app.t('Update All') }}</button>
      <button v-if="app.subconv.available" class="cfw-btn" @click="convOpen = true">
        {{ app.t('Convert') }}
      </button>
    </div>

    <div v-if="dragging" class="drop-overlay">
      {{ app.t('Drop YAML file here to import') }}
    </div>

    <div v-if="app.profiles.files.length === 0" class="cfw-card cfw-empty">
      {{ app.t('No profiles yet') }}
    </div>

    <div v-else class="profiles-grid">
      <div
        v-for="(item, idx) in app.profiles.files"
        :key="item.time"
        class="profile-card"
        :class="{ active: app.profiles.index === idx }"
        draggable="true"
        @dragstart="onCardDragStart(idx)"
        @dragover.prevent
        @drop.stop.prevent="onCardDrop(idx)"
        @click="select(idx)"
      >
        <div class="profile-head">
          <div class="profile-name">{{ item.name }}</div>
          <div style="display: flex; gap: 4px; align-items: center">
            <span v-if="item.interval" class="cfw-badge">{{ item.interval }}h</span>
            <span v-if="!item.url" class="cfw-badge">{{ app.t('Local') }}</span>
          </div>
        </div>

        <div class="profile-sub">{{ item.url || item.time }}</div>

        <template v-if="item.subInfo?.total">
          <div class="profile-meter">
            <div :style="{ width: `${usageRatio(item.subInfo)}%` }" />
          </div>
          <div class="profile-meta">
            <span>
              {{ formatBytes((item.subInfo.upload ?? 0) + (item.subInfo.download ?? 0)) }} / {{ formatBytes(item.subInfo.total) }}
            </span>
            <span v-if="item.subInfo.expire" :style="{ color: isExpired(item.subInfo.expire) ? 'var(--mi-expired)' : 'var(--mi-muted)' }">
              {{ isExpired(item.subInfo.expire) ? app.t('Expired') : formatExpire(item.subInfo.expire) }}
            </span>
          </div>
        </template>

        <div class="profile-actions" @click.stop>
          <button v-if="item.url" class="cfw-btn sm" @click="updateOne(idx)">{{ app.t('Update') }}</button>
          <button class="cfw-btn sm" @click="editProfile(item.time, item.name)">{{ app.t('Edit') }}</button>
          <button class="cfw-btn sm" @click="openMeta(idx)">{{ app.t('Settings') }}</button>
          <button class="cfw-btn sm" @click="openExternal(item.time)">{{ app.t('Open') }}</button>
          <button class="cfw-btn sm" @click="duplicate(idx)">{{ app.t('Duplicate') }}</button>
          <button class="cfw-btn sm danger" @click="remove(idx)">{{ app.t('Delete') }}</button>
        </div>
      </div>
    </div>

    <!-- Profile Metadata Modal -->
    <div v-if="metaOpen" class="cfw-modal-backdrop" @click.self="metaOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Profile Settings') }}</h3>
        <div class="meta-form">
          <label>{{ app.t('Name') }}</label>
          <input v-model="metaName" class="cfw-input" />
          <label>URL</label>
          <input v-model="metaUrl" class="cfw-input" placeholder="https://..." />
          <label>{{ app.t('Interval (hours)') }}</label>
          <input v-model="metaInterval" class="cfw-input" placeholder="0" />
          <label>{{ app.t('Home URL') }}</label>
          <input v-model="metaHome" class="cfw-input" placeholder="https://..." />
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="metaOpen = false">{{ app.t('Cancel') }}</button>
          <button class="cfw-btn primary" @click="saveMeta">{{ app.t('Save') }}</button>
        </div>
      </div>
    </div>

    <!-- Subconverter Modal -->
    <div v-if="convOpen" class="cfw-modal-backdrop" @click.self="convOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Convert Subscription') }}</h3>
        <div class="meta-form">
          <label>URL</label>
          <input v-model="convUrl" class="cfw-input" placeholder="ss://... or https://..." />
          <label>Target</label>
          <select v-model="convTarget" class="cfw-select">
            <option value="clash">clash</option>
            <option value="clashr">clashr</option>
          </select>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="convOpen = false">{{ app.t('Cancel') }}</button>
          <button class="cfw-btn primary" @click="runConvert">{{ app.t('Download') }}</button>
        </div>
      </div>
    </div>

    <CodeEditorModal
      :open="editorOpen"
      :title="editorTitle"
      :model-value="editorContent"
      lang="yaml"
      @close="editorOpen = false"
      @save="saveProfile"
    />
  </div>
</template>

<style scoped>
.profiles-root {
  position: relative;
  min-height: 100%;
}

.drop-overlay {
  border: 2px dashed var(--mi-primary);
  border-radius: 16px;
  background: var(--mi-tertiary-container);
  color: var(--mi-primary);
  text-align: center;
  padding: 20px;
  margin-bottom: 12px;
  font-weight: 600;
}

.profiles-grid {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 10px;
}

@media (max-width: 620px) {
  .profiles-grid {
    grid-template-columns: minmax(0, 1fr);
  }
}

.profile-card {
  background: var(--mi-surface-container);
  border: 1px solid var(--mi-outline);
  border-radius: 16px;
  padding: 13px 15px;
  cursor: pointer;
  display: flex;
  flex-direction: column;
  gap: 8px;
  transition: border-color 0.14s ease, background 0.14s ease;
}

.profile-card.active {
  background: var(--mi-active);
  border-color: var(--mi-primary);
}

.profile-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
}

.profile-name {
  font-size: 14.5px;
  font-weight: 600;
  color: var(--fgc);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.profile-sub {
  font-size: 11.5px;
  color: var(--mi-muted);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.profile-meter {
  height: 4px;
  border-radius: 999px;
  background: var(--mi-secondary);
  overflow: hidden;
}

.profile-meter > div {
  height: 100%;
  background: var(--mi-primary);
  border-radius: 999px;
}

.profile-meta {
  display: flex;
  align-items: center;
  justify-content: space-between;
  font-size: 11.5px;
  color: var(--mi-muted);
  font-variant-numeric: tabular-nums;
}

.profile-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-top: 2px;
}

.meta-form {
  display: flex;
  flex-direction: column;
  gap: 8px;
}

.meta-form label {
  font-size: 12px;
  color: var(--mi-muted);
}
</style>
