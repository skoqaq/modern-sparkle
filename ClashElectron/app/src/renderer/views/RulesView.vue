<script setup lang="ts">
import { computed, onMounted, ref } from 'vue';
import { useRouter } from 'vue-router';
import type { MihomoRule, MihomoRuleProvider } from '@shared/types';
import { useAppStore } from '../stores/app';

const app = useAppStore();
const router = useRouter();
const rules = ref<MihomoRule[]>([]);
const providers = ref<MihomoRuleProvider[]>([]);
const query = ref('');
const limit = ref(200);

async function refresh() {
  if (!window.cfw) return;
  try {
    const [rRes, pRes] = await Promise.all([
      window.cfw.mihomoRequest<{ rules?: MihomoRule[] }>('GET', '/rules'),
      window.cfw
        .mihomoRequest<{ providers?: Record<string, MihomoRuleProvider> }>('GET', '/providers/rules')
        .catch(() => ({ providers: {} as Record<string, MihomoRuleProvider> })),
    ]);
    rules.value = rRes?.rules ?? [];
    providers.value = Object.entries(pRes?.providers ?? {}).map(([name, val]) => ({
      ...val,
      name,
    }));
  } catch {
    rules.value = [];
    providers.value = [];
  }
}

async function updateProvider(name: string) {
  await app.runTask(async () => {
    await window.cfw?.mihomoRequest('PUT', `/providers/rules/${encodeURIComponent(name)}`);
    await refresh();
  });
}

async function updateAllProviders() {
  for (const p of providers.value) {
    await updateProvider(p.name);
  }
}

const filtered = computed(() => {
  const q = query.value.trim().toLowerCase();
  if (!q) return rules.value;
  return rules.value.filter(
    (r) =>
      r.payload.toLowerCase().includes(q) ||
      r.proxy.toLowerCase().includes(q) ||
      r.type.toLowerCase().includes(q),
  );
});

const visibleRules = computed(() => filtered.value.slice(0, limit.value));

onMounted(() => {
  void refresh();
});
</script>

<template>
  <div class="rules-page">
    <div class="rules-head">
      <button class="cfw-btn sm" @click="router.push('/home/server')">← {{ app.t('Back') }}</button>
      <div class="rules-title">
        {{ app.t('Rules') }}
        <span class="rules-count">({{ visibleRules.length }} / {{ filtered.length }})</span>
      </div>
      <input
        v-model="query"
        class="cfw-input rules-search"
        :placeholder="app.t('Search')"
        @input="limit = 200"
      />
      <button class="cfw-btn sm" @click="refresh">{{ app.t('Refresh') }}</button>
    </div>

    <div class="rules-scroll">
      <template v-if="providers.length > 0">
        <div class="cfw-toolbar" style="justify-content: space-between; margin-bottom: 6px">
          <span class="cfw-section-title" style="margin: 0">{{ app.t('Rule Providers') }}</span>
          <button class="cfw-btn sm" @click="updateAllProviders">{{ app.t('Update All') }}</button>
        </div>
        <section class="cfw-card">
          <div v-for="p in providers" :key="p.name" class="cfw-row">
            <div class="cfw-row-label">
              <span class="cfw-row-title">
                {{ p.name }}
                <span v-if="p.behavior" class="cfw-badge" style="margin-left: 6px">{{ p.behavior }}</span>
              </span>
              <span class="cfw-row-sub">{{ p.ruleCount ?? 0 }} {{ app.t('rules') }}</span>
            </div>
            <button class="cfw-btn sm" @click="updateProvider(p.name)">{{ app.t('Update') }}</button>
          </div>
        </section>
      </template>

      <section class="cfw-card">
        <div v-if="filtered.length === 0" class="cfw-empty">{{ app.t('No rules') }}</div>
        <div v-for="(r, i) in visibleRules" :key="i" class="cfw-row" style="min-height: 40px">
          <div style="display: flex; align-items: center; gap: 8px; min-width: 0; flex: 1">
            <span class="cfw-badge">{{ r.type }}</span>
            <span style="overflow: hidden; text-overflow: ellipsis; white-space: nowrap; user-select: text">
              {{ r.payload || '-' }}
            </span>
          </div>
          <span class="cfw-badge primary">{{ r.proxy }}</span>
        </div>
        <div v-if="visibleRules.length < filtered.length" class="cfw-row" style="justify-content: center; gap: 10px">
          <button class="cfw-btn sm primary" @click="limit += 500">
            {{ app.t('Load More') }} (+500)
          </button>
          <button class="cfw-btn sm" @click="limit = filtered.length">
            {{ app.t('Show All') }} ({{ filtered.length }})
          </button>
        </div>
      </section>
    </div>
  </div>
</template>

<style scoped>
.rules-page {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
}

.rules-head {
  display: flex;
  align-items: center;
  gap: 10px;
  height: 80px;
  flex: 0 0 80px;
  padding: 0 20px;
  border-bottom: 1px solid var(--bc);
}

.rules-title {
  font-size: 18px;
  font-weight: 560;
  color: var(--fgc);
  white-space: nowrap;
}

.rules-count {
  font-size: 13px;
  color: var(--mi-muted);
}

.rules-search {
  flex: 1 1 180px;
  height: 36px;
}

.rules-scroll {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  padding: 10px 20px 16px;
}
</style>
