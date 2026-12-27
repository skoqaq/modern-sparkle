<script setup lang="ts">
defineProps<{ checked: boolean; disabled?: boolean }>();
const emit = defineEmits<{ change: [value: boolean] }>();
</script>

<template>
  <button
    type="button"
    role="switch"
    class="cfw-switch"
    :class="{ 'is-checked': checked }"
    :aria-checked="checked"
    :disabled="disabled"
    @click="emit('change', !checked)"
  >
    <span class="cfw-switch-thumb" />
  </button>
</template>

<style scoped>
.cfw-switch {
  position: relative;
  width: 36px;
  height: 20px;
  border: 0;
  border-radius: 10px;
  background: var(--cfw-border);
  cursor: pointer;
  padding: 2px;
  transition: background 140ms ease;
}
.cfw-switch.is-checked {
  background: var(--cfw-accent);
}
.cfw-switch:disabled {
  opacity: 0.5;
  cursor: not-allowed;
}
.cfw-switch-thumb {
  display: block;
  width: 16px;
  height: 16px;
  border-radius: 50%;
  background: #fff;
  transform: translateX(0);
  transition: transform 140ms ease;
}
.cfw-switch.is-checked .cfw-switch-thumb {
  transform: translateX(16px);
}
</style>
