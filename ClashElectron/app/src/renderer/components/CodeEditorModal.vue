<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, watch } from 'vue';
import { EditorState } from '@codemirror/state';
import { EditorView, lineNumbers, keymap } from '@codemirror/view';
import { defaultKeymap, history, historyKeymap } from '@codemirror/commands';
import { css } from '@codemirror/lang-css';
import { javascript } from '@codemirror/lang-javascript';
import { yaml } from '@codemirror/lang-yaml';
import { useAppStore } from '../stores/app';

const props = defineProps<{
  open: boolean;
  title: string;
  modelValue: string;
  language?: 'yaml' | 'js' | 'javascript' | 'css';
  lang?: 'yaml' | 'js' | 'javascript' | 'css';
}>();

const emit = defineEmits<{
  'update:open': [value: boolean];
  close: [];
  save: [value: string];
}>();

const app = useAppStore();
const hostRef = ref<HTMLElement | null>(null);
let view: EditorView | null = null;

function resolveFontSize(): number {
  const n = Number(app.settings.editorFontSize);
  if (Number.isFinite(n) && n >= 10 && n <= 32) return n;
  return 13;
}

function closeModal() {
  emit('update:open', false);
  emit('close');
}

function mountEditor() {
  if (!hostRef.value) return;
  view?.destroy();
  const mode = props.lang ?? props.language ?? 'yaml';
  const langExt =
    mode === 'javascript' || mode === 'js'
      ? javascript()
      : mode === 'css'
        ? css()
        : yaml();
  const fontSize = `${resolveFontSize()}px`;
  const state = EditorState.create({
    doc: props.modelValue,
    extensions: [
      lineNumbers(),
      history(),
      keymap.of([
        ...defaultKeymap,
        ...historyKeymap,
        {
          key: 'Mod-s',
          run: () => {
            handleSave();
            return true;
          },
        },
        {
          key: 'Escape',
          run: () => {
            closeModal();
            return true;
          },
        },
      ]),
      langExt,
      EditorView.theme({
        '&': {
          height: '100%',
          fontSize,
          backgroundColor: 'var(--mi-surface-container)',
          color: 'var(--fgc)',
        },
        '.cm-content': {
          caretColor: 'var(--fgc)',
        },
        '.cm-scroller': {
          fontFamily: 'Consolas, "Cascadia Mono", ui-monospace, monospace',
          overflow: 'auto',
        },
        '.cm-gutters': {
          backgroundColor: 'var(--mbgc)',
          borderRight: '1px solid var(--bc)',
          color: 'var(--mi-muted)',
        },
      }),
    ],
  });
  view = new EditorView({ state, parent: hostRef.value });
}

watch(
  () => [props.open, props.modelValue, app.settings.editorFontSize],
  ([isOpen]) => {
    if (isOpen) {
      requestAnimationFrame(mountEditor);
    } else {
      view?.destroy();
      view = null;
    }
  },
);

onMounted(() => {
  if (props.open) mountEditor();
});

onBeforeUnmount(() => {
  view?.destroy();
  view = null;
});

function handleSave() {
  const value = view ? view.state.doc.toString() : props.modelValue;
  // The parent closes the modal only after the save succeeds.
  emit('save', value);
}
</script>

<template>
  <div v-if="open" class="cfw-modal-backdrop" @click.self="closeModal">
    <div class="cfw-modal">
      <div class="cfw-modal-header">
        <strong>{{ title }}</strong>
        <button class="cfw-btn sm" @click="closeModal">{{ app.t('Cancel') }}</button>
      </div>
      <div ref="hostRef" class="cfw-modal-editor" />
      <div class="cfw-modal-footer">
        <button class="cfw-btn" @click="closeModal">{{ app.t('Cancel') }}</button>
        <button class="cfw-btn primary" @click="handleSave">{{ app.t('Save') }}</button>
      </div>
    </div>
  </div>
</template>

<style scoped>
.cfw-modal-backdrop {
  position: fixed;
  inset: 0;
  background: rgba(0, 0, 0, 0.45);
  display: flex;
  align-items: center;
  justify-content: center;
  z-index: 1000;
}
.cfw-modal {
  width: min(760px, 92vw);
  height: min(520px, 86vh);
  background: var(--mi-surface-container);
  color: var(--fgc);
  border: 1px solid var(--bc);
  border-radius: 18px;
  display: flex;
  flex-direction: column;
  overflow: hidden;
  padding: 0;
}
.cfw-modal-header,
.cfw-modal-footer {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 10px 14px;
  border-bottom: 1px solid var(--bc);
}
.cfw-modal-footer {
  justify-content: flex-end;
  gap: 8px;
  border-bottom: 0;
  border-top: 1px solid var(--bc);
}
.cfw-modal-editor {
  flex: 1;
  min-height: 0;
}
</style>
