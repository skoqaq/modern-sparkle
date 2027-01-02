<script setup lang="ts">
import { computed, nextTick, ref, watch } from 'vue';
import type { BackupExportOptions, BackupImportOptions } from '@shared/ipc';
import { useAppStore } from '../stores/app';

type ExportMode = 'plain' | 'passphrase' | 'recipient';
type ImportMode = 'plain' | 'passphrase' | 'identity';

const app = useAppStore();

const exportMode = ref<ExportMode>('plain');
const importMode = ref<ImportMode>('plain');
const passphrase = ref('');
const confirmPassphrase = ref('');
const recipient = ref('');
const identity = ref('');
const errorMsg = ref('');
const submitting = ref(false);
const modalRef = ref<HTMLElement | null>(null);

const isOpen = computed(() => app.backupDialog !== null);
const isExport = computed(() => app.backupDialog === 'export');

function clearSecrets() {
  passphrase.value = '';
  confirmPassphrase.value = '';
  recipient.value = '';
  identity.value = '';
  errorMsg.value = '';
}

function resetState() {
  clearSecrets();
  exportMode.value = 'plain';
  importMode.value = 'plain';
  submitting.value = false;
}

watch(
  () => app.backupDialog,
  async (mode) => {
    resetState();
    if (mode !== null) {
      await nextTick();
      modalRef.value?.querySelector<HTMLElement>('button.cfw-seg-btn.active')?.focus();
    }
  },
);

function setExportMode(mode: ExportMode) {
  if (exportMode.value === mode) return;
  exportMode.value = mode;
  clearSecrets();
}

function setImportMode(mode: ImportMode) {
  if (importMode.value === mode) return;
  importMode.value = mode;
  clearSecrets();
}

function close() {
  if (submitting.value) return;
  clearSecrets();
  app.backupDialog = null;
}

async function submitExport() {
  if (!window.cfw || submitting.value) return;
  errorMsg.value = '';

  let options: BackupExportOptions | undefined;
  if (exportMode.value === 'passphrase') {
    const pw = passphrase.value;
    if (!pw) {
      errorMsg.value = app.t('Passphrase is required.');
      return;
    }
    if (confirmPassphrase.value && confirmPassphrase.value !== pw) {
      errorMsg.value = app.t('Passphrases do not match.');
      return;
    }
    options = { passphrase: pw };
  } else if (exportMode.value === 'recipient') {
    const rec = recipient.value.trim();
    if (!rec) {
      errorMsg.value = app.t('Recipient is required.');
      return;
    }
    if (!rec.startsWith('age1')) {
      errorMsg.value = app.t('Recipient must start with age1pq1... or age1...');
      return;
    }
    options = { recipient: rec };
  }

  submitting.value = true;
  try {
    const res = await app.runTask(() => window.cfw!.backupExport(options));
    if (res) {
      app.notify(`${app.t('Backup saved')} · ${res.path}`);
      clearSecrets();
      app.backupDialog = null;
    }
  } finally {
    submitting.value = false;
  }
}

async function submitImport() {
  if (!window.cfw || submitting.value) return;
  errorMsg.value = '';

  let options: BackupImportOptions | undefined;
  if (importMode.value === 'passphrase') {
    const pw = passphrase.value;
    if (!pw) {
      errorMsg.value = app.t('Passphrase is required.');
      return;
    }
    options = { passphrase: pw };
  } else if (importMode.value === 'identity') {
    const id = identity.value.trim();
    if (!id) {
      errorMsg.value = app.t('Identity is required.');
      return;
    }
    if (!id.startsWith('AGE-SECRET-KEY-')) {
      errorMsg.value = app.t('Identity must start with AGE-SECRET-KEY-PQ-1... or AGE-SECRET-KEY-1...');
      return;
    }
    options = { identity: id };
  }

  submitting.value = true;
  app.working = true;
  try {
    const res = await window.cfw.backupImport(options);
    if (res) {
      await app.refreshState();
      app.notify(`${app.t('Backup restored')} (${res.profiles})`);
      clearSecrets();
      app.backupDialog = null;
    } else {
      clearSecrets();
      app.backupDialog = null;
    }
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    if (importMode.value === 'plain' && /encrypted/i.test(msg)) {
      importMode.value = 'passphrase';
      errorMsg.value = app.t('Backup is encrypted. Enter passphrase or identity, then select the .age file again.');
    } else {
      errorMsg.value = msg;
    }
  } finally {
    app.working = false;
    submitting.value = false;
  }
}

function onSubmit() {
  if (isExport.value) {
    void submitExport();
  } else {
    void submitImport();
  }
}
</script>

<template>
  <div v-if="isOpen" class="cfw-modal-backdrop" @click.self="close">
    <div
      ref="modalRef"
      class="cfw-modal backup-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="backup-modal-title"
    >
      <div class="backup-head">
        <h3 id="backup-modal-title">
          {{ isExport ? app.t('Export Backup') : app.t('Import Backup') }}
        </h3>
      </div>

      <form class="backup-body" autocomplete="off" @submit.prevent="onSubmit">
        <p v-if="!isExport" class="backup-hint">
          {{ app.t('Restore replaces the current settings, subscription catalog and profile files with the backup contents. Continue?') }}
        </p>

        <div class="backup-field">
          <span class="backup-label">
            {{ isExport ? app.t('Encryption') : app.t('Decryption') }}
          </span>
          <div v-if="isExport" class="cfw-segmented" role="group" :aria-label="app.t('Encryption')">
            <button
              type="button"
              class="cfw-seg-btn"
              :class="{ active: exportMode === 'plain' }"
              :disabled="submitting"
              @click="setExportMode('plain')"
            >
              {{ app.t('Plain (.zip)') }}
            </button>
            <button
              type="button"
              class="cfw-seg-btn"
              :class="{ active: exportMode === 'passphrase' }"
              :disabled="submitting"
              @click="setExportMode('passphrase')"
            >
              {{ app.t('Passphrase') }}
            </button>
            <button
              type="button"
              class="cfw-seg-btn"
              :class="{ active: exportMode === 'recipient' }"
              :disabled="submitting"
              @click="setExportMode('recipient')"
            >
              {{ app.t('Recipient (age)') }}
            </button>
          </div>
          <div v-else class="cfw-segmented" role="group" :aria-label="app.t('Decryption')">
            <button
              type="button"
              class="cfw-seg-btn"
              :class="{ active: importMode === 'plain' }"
              :disabled="submitting"
              @click="setImportMode('plain')"
            >
              {{ app.t('Plain (.zip)') }}
            </button>
            <button
              type="button"
              class="cfw-seg-btn"
              :class="{ active: importMode === 'passphrase' }"
              :disabled="submitting"
              @click="setImportMode('passphrase')"
            >
              {{ app.t('Passphrase') }}
            </button>
            <button
              type="button"
              class="cfw-seg-btn"
              :class="{ active: importMode === 'identity' }"
              :disabled="submitting"
              @click="setImportMode('identity')"
            >
              {{ app.t('Identity (age)') }}
            </button>
          </div>
        </div>

        <!-- Export: Passphrase -->
        <template v-if="isExport && exportMode === 'passphrase'">
          <label class="backup-field">
            <span class="backup-label">{{ app.t('Passphrase (scrypt)') }}</span>
            <input
              v-model="passphrase"
              type="password"
              class="cfw-input backup-input"
              autocomplete="new-password"
              spellcheck="false"
              :disabled="submitting"
              :placeholder="app.t('Enter backup passphrase')"
            />
          </label>
          <label class="backup-field">
            <span class="backup-label">{{ app.t('Confirm passphrase (optional)') }}</span>
            <input
              v-model="confirmPassphrase"
              type="password"
              class="cfw-input backup-input"
              autocomplete="new-password"
              spellcheck="false"
              :disabled="submitting"
              :placeholder="app.t('Re-enter passphrase to confirm')"
            />
          </label>
        </template>

        <!-- Export: Recipient -->
        <template v-if="isExport && exportMode === 'recipient'">
          <label class="backup-field">
            <span class="backup-label">{{ app.t('Post-Quantum / age recipient') }}</span>
            <input
              v-model="recipient"
              type="text"
              class="cfw-input backup-input backup-mono"
              autocomplete="off"
              spellcheck="false"
              :disabled="submitting"
              placeholder="age1pq1... / age1..."
            />
          </label>
        </template>

        <!-- Import: Passphrase -->
        <template v-if="!isExport && importMode === 'passphrase'">
          <label class="backup-field">
            <span class="backup-label">{{ app.t('Passphrase (scrypt)') }}</span>
            <input
              v-model="passphrase"
              type="password"
              class="cfw-input backup-input"
              autocomplete="off"
              spellcheck="false"
              :disabled="submitting"
              :placeholder="app.t('Enter backup passphrase')"
            />
          </label>
        </template>

        <!-- Import: Identity -->
        <template v-if="!isExport && importMode === 'identity'">
          <label class="backup-field">
            <span class="backup-label">{{ app.t('Secret identity') }}</span>
            <input
              v-model="identity"
              type="password"
              class="cfw-input backup-input backup-mono"
              autocomplete="off"
              spellcheck="false"
              :disabled="submitting"
              placeholder="AGE-SECRET-KEY-PQ-1... / AGE-SECRET-KEY-1..."
            />
          </label>
        </template>

        <p v-if="errorMsg" class="backup-error" role="alert">{{ errorMsg }}</p>

        <div class="backup-foot">
          <button
            type="button"
            class="cfw-btn"
            :disabled="submitting"
            @click="close"
          >
            {{ app.t('Cancel') }}
          </button>
          <button
            type="submit"
            class="cfw-btn primary"
            :disabled="submitting"
          >
            {{
              submitting
                ? app.t('Working…')
                : isExport
                  ? app.t('Export Backup')
                  : app.t('Select File & Restore')
            }}
          </button>
        </div>
      </form>
    </div>
  </div>
</template>

<style scoped>
.backup-modal {
  width: min(460px, 94vw);
  padding: 18px 20px;
}

.backup-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  margin-bottom: 12px;
}

.backup-head h3 {
  margin: 0;
  font-size: 16px;
  font-weight: 600;
}

.backup-body {
  display: flex;
  flex-direction: column;
  gap: 12px;
}

.backup-hint {
  margin: 0;
  font-size: 12.5px;
  line-height: 1.45;
  color: var(--mi-muted);
}

.backup-field {
  display: flex;
  flex-direction: column;
  gap: 6px;
}

.backup-label {
  font-size: 12.5px;
  font-weight: 500;
  color: var(--fgc);
}

.backup-field .cfw-segmented {
  display: flex;
  width: 100%;
  box-sizing: border-box;
}

.backup-field .cfw-seg-btn {
  flex: 1 1 0;
  min-width: 0;
  padding-left: 8px;
  padding-right: 8px;
  text-align: center;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.backup-input {
  width: 100%;
}

.backup-mono {
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
}

.backup-error {
  margin: 0;
  padding: 8px 12px;
  border-radius: 10px;
  background: var(--mi-error-container);
  border: 1px solid var(--mi-error);
  color: var(--mi-expired);
  font-size: 12px;
  line-height: 1.4;
}

.backup-foot {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
  margin-top: 4px;
}
</style>
