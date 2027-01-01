<script setup lang="ts">
defineProps<{ checked: boolean; disabled?: boolean; label?: string }>();
const emit = defineEmits<{ (e: 'change', value: boolean): void }>();
</script>

<template>
  <button
    type="button"
    role="switch"
    :aria-checked="checked"
    :aria-label="label"
    :disabled="disabled"
    class="mi-switch"
    :class="{ on: checked }"
    @click="emit('change', !checked)"
  >
    <span class="mi-switch-thumb">
      <span class="mi-switch-glyph" aria-hidden="true">{{ checked ? '✓' : '×' }}</span>
    </span>
  </button>
</template>

<style scoped>
.mi-switch {
  position: relative;
  width: 40px;
  height: 22px;
  border: 0;
  border-radius: 999px;
  background: var(--mi-secondary);
  cursor: pointer;
  padding: 0;
  transition: background 0.16s ease;
  flex: 0 0 40px;
}

.mi-switch.on {
  background: var(--mi-primary);
}

.mi-switch:focus-visible {
  outline: 2px solid var(--mi-primary);
  outline-offset: 2px;
}

.mi-switch:disabled {
  opacity: 0.5;
  cursor: not-allowed;
}

.mi-switch-thumb {
  position: absolute;
  top: 3px;
  left: 3px;
  width: 16px;
  height: 16px;
  border-radius: 50%;
  background: var(--mi-error-btn);
  color: #ffffff;
  display: flex;
  align-items: center;
  justify-content: center;
  box-shadow: 0 1px 3px rgba(0, 0, 0, 0.22);
  transition: transform 0.16s ease, background 0.16s ease;
}

.mi-switch-glyph {
  font-size: 10px;
  font-weight: 700;
  line-height: 1;
  user-select: none;
}

.mi-switch.on .mi-switch-thumb {
  background: var(--mi-success);
  transform: translateX(18px);
}
</style>
