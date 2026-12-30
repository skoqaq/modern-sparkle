<script setup lang="ts">
defineProps<{ checked: boolean; disabled?: boolean }>();
const emit = defineEmits<{ (e: 'change', value: boolean): void }>();
</script>

<template>
  <button
    type="button"
    role="switch"
    :aria-checked="checked"
    :disabled="disabled"
    class="mi-switch"
    :class="{ on: checked }"
    @click="emit('change', !checked)"
  >
    <span class="mi-switch-thumb" />
  </button>
</template>

<style scoped>
.mi-switch {
  position: relative;
  width: 44px;
  height: 24px;
  border: 0;
  border-radius: 999px;
  background: var(--mi-secondary);
  cursor: pointer;
  padding: 0;
  transition: background 0.16s ease;
  flex: 0 0 44px;
}

.mi-switch.on {
  background: var(--mi-primary);
}

.mi-switch:disabled {
  opacity: 0.5;
  cursor: not-allowed;
}

.mi-switch-thumb {
  position: absolute;
  top: 3px;
  left: 3px;
  width: 18px;
  height: 18px;
  border-radius: 50%;
  background: #ffffff;
  box-shadow: 0 1px 3px rgba(0, 0, 0, 0.22);
  transition: transform 0.16s ease;
}

.mi-switch.on .mi-switch-thumb {
  transform: translateX(20px);
}
</style>
