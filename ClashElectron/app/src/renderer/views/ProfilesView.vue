<script setup lang="ts">
import { defineAsyncComponent, nextTick, onBeforeUnmount, onMounted, ref } from 'vue';
import { useRouter } from 'vue-router';
import QRCode from 'qrcode';
const CodeEditorModal = defineAsyncComponent(() => import('../components/CodeEditorModal.vue'));
import { formatBytes, useAppStore } from '../stores/app';

const app = useAppStore();
const router = useRouter();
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
const metaHeaders = ref('');

const convOpen = ref(false);
const convUrl = ref('');
const convTarget = ref('clash');

const ctxOpen = ref(false);
const ctxIndex = ref(-1);
const ctxX = ref(0);
const ctxY = ref(0);

const diffOpen = ref(false);
const diffTitle = ref('');
const diffLines = ref<Array<{ type: 'same' | 'add' | 'del'; text: string }>>([]);

const urlModalOpen = ref(false);
const urlModalTitle = ref('');
const urlModalText = ref('');
const urlQrDataUrl = ref('');

function computeLineDiff(
  aLines: string[],
  bLines: string[],
): Array<{ type: 'same' | 'add' | 'del'; text: string }> {
  // Trim common prefix/suffix first to keep LCS fast on large profiles.
  let start = 0;
  const maxStart = Math.min(aLines.length, bLines.length);
  while (start < maxStart && aLines[start] === bLines[start]) start++;

  let endA = aLines.length - 1;
  let endB = bLines.length - 1;
  while (endA >= start && endB >= start && aLines[endA] === bLines[endB]) {
    endA--;
    endB--;
  }

  const midA = aLines.slice(start, endA + 1);
  const midB = bLines.slice(start, endB + 1);
  const out: Array<{ type: 'same' | 'add' | 'del'; text: string }> = [];

  for (let i = Math.max(0, start - 3); i < start; i++) {
    out.push({ type: 'same', text: aLines[i] });
  }

  if (midA.length * midB.length <= 250000) {
    const m = midA.length;
    const n = midB.length;
    const dp: Uint32Array[] = Array.from({ length: m + 1 }, () => new Uint32Array(n + 1));
    for (let i = m - 1; i >= 0; i--) {
      for (let j = n - 1; j >= 0; j--) {
        dp[i][j] =
          midA[i] === midB[j]
            ? dp[i + 1][j + 1] + 1
            : Math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
    let i = 0;
    let j = 0;
    while (i < m && j < n) {
      if (midA[i] === midB[j]) {
        out.push({ type: 'same', text: midA[i] });
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        out.push({ type: 'del', text: midA[i++] });
      } else {
        out.push({ type: 'add', text: midB[j++] });
      }
    }
    while (i < m) out.push({ type: 'del', text: midA[i++] });
    while (j < n) out.push({ type: 'add', text: midB[j++] });
  } else {
    for (const line of midA.slice(0, 400)) out.push({ type: 'del', text: line });
    for (const line of midB.slice(0, 400)) out.push({ type: 'add', text: line });
  }

  for (let i = endA + 1; i < Math.min(aLines.length, endA + 4); i++) {
    out.push({ type: 'same', text: aLines[i] });
  }

  return out;
}

function profileUpdatedMs(
  timeFile: string,
  profileTimes?: Record<string, number>,
): number | null {
  const sec = profileTimes?.[timeFile];
  if (typeof sec === 'number' && sec > 0) return sec * 1000;
  const stem = timeFile.replace(/\.(yml|yaml)$/i, '');
  if (!/^\d+$/.test(stem)) return null;
  if (stem.length <= 10) return Number(stem) * 1000;
  if (stem.length <= 13) return Number(stem);
  return Math.floor(Number(stem) / 1_000_000);
}

function relativeUpdated(timeFile: string): string {
  const profileTimes = app.profiles.profileTimes as Record<string, number> | undefined;
  const updatedMs = profileUpdatedMs(timeFile, profileTimes);
  if (updatedMs === null || !Number.isFinite(updatedMs)) return '';
  const diffSec = Math.floor((Date.now() - updatedMs) / 1000);
  if (diffSec < 60) return app.t('Just now');
  const diffMin = Math.floor(diffSec / 60);
  if (diffMin < 60) return `${diffMin} ${app.t('min ago')}`;
  const hrs = Math.floor(diffMin / 60);
  if (hrs < 24) return `${hrs} ${app.t('hr ago')}`;
  return `${Math.floor(hrs / 24)} ${app.t('d ago')}`;
}

function hostOf(raw?: string): string {
  if (!raw) return app.t('Local file');
  try {
    return new URL(raw).hostname;
  } catch {
    return raw;
  }
}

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
  const d = new Date(expire * 1000);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
}

async function pasteUrl() {
  try {
    const txt = await navigator.clipboard.readText();
    if (txt) url.value = txt.trim();
  } catch {
    // ignore clipboard denied
  }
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
  const file = ev.dataTransfer?.files?.[0];
  if (!file || !window.cfw) return;
  const filePath = window.cfw.getPathForFile(file);
  if (!filePath) return;
  const res = await app.runTask(() => window.cfw!.profilesImportPath(filePath));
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

function openMenu(ev: MouseEvent, idx: number) {
  ctxIndex.value = idx;
  ctxX.value = Math.min(ev.clientX, window.innerWidth - 190);
  ctxY.value = Math.min(ev.clientY, window.innerHeight - 320);
  ctxOpen.value = true;
  void nextTick(() => {
    const first = document.querySelector<HTMLElement>('.ctx-menu button');
    first?.focus();
  });
}

function closeMenu() {
  ctxOpen.value = false;
}

function onGlobalKeydown(ev: KeyboardEvent) {
  if (ev.key === 'Escape' && ctxOpen.value) {
    ev.preventDefault();
    closeMenu();
  }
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
  closeMenu();
  const item = app.profiles.files[idx];
  if (!item) return;
  metaIndex.value = idx;
  metaName.value = item.name;
  metaUrl.value = item.url ?? '';
  metaInterval.value = item.interval ? String(item.interval) : '';
  metaHome.value = item.home ?? '';
  metaHeaders.value = item.headers ?? '';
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
      headers: metaHeaders.value,
    }),
  );
  if (res) {
    app.profiles = res;
    metaOpen.value = false;
    app.notify(app.t('Save'));
  }
}

async function editProfile(idx: number) {
  closeMenu();
  const item = app.profiles.files[idx];
  if (!item) return;
  if (app.settings.providersUseCfwEditor === false) {
    await window.cfw?.profilesOpenExternal(item.time);
    return;
  }
  const content = await window.cfw?.profilesRead(item.time);
  if (content !== undefined) {
    editorTitle.value = item.name;
    editorFile.value = item.time;
    editorContent.value = content;
    editorOpen.value = true;
  }
}

async function saveProfile(text: string) {
  const saved = await app.runTask(async () => {
    await window.cfw!.profilesWrite(editorFile.value, text);
    return true;
  }, app.t('Save'));
  if (saved) {
    editorContent.value = text;
    editorOpen.value = false;
  }
}

async function openExternal(idx: number) {
  closeMenu();
  const item = app.profiles.files[idx];
  if (item) await window.cfw?.profilesOpenExternal(item.time);
}

async function openWebPage(idx: number) {
  closeMenu();
  const item = app.profiles.files[idx];
  if (item?.home) {
    await app.runTask(() => app.openExternal(item.home!));
  }
}

async function showInFolder(idx: number) {
  closeMenu();
  const item = app.profiles.files[idx];
  if (item) await window.cfw?.profilesShowInFolder(item.time);
}

async function diffWithActive(idx: number) {
  closeMenu();
  const target = app.profiles.files[idx];
  const active = app.profiles.files[app.profiles.index];
  if (!target || !active || !window.cfw) return;
  const [aText, bText] = await Promise.all([
    window.cfw.profilesRead(active.time),
    window.cfw.profilesRead(target.time),
  ]);
  const lines = computeLineDiff(aText.split(/\r?\n/), bText.split(/\r?\n/));
  const hasChange = lines.some((l) => l.type !== 'same');
  diffTitle.value = `${active.name} ↔ ${target.name}`;
  diffLines.value = hasChange ? lines : [];
  diffOpen.value = true;
}

async function openUrlModal(idx: number) {
  closeMenu();
  const item = app.profiles.files[idx];
  if (!item?.url) return;
  urlModalTitle.value = item.name;
  urlModalText.value = item.url;
  try {
    urlQrDataUrl.value = await QRCode.toDataURL(item.url, { width: 220, margin: 1 });
  } catch {
    urlQrDataUrl.value = '';
  }
  urlModalOpen.value = true;
}

async function copyUrl(idx: number) {
  closeMenu();
  const item = app.profiles.files[idx];
  if (item?.url) {
    await navigator.clipboard?.writeText(item.url).catch(() => undefined);
    app.notify(app.t('Copied'));
  }
}

async function exportProfile(idx: number) {
  closeMenu();
  const item = app.profiles.files[idx];
  if (!item || !window.cfw) return;
  const saved = await window.cfw.profilesExport(item.time);
  if (saved) app.notify(`${app.t('Export')} · ${saved}`);
}

async function duplicate(idx: number) {
  closeMenu();
  const res = await app.runTask(() => window.cfw!.profilesDuplicate(idx));
  if (res) app.profiles = res;
}

async function remove(idx: number) {
  closeMenu();
  const item = app.profiles.files[idx];
  if (!item) return;
  const msg =
    app.snapshot.locale === 'zh-CN'
      ? `确定删除“${item.name}”吗？`
      : `Are you sure to delete "${item.name}"?`;
  if (!window.confirm(msg)) return;
  const res = await app.runTask(() => window.cfw!.profilesDelete(idx));
  if (res) app.profiles = res;
}

onMounted(() => {
  void app.refreshProfiles();
  window.addEventListener('click', closeMenu);
  window.addEventListener('keydown', onGlobalKeydown);
});

onBeforeUnmount(() => {
  window.removeEventListener('click', closeMenu);
  window.removeEventListener('keydown', onGlobalKeydown);
});
</script>

<template>
  <div
    id="main-server-view"
    @dragover.prevent="onRootDragOver"
    @dragleave.prevent="dragging = false"
    @drop.prevent="onDropFile"
  >
    <div class="remote-view">
      <div class="input-container">
        <input
          v-model="url"
          :placeholder="app.t('Download from a URL')"
          @keyup.enter="download"
        />
        <button
          v-if="url"
          class="input-action-btn"
          :title="app.t('Clear')"
          @click="url = ''"
        >
          ×
        </button>
        <button
          v-else
          class="input-action-btn"
          :title="app.t('Paste')"
          @click="pasteUrl"
        >
          <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
            <rect x="9" y="9" width="13" height="13" rx="2" />
            <path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1" />
          </svg>
        </button>
      </div>
      <div class="btns-container">
        <button class="cfw-btn primary" @click="download">{{ app.t('Download') }}</button>
        <button class="cfw-btn" @click="updateAll">{{ app.t('Update All') }}</button>
        <button class="cfw-btn" @click="importFile">{{ app.t('Import') }}</button>
        <button v-if="app.subconv.available" class="cfw-btn" @click="convOpen = true">{{ app.t('Convert') }}</button>
      </div>
    </div>

    <div v-if="dragging" class="drop-overlay">
      {{ app.t('Drop YAML file here to import') }}
    </div>

    <div v-if="app.profiles.files.length === 0" class="cfw-card cfw-empty" style="margin: 12px 20px">
      {{ app.t('No profiles yet') }}
    </div>

    <div v-else class="list-view">
      <div
        v-for="(item, idx) in app.profiles.files"
        :key="item.time"
        class="list-item"
        :class="{ 'item-cur': app.profiles.index === idx }"
        role="button"
        tabindex="0"
        draggable="true"
        @dragstart="onCardDragStart(idx)"
        @dragover.prevent
        @drop.stop.prevent="onCardDrop(idx)"
        @click="select(idx)"
        @keydown.enter.prevent="select(idx)"
        @keydown.space.prevent="select(idx)"
        @contextmenu.prevent.stop="openMenu($event, idx)"
      >
        <div class="item-main">
          <div class="item-name-top">
            <span class="item-title">{{ item.name }}</span>
            <span v-if="item.interval" class="cfw-badge">{{ item.interval }}h</span>
          </div>
          <div class="item-name-bottom">
            {{ hostOf(item.url) }}
            <span v-if="relativeUpdated(item.time)" class="item-rel"> ({{ relativeUpdated(item.time) }})</span>
          </div>
          <template v-if="item.subInfo?.total">
            <div class="profile-detail">
              <span>{{ app.t('Data used') }}</span>
              <span class="detail-val">
                {{ formatBytes((item.subInfo.upload ?? 0) + (item.subInfo.download ?? 0)) }} / {{ formatBytes(item.subInfo.total) }}
              </span>
            </div>
            <div class="profile-meter">
              <div :style="{ width: `${usageRatio(item.subInfo)}%` }" />
            </div>
          </template>
          <div v-if="item.subInfo?.expire" class="profile-detail" :class="{ 'profile-expired': isExpired(item.subInfo.expire) }">
            <span>{{ app.t(isExpired(item.subInfo.expire) ? 'Expired' : 'Expires') }}</span>
            <span>{{ formatExpire(item.subInfo.expire) }}</span>
          </div>
        </div>

        <div class="item-side" @click.stop>
          <button
            v-if="item.url"
            class="cfw-icon-btn"
            :title="app.t('Update')"
            @click="updateOne(idx)"
          >
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <path d="M23 4v6h-6M1 20v-6h6" />
              <path d="M3.51 9a9 9 0 0 1 14.85-3.36L23 10M1 14l4.64 4.36A9 9 0 0 0 20.49 15" />
            </svg>
          </button>
          <button
            v-else
            class="cfw-icon-btn"
            :title="app.t('Edit')"
            @click="editProfile(idx)"
          >
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <polyline points="16 18 22 12 16 6" />
              <polyline points="8 6 2 12 8 18" />
            </svg>
          </button>
          <button class="cfw-icon-btn" :title="app.t('Menu')" @click.stop="openMenu($event, idx)">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor">
              <circle cx="12" cy="5" r="1.8" />
              <circle cx="12" cy="12" r="1.8" />
              <circle cx="12" cy="19" r="1.8" />
            </svg>
          </button>
        </div>
      </div>
    </div>

    <!-- Context Menu -->
    <div
      v-if="ctxOpen"
      class="ctx-menu"
      role="menu"
      :style="{ left: `${ctxX}px`, top: `${ctxY}px` }"
      @click.stop
    >
      <button @click="editProfile(ctxIndex)">{{ app.t('Edit') }}</button>
      <button @click="openExternal(ctxIndex)">{{ app.t('External Editor') }}</button>
      <button v-if="app.profiles.files[ctxIndex]?.url" @click="updateOne(ctxIndex); closeMenu()">{{ app.t('Update') }}</button>
      <button @click="showInFolder(ctxIndex)">{{ app.t('Show in Folder') }}</button>
      <button @click="diffWithActive(ctxIndex)">{{ app.t('Diff') }}</button>
      <button @click="closeMenu(); router.push('/home/proxy')">{{ app.t('Proxies') }}</button>
      <button @click="closeMenu(); router.push('/home/router')">{{ app.t('Rules') }}</button>
      <button @click="duplicate(ctxIndex)">{{ app.t('Duplicate') }}</button>
      <button v-if="app.profiles.files[ctxIndex]?.url" @click="openUrlModal(ctxIndex)">{{ app.t('QRCode') }}</button>
      <button v-if="app.profiles.files[ctxIndex]?.url" @click="copyUrl(ctxIndex)">{{ app.t('Copy URL') }}</button>
      <button v-if="app.profiles.files[ctxIndex]?.home" @click="openWebPage(ctxIndex)">{{ app.t('Open web page') }}</button>
      <button @click="openMeta(ctxIndex)">{{ app.t('Profile Settings') }}</button>
      <button @click="exportProfile(ctxIndex)">{{ app.t('Export') }}</button>
      <div class="ctx-sep" />
      <button class="danger" @click="remove(ctxIndex)">{{ app.t('Delete') }}</button>
    </div>

    <!-- Diff Modal -->
    <div v-if="diffOpen" class="cfw-modal-backdrop" @click.self="diffOpen = false">
      <div class="cfw-modal" style="width: min(680px, 94vw)">
        <h3>{{ app.t('Diff') }} · {{ diffTitle }}</h3>
        <div v-if="diffLines.length === 0" class="cfw-empty">{{ app.t('No differences') }}</div>
        <div v-else class="diff-box">
          <div v-for="(l, i) in diffLines" :key="i" class="diff-line" :class="l.type">
            <span>{{ l.type === 'add' ? '+' : l.type === 'del' ? '-' : ' ' }}</span>
            <span>{{ l.text }}</span>
          </div>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn primary" @click="diffOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

    <!-- QRCode & Share URL Modal -->
    <div v-if="urlModalOpen" class="cfw-modal-backdrop" @click.self="urlModalOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('QRCode') }} · {{ urlModalTitle }}</h3>
        <div v-if="urlQrDataUrl" class="qr-wrap">
          <img :src="urlQrDataUrl" alt="QR Code" class="qr-img" />
        </div>
        <textarea class="cfw-textarea" rows="3" readonly :value="urlModalText" />
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="urlModalOpen = false">{{ app.t('Close') }}</button>
          <button class="cfw-btn primary" @click="copyUrl(ctxIndex); urlModalOpen = false">{{ app.t('Copy URL') }}</button>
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
          <label>{{ app.t('Headers') }}</label>
          <textarea
            v-model="metaHeaders"
            class="cfw-textarea"
            rows="3"
            placeholder="User-Agent: clash.meta"
          />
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
          <label>{{ app.t('Target') }}</label>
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
#main-server-view {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
}

.remote-view {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 0 20px;
  min-height: 80px;
  border-bottom: 1px solid var(--bc);
  flex-wrap: wrap;
}

.input-container {
  position: relative;
  flex: 1 1 220px;
  min-width: 180px;
}

.input-container input {
  width: 100%;
  height: 38px;
  border: 1px solid var(--mi-outline);
  border-radius: 12px;
  padding: 0 38px 0 12px;
  background: var(--mi-surface-container);
  color: var(--fgc);
  font-size: 13.5px;
  outline: none;
}

.input-container input:focus {
  border-color: var(--mi-primary);
}

.input-action-btn {
  position: absolute;
  right: 4px;
  top: 4px;
  width: 30px;
  height: 30px;
  border: 0;
  background: transparent;
  color: var(--mi-muted);
  cursor: pointer;
  display: flex;
  align-items: center;
  justify-content: center;
  border-radius: 8px;
}

.input-action-btn:hover {
  background: var(--mi-field);
  color: var(--fgc);
}

.btns-container {
  display: flex;
  gap: 6px;
}

.btns-container .cfw-btn {
  height: 38px;
}

.drop-overlay {
  border: 2px dashed var(--mi-primary);
  border-radius: 16px;
  background: var(--mi-tertiary-container);
  color: var(--mi-primary);
  text-align: center;
  padding: 18px;
  margin: 12px 20px 0;
  font-weight: 600;
}

.list-view {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  grid-auto-rows: max-content;
  align-content: start;
  gap: 10px;
  padding: 10px 20px 20px 20px;
}

@media (max-width: 560px) {
  .list-view {
    grid-template-columns: minmax(0, 1fr);
  }
}

.list-item {
  position: relative;
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 8px;
  padding: 12px 10px 12px 15px;
  border: 1px solid var(--mi-outline);
  border-radius: 16px;
  background: var(--mi-surface-container);
  cursor: pointer;
  overflow: hidden;
  transition: border-color 0.12s ease, background 0.12s ease;
}

.list-item.item-cur {
  background: var(--mi-active);
  border-color: var(--mi-primary);
}

.list-item.item-cur::before {
  content: '';
  position: absolute;
  left: 0;
  top: 0;
  bottom: 0;
  width: 3.5px;
  background: var(--mi-primary);
}

.item-main {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 4px;
}

.item-name-top {
  display: flex;
  align-items: center;
  gap: 6px;
  min-width: 0;
}

.item-title {
  font-size: 15px;
  font-weight: 560;
  color: var(--fgc);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.item-name-bottom {
  font-size: 12px;
  color: var(--mi-muted);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.profile-detail {
  display: flex;
  justify-content: space-between;
  gap: 6px;
  font-size: 11.5px;
  color: var(--mi-muted);
  font-variant-numeric: tabular-nums;
  margin-top: 2px;
}

.detail-val {
  color: var(--fgc);
}

.profile-expired,
.profile-expired span {
  color: var(--mi-expired);
}

.profile-meter {
  height: 3.5px;
  border-radius: 999px;
  background: var(--mi-secondary);
  overflow: hidden;
}

.profile-meter > div {
  height: 100%;
  background: var(--mi-primary);
}

.item-side {
  display: flex;
  flex-direction: column;
  gap: 2px;
  flex: 0 0 auto;
}

.ctx-menu {
  position: fixed;
  z-index: 950;
  min-width: 176px;
  max-height: 70vh;
  overflow-y: auto;
  background: rgba(44, 44, 46, 0.96);
  color: #f5f5f7;
  border: 1px solid rgba(255, 255, 255, 0.14);
  border-radius: 12px;
  padding: 6px;
  box-shadow: 0 14px 36px rgba(0, 0, 0, 0.36);
  display: flex;
  flex-direction: column;
}

.ctx-menu button {
  border: 0;
  background: transparent;
  text-align: left;
  padding: 6px 10px;
  border-radius: 7px;
  font-size: 13px;
  color: #f5f5f7;
  cursor: pointer;
}

.ctx-menu button:hover {
  background: rgba(255, 255, 255, 0.14);
}

.ctx-menu button.danger {
  color: #ff6961;
}

.ctx-sep {
  height: 1px;
  background: rgba(255, 255, 255, 0.12);
  margin: 4px 6px;
}

.item-rel {
  opacity: 0.85;
}

.qr-wrap {
  display: flex;
  justify-content: center;
  margin-bottom: 12px;
}

.qr-img {
  width: 200px;
  height: 200px;
  border-radius: 12px;
  background: #fff;
  padding: 6px;
}

.diff-box {
  max-height: 55vh;
  overflow: auto;
  border: 1px solid var(--bc);
  border-radius: 10px;
  background: var(--bgc);
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11.5px;
  user-select: text;
}

.diff-line {
  display: flex;
  gap: 8px;
  padding: 1px 10px;
  white-space: pre-wrap;
  word-break: break-all;
}

.diff-line.add {
  background: rgba(34, 160, 107, 0.14);
  color: var(--mi-success);
}

.diff-line.del {
  background: rgba(229, 57, 53, 0.12);
  color: var(--mi-expired);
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
