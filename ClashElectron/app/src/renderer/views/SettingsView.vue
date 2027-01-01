<script setup lang="ts">
import { defineAsyncComponent, onMounted, ref } from 'vue';
import CfwSwitch from '../components/CfwSwitch.vue';
const CodeEditorModal = defineAsyncComponent(() => import('../components/CodeEditorModal.vue'));
import type { ProxyType, ThemeMode } from '@shared/types';
import { useAppStore } from '../stores/app';

const app = useAppStore();

const sections = [
  { id: 'security', letter: 'S', label: 'Security' },
  { id: 'general', letter: 'G', label: 'General' },
  { id: 'appearance', letter: 'A', label: 'Appearance' },
  { id: 'sysproxy', letter: 'S', label: 'System Proxy' },
  { id: 'mixin', letter: 'M', label: 'Mixin' },
  { id: 'proxies', letter: 'P', label: 'Proxies' },
  { id: 'connections', letter: 'C', label: 'Connections' },
  { id: 'providers', letter: 'P', label: 'Providers' },
  { id: 'outbound', letter: 'O', label: 'Outbound' },
  { id: 'child', letter: 'C', label: 'Child Processes' },
  { id: 'profiles', letter: 'P', label: 'Profiles' },
  { id: 'logs', letter: 'L', label: 'Logs' },
  { id: 'actions', letter: 'A', label: 'Actions' },
  { id: 'shortcuts', letter: 'S', label: 'Shortcuts' },
  { id: 'editor', letter: 'C', label: 'CFW Editor' },
  { id: 'cache', letter: 'C', label: 'Cache' },
];

const editorOpen = ref(false);
const editorTitle = ref('');
const editorLang = ref<'yaml' | 'js' | 'css'>('yaml');
const editorKey = ref('');
const editorDraft = ref('');

const fontDraft = ref('');
const runTimeFormat = ref('hh : mm : ss');
const proxyItemWidth = ref('220');
const miniListWidth = ref('150');
const testUrlDraft = ref('https://www.gstatic.com/generate_204');
const testTimeoutDraft = ref('5000');
const ifaceName = ref('');
const logPreload = ref('100');
const editorFontSize = ref('13');

const ctrlHost = ref('127.0.0.1');
const ctrlPort = ref('9090');
const ctrlSecret = ref('');

const hk = ref({
  toggleProxy: '',
  toggleTun: '',
  toggleMixin: '',
  modeGlobal: '',
  modeRule: '',
  modeDirect: '',
  modeScript: '',
  toggleWindow: '',
  runTrayScript: '',
});

function syncDrafts() {
  const s = app.settings;
  fontDraft.value = typeof s.customFont === 'string' ? s.customFont : '';
  runTimeFormat.value = typeof s.runTimeFormat === 'string' ? s.runTimeFormat : 'hh : mm : ss';
  proxyItemWidth.value = String(s.proxyItemWidth ?? 220);
  miniListWidth.value = String(s.miniListWidth ?? 150);
  testUrlDraft.value =
    typeof s.latencyTestUrl === 'string'
      ? s.latencyTestUrl
      : 'https://www.gstatic.com/generate_204';
  testTimeoutDraft.value = String(s.latencyTestTimeout ?? 5000);
  ifaceName.value = typeof s.interfaceName === 'string' ? s.interfaceName : '';
  logPreload.value = String(s.logPreloadLines ?? 100);
  editorFontSize.value = String(s.editorFontSize ?? 13);
  ctrlHost.value = app.controller.host || '127.0.0.1';
  ctrlPort.value = String(app.controller.port || 9090);
  ctrlSecret.value = app.controller.secret || '';
  const savedHk = (s.hotkeys as Record<string, string> | undefined) ?? {};
  hk.value = {
    toggleProxy: savedHk.toggleProxy ?? '',
    toggleTun: savedHk.toggleTun ?? '',
    toggleMixin: savedHk.toggleMixin ?? '',
    modeGlobal: savedHk.modeGlobal ?? '',
    modeRule: savedHk.modeRule ?? '',
    modeDirect: savedHk.modeDirect ?? '',
    modeScript: savedHk.modeScript ?? '',
    toggleWindow: savedHk.toggleWindow ?? '',
    runTrayScript: savedHk.runTrayScript ?? '',
  };
}

function openCode(key: string, title: string, lang: 'yaml' | 'js' | 'css') {
  editorKey.value = key;
  editorTitle.value = title;
  editorLang.value = lang;
  const raw = app.settings[key];
  editorDraft.value = typeof raw === 'string' ? raw : '';
  editorOpen.value = true;
}

async function saveCode(text: string) {
  try {
    await app.patchSettings({ [editorKey.value]: text });
    editorOpen.value = false;
    app.notify(app.t('Save'));
  } catch (err) {
    app.notify(err instanceof Error ? err.message : String(err), true);
  }
}

function jumpSection(id: string) {
  const el = document.getElementById(`sec-${id}`);
  el?.scrollIntoView({ behavior: 'smooth', block: 'start' });
}

function makeUuidV4(): string {
  if (typeof crypto.randomUUID === 'function') return crypto.randomUUID();
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

async function generateSecret() {
  if (
    !window.confirm(
      app.t('Do you want to set a new uuidv4 secret in Home Directory/config.yaml and restart the APP?'),
    )
  ) {
    return;
  }
  const secret = makeUuidV4();
  ctrlSecret.value = secret;
  if (!window.cfw) return;
  const info = await app.runTask(
    () =>
      window.cfw!.controllerUpdate({
        host: ctrlHost.value.trim() || '127.0.0.1',
        port: Number(ctrlPort.value) || 9090,
        secret,
      }),
    app.t('Save'),
  );
  if (info) {
    app.controller = info;
    app.connectTraffic();
  }
}

async function resetAllSettings() {
  if (!window.cfw) return;
  if (!window.confirm(app.t('Are you sure to reset all settings?'))) return;
  app.settings = await window.cfw.settingsReset();
  app.applyThemeClasses();
  app.applyCustomCss();
  app.applyCustomFont();
  syncDrafts();
  app.notify(app.t('Reset All Settings'));
}

async function quitApp(force: boolean) {
  if (!force && !window.confirm(app.t('Are you sure to quit?'))) return;
  await window.cfw?.appQuit(force);
}

async function saveHotkeys() {
  await app.patchSettings({ hotkeys: { ...hk.value } });
  app.notify(app.t('Save'));
}

async function savePatch(patch: Record<string, unknown>) {
  await app.patchSettings(patch);
  app.notify(app.t('Save'));
}

async function clearFakeIp() {
  await app.runTask(() => window.cfw!.coreFlushFakeIp(), app.t('FakeIP flushed'));
}

async function clearDns() {
  await app.runTask(() => window.cfw!.coreFlushDns(), app.t('DNS flushed'));
}

onMounted(syncDrafts);
</script>

<template>
  <div class="settings-page">
    <div class="settings-head">
      <div class="settings-title">{{ app.t('Settings') }}</div>
      <div class="settings-head-btns">
        <button class="cfw-btn sm danger" @click="resetAllSettings">{{ app.t('Reset All Settings') }}</button>
        <button class="cfw-btn sm danger" @click="quitApp(true)">{{ app.t('Force Quit') }}</button>
        <button class="cfw-btn sm danger" @click="quitApp(false)">{{ app.t('Quit') }}</button>
      </div>
    </div>

    <div class="settings-body">
      <div class="settings-scroll">
        <!-- 1. Security -->
        <div id="sec-security" class="sec-title">{{ app.t('Security') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Core Secret') }}</span>
            <div class="cfw-row-right">
              <code v-if="ctrlSecret" class="cfw-row-sub">{{ ctrlSecret.slice(0, 8) }}…</code>
              <button class="cfw-link" @click="generateSecret">{{ app.t('Generate') }} ▸</button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Allow Unsafe URLs') }}</span>
            <button class="cfw-link" @click="openCode('unsafeUrls', app.t('Allow Unsafe URLs'), 'yaml')">{{ app.t('Edit') }} ▸</button>
          </div>
        </section>

        <!-- 2. General -->
        <div id="sec-general" class="sec-title">{{ app.t('General') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Settings Editor') }}</span>
            <div class="cfw-segmented">
              <button
                v-for="ed in ['CFW', 'VS Code', 'Custom']"
                :key="ed"
                class="cfw-seg-btn"
                :class="{ active: (app.settings.settingsEditor || 'CFW') === ed }"
                @click="savePatch({ settingsEditor: ed })"
              >
                {{ ed === 'Custom' ? app.t('Custom') : ed }}
              </button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Notifications') }}</span>
            <CfwSwitch :checked="app.settings.notifications !== false" @change="(v) => savePatch({ notifications: v })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Silent Start') }}</span>
            <CfwSwitch :checked="app.snapshot.silentStart" @change="(v) => app.setSetting('silentStart', v)" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Random Controller Port') }}</span>
            <CfwSwitch :checked="Boolean(app.settings.randomControllerPort)" @change="(v) => savePatch({ randomControllerPort: v })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Random Mixed Port') }}</span>
            <CfwSwitch :checked="app.snapshot.randomPort" @change="(v) => app.setSetting('randomPort', v)" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Lightweight Mode') }}</span>
            <CfwSwitch :checked="app.snapshot.lightweightMode" @change="(v) => app.setSetting('lightweightMode', v)" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Close to Tray') }}</span>
            <CfwSwitch :checked="app.snapshot.closeToTray" @change="(v) => app.setSetting('closeToTray', v)" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Run Time Format') }}</span>
            <input v-model="runTimeFormat" class="cfw-input" style="width: 150px; text-align: center" @blur="savePatch({ runTimeFormat })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('GUI Log Folder') }}</span>
            <button class="cfw-link" @click="app.openPath('logs')">{{ app.t('Open') }} ▸</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('GUI Data Folder') }}</span>
            <button class="cfw-link" @click="app.openPath('home')">{{ app.t('Open') }} ▸</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Show New Version Icon') }}</span>
            <CfwSwitch :checked="app.settings.showNewVersionIcon !== false" @change="(v) => savePatch({ showNewVersionIcon: v })" />
          </div>
        </section>

        <!-- 3. Appearance -->
        <div id="sec-appearance" class="sec-title">{{ app.t('Appearance') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Theme') }}</span>
            <div class="cfw-segmented">
              <button
                v-for="mode in (['light', 'dark', 'red'] as ThemeMode[])"
                :key="mode"
                class="cfw-seg-btn"
                :class="{ active: app.snapshot.themeMode === mode }"
                @click="app.setThemeMode(mode)"
              >
                {{ app.t(mode === 'light' ? 'Light' : mode === 'dark' ? 'Dark' : 'Holiday') }}
              </button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Follow System Theme') }}</span>
            <CfwSwitch :checked="app.snapshot.themeMode === 'system'" @change="(v) => app.setThemeMode(v ? 'system' : 'light')" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.snapshot.locale === 'zh-CN' ? '配色方案' : 'Color Scheme' }}</span>
            <div class="cfw-segmented">
              <button
                v-for="scheme in (['Classic', 'MIUIX'] as const)"
                :key="scheme"
                class="cfw-seg-btn"
                :class="{ active: app.activePalette === scheme }"
                @click="savePatch({ colorScheme: scheme })"
              >
                {{ scheme }}
              </button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Font Family') }}</span>
            <div class="cfw-row-right">
              <input v-model="fontDraft" class="cfw-input" placeholder="CFW MiSans" style="width: 170px" />
              <button class="cfw-btn sm primary" @click="savePatch({ customFont: fontDraft.trim() })">{{ app.t('Save') }}</button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Use System Emoji') }}</span>
            <CfwSwitch :checked="Boolean(app.settings.useSystemEmoji)" @change="(v) => savePatch({ useSystemEmoji: v })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Use Mode Icons') }}</span>
            <CfwSwitch :checked="Boolean(app.settings.useModeIcons)" @change="(v) => savePatch({ useModeIcons: v })" />
          </div>
          <div v-if="!app.settings.useModeIcons" class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Default Tray Icon') }}</span>
            <input
              class="cfw-input"
              style="width: 220px"
              :value="String(app.settings.iconDefault ?? '')"
              :placeholder="'.ico'"
              @change="(e) => savePatch({ iconDefault: (e.target as HTMLInputElement).value.trim() })"
            />
          </div>
          <div v-if="!app.settings.useModeIcons" class="cfw-row">
            <span class="cfw-row-title">{{ app.t('System Proxy Tray Icon') }}</span>
            <input
              class="cfw-input"
              style="width: 220px"
              :value="String(app.settings.iconSystemProxy ?? '')"
              :placeholder="'.ico'"
              @change="(e) => savePatch({ iconSystemProxy: (e.target as HTMLInputElement).value.trim() })"
            />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Hide Tray Icon') }}</span>
            <CfwSwitch :checked="Boolean(app.settings.hideTrayIcon)" @change="(v) => savePatch({ hideTrayIcon: v })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Tray Proxy Groups Style') }}</span>
            <div class="cfw-segmented">
              <button
                v-for="st in (['flat', 'submenu', 'hide'] as const)"
                :key="st"
                class="cfw-seg-btn"
                :class="{ active: (app.settings.trayProxyGroupsStyle || 'flat') === st }"
                @click="savePatch({ trayProxyGroupsStyle: st })"
              >
                {{ app.t(st === 'flat' ? 'Flat' : st === 'submenu' ? 'Submenu' : 'Hide') }}
              </button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Custom CSS') }}</span>
            <button class="cfw-link" @click="openCode('customCSS', app.t('Custom CSS'), 'css')">{{ app.t('Edit') }} ▸</button>
          </div>
        </section>

        <!-- 4. System Proxy -->
        <div id="sec-sysproxy" class="sec-title">{{ app.t('System Proxy') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Proxy Type') }}</span>
            <div class="cfw-segmented">
              <button
                v-for="pt in (['http', 'pac'] as ProxyType[])"
                :key="pt"
                class="cfw-seg-btn"
                :class="{ active: app.snapshot.proxyType === pt }"
                @click="app.setSetting('proxyType', pt)"
              >
                {{ pt.toUpperCase() }}
              </button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Bypass Domain/IPNet') }}</span>
            <button class="cfw-link" @click="openCode('bypass', app.t('Bypass Domain/IPNet'), 'yaml')">{{ app.t('Edit') }} ▸</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('PAC Script') }}</span>
            <button class="cfw-link" @click="openCode('pacScript', app.t('PAC Script'), 'js')">{{ app.t('Edit') }} ▸</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Specify Protocol') }}</span>
            <CfwSwitch :checked="Boolean(app.settings.specifyProtocol)" @change="(v) => savePatch({ specifyProtocol: v })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Static Host') }}</span>
            <button class="cfw-link" @click="openCode('staticHost', app.t('Static Host'), 'yaml')">{{ app.t('Edit') }} ▸</button>
          </div>
        </section>

        <!-- 5. Mixin -->
        <div id="sec-mixin" class="sec-title">{{ app.t('Mixin') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Type') }}</span>
            <div class="cfw-segmented">
              <button
                v-for="t in ['yaml', 'js']"
                :key="t"
                class="cfw-seg-btn"
                :class="{ active: (app.settings.mixinType || 'yaml') === t }"
                @click="savePatch({ mixinType: t })"
              >
                {{ t.toUpperCase() }}
              </button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">YAML</span>
            <button class="cfw-link" @click="openCode('mixin', 'Mixin YAML', 'yaml')">{{ app.t('Edit') }} ▸</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">JavaScript</span>
            <button class="cfw-link" @click="openCode('mixinJs', 'Mixin JavaScript', 'js')">{{ app.t('Edit') }} ▸</button>
          </div>
        </section>

        <!-- 6. Proxies -->
        <div id="sec-proxies" class="sec-title">{{ app.t('Proxies') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Proxy Item Width') }}</span>
            <input v-model="proxyItemWidth" class="cfw-input" style="width: 90px; text-align: right" @blur="savePatch({ proxyItemWidth: Number(proxyItemWidth) || 220 })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Mini List Width') }}</span>
            <input v-model="miniListWidth" class="cfw-input" placeholder="150 (0=hide)" style="width: 110px; text-align: right" @blur="savePatch({ miniListWidth: Number.isFinite(Number(miniListWidth)) ? Number(miniListWidth) : 150 })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Order By') }}</span>
            <div class="cfw-segmented">
              <button
                v-for="ob in ['default', 'latency', 'name']"
                :key="ob"
                class="cfw-seg-btn"
                :class="{ active: (app.settings.proxyOrderBy || 'default') === ob }"
                @click="savePatch({ proxyOrderBy: ob })"
              >
                {{ app.t(ob === 'default' ? 'Default' : ob === 'latency' ? 'Latency' : 'Name') }}
              </button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Delay Type') }}</span>
            <div class="cfw-segmented">
              <button
                v-for="dt in ['urltest', 'tcping']"
                :key="dt"
                class="cfw-seg-btn"
                :class="{ active: (app.settings.delayType || 'urltest') === dt }"
                @click="savePatch({ delayType: dt })"
              >
                {{ app.t(dt) }}
              </button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Latency Test URL') }}</span>
            <input v-model="testUrlDraft" class="cfw-input" style="width: 250px" @blur="savePatch({ latencyTestUrl: testUrlDraft.trim() })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Latency Timeout (ms)') }}</span>
            <input v-model="testTimeoutDraft" class="cfw-input" style="width: 90px; text-align: right" @blur="savePatch({ latencyTestTimeout: Number(testTimeoutDraft) || 5000 })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Show Filter') }}</span>
            <CfwSwitch :checked="Boolean(app.settings.showProxyFilter)" @change="(v) => savePatch({ showProxyFilter: v })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Hide Unselectable Group') }}</span>
            <CfwSwitch :checked="Boolean(app.settings.hideUnselectableGroup)" @change="(v) => savePatch({ hideUnselectableGroup: v })" />
          </div>
        </section>

        <!-- 7. Connections -->
        <div id="sec-connections" class="sec-title">{{ app.t('Connections') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Break When Proxy Change') }}</span>
            <div class="cfw-segmented">
              <button
                v-for="bm in ['none', 'chain', 'all']"
                :key="bm"
                class="cfw-seg-btn"
                :class="{ active: (app.settings.breakConnectionsMode || 'none') === bm }"
                @click="savePatch({ breakConnectionsMode: bm, breakConnections: bm !== 'none' })"
              >
                {{ app.t(bm) }}
              </button>
            </div>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Break When Profile Change') }}</span>
            <CfwSwitch :checked="Boolean(app.settings.breakOnProfileChange)" @change="(v) => savePatch({ breakOnProfileChange: v })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Break When Mode Change') }}</span>
            <CfwSwitch :checked="Boolean(app.settings.breakOnModeChange)" @change="(v) => savePatch({ breakOnModeChange: v })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Show Process If Present') }}</span>
            <CfwSwitch :checked="app.settings.showProcess !== false" @change="(v) => savePatch({ showProcess: v })" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Display Chain Type') }}</span>
            <div class="cfw-segmented">
              <button
                v-for="ct in ['all', 'first', 'last']"
                :key="ct"
                class="cfw-seg-btn"
                :class="{ active: (app.settings.chainDisplayType || 'first') === ct }"
                @click="savePatch({ chainDisplayType: ct })"
              >
                {{ app.t(ct) }}
              </button>
            </div>
          </div>
        </section>

        <!-- 8. Providers -->
        <div id="sec-providers" class="sec-title">{{ app.t('Providers') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Use CFW Editor') }}</span>
            <CfwSwitch :checked="app.settings.providersUseCfwEditor !== false" @change="(v) => savePatch({ providersUseCfwEditor: v })" />
          </div>
        </section>

        <!-- 9. Outbound -->
        <div id="sec-outbound" class="sec-title">{{ app.t('Outbound') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Interface Name') }}</span>
            <input v-model="ifaceName" class="cfw-input" placeholder="auto" style="width: 170px" @blur="savePatch({ interfaceName: ifaceName.trim() })" />
          </div>
        </section>

        <!-- 10. Child Processes -->
        <div id="sec-child" class="sec-title">{{ app.t('Child Processes') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Processes') }}</span>
            <button class="cfw-link" @click="openCode('childProcesses', app.t('Child Processes'), 'yaml')">{{ app.t('Edit') }} ▸</button>
          </div>
        </section>

        <!-- 11. Profiles -->
        <div id="sec-profiles" class="sec-title">{{ app.t('Profiles') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Parsers') }}</span>
            <button class="cfw-link" @click="openCode('parsers', app.t('Parsers'), 'yaml')">{{ app.t('Edit') }} ▸</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Console Output') }}</span>
            <button class="cfw-link" @click="app.openPath('logs')">{{ app.t('Open') }} ▸</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Folder Path') }}</span>
            <button class="cfw-link" @click="app.openPath('home')">{{ app.t('Open') }} ▸</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Request Headers') }}</span>
            <button class="cfw-link" @click="openCode('profileHeaders', app.t('Request Headers'), 'yaml')">{{ app.t('Edit') }} ▸</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Select After Updated') }}</span>
            <CfwSwitch :checked="Boolean(app.settings.selectAfterUpdated)" @change="(v) => savePatch({ selectAfterUpdated: v })" />
          </div>
        </section>

        <!-- 12. Logs -->
        <div id="sec-logs" class="sec-title">{{ app.t('Logs') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Preload') }}</span>
            <input v-model="logPreload" class="cfw-input" style="width: 90px; text-align: right" @blur="savePatch({ logPreloadLines: Number(logPreload) || 100 })" />
          </div>
        </section>

        <!-- 13. Actions -->
        <div id="sec-actions" class="sec-title">{{ app.t('Actions') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Scripts') }}</span>
            <button class="cfw-link" @click="openCode('actionScripts', app.t('Action Scripts'), 'js')">{{ app.t('Edit') }} ▸</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Console Output') }}</span>
            <button class="cfw-link" @click="app.openPath('logs')">{{ app.t('Open') }} ▸</button>
          </div>
        </section>

        <!-- 14. Shortcuts -->
        <div id="sec-shortcuts" class="sec-title">{{ app.t('Shortcuts') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('System Proxy') }}</span>
            <input v-model="hk.toggleProxy" class="cfw-input" placeholder="Alt+P" style="width: 150px" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('TUN Mode') }}</span>
            <input v-model="hk.toggleTun" class="cfw-input" placeholder="Alt+T" style="width: 150px" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Mixin') }}</span>
            <input v-model="hk.toggleMixin" class="cfw-input" placeholder="" style="width: 150px" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Global') }}</span>
            <input v-model="hk.modeGlobal" class="cfw-input" placeholder="" style="width: 150px" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Rule') }}</span>
            <input v-model="hk.modeRule" class="cfw-input" placeholder="" style="width: 150px" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Direct') }}</span>
            <input v-model="hk.modeDirect" class="cfw-input" placeholder="" style="width: 150px" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Script') }}</span>
            <input v-model="hk.modeScript" class="cfw-input" placeholder="" style="width: 150px" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Toggle Window') }}</span>
            <input v-model="hk.toggleWindow" class="cfw-input" placeholder="Alt+C" style="width: 150px" />
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Run Tray Script') }}</span>
            <div class="cfw-row-right">
              <input v-model="hk.runTrayScript" class="cfw-input" placeholder="" style="width: 150px" />
              <button class="cfw-btn sm primary" @click="saveHotkeys">{{ app.t('Save') }}</button>
            </div>
          </div>
        </section>

        <!-- 15. CFW Editor -->
        <div id="sec-editor" class="sec-title">{{ app.t('CFW Editor') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Font Size') }} (px)</span>
            <input v-model="editorFontSize" class="cfw-input" style="width: 90px; text-align: right" @blur="savePatch({ editorFontSize: Number(editorFontSize) || 13 })" />
          </div>
        </section>

        <!-- 16. Cache -->
        <div id="sec-cache" class="sec-title">{{ app.t('Cache') }}</div>
        <section class="cfw-card">
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Fake IP Cache') }}</span>
            <button class="cfw-btn sm" @click="clearFakeIp">{{ app.t('Clear') }}</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('DNS Cache') }}</span>
            <button class="cfw-btn sm" @click="clearDns">{{ app.t('Clear') }}</button>
          </div>
          <div class="cfw-row">
            <span class="cfw-row-title">{{ app.t('Backup & Restore') }}</span>
            <div class="cfw-row-right">
              <button class="cfw-btn sm primary" @click="app.exportBackup()">{{ app.t('Export Backup') }}</button>
              <button class="cfw-btn sm" @click="app.importBackup()">{{ app.t('Import Backup') }}</button>
            </div>
          </div>
        </section>
      </div>

      <!-- Right vertical section quick-jump rail -->
      <aside class="sec-rail">
        <button
          v-for="s in sections"
          :key="s.id"
          type="button"
          class="sec-rail-btn"
          :title="app.t(s.label)"
          @click="jumpSection(s.id)"
        >
          {{ s.letter }}
        </button>
      </aside>
    </div>

    <CodeEditorModal
      :open="editorOpen"
      :title="editorTitle"
      :model-value="editorDraft"
      :lang="editorLang"
      @close="editorOpen = false"
      @save="saveCode"
    />
  </div>
</template>

<style scoped>
.settings-page {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
}

.settings-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  height: 80px;
  flex: 0 0 80px;
  padding: 0 20px;
  border-bottom: 1px solid var(--bc);
}

.settings-title {
  font-size: 20px;
  font-weight: 560;
  color: var(--fgc);
}

.settings-head-btns {
  display: flex;
  gap: 8px;
}

.settings-body {
  flex: 1;
  min-height: 0;
  position: relative;
  display: flex;
}

.settings-scroll {
  flex: 1;
  min-width: 0;
  overflow-y: auto;
  padding: 0 32px 24px 20px;
}

.sec-title {
  font-size: 13px;
  font-weight: 600;
  color: var(--fgc);
  margin: 14px 4px 6px;
}

.sec-rail {
  position: absolute;
  top: 8px;
  right: 10px;
  bottom: 8px;
  width: 20px;
  display: flex;
  flex-direction: column;
  justify-content: center;
  gap: 2px;
  overflow-y: auto;
  scrollbar-width: none;
}

.sec-rail::-webkit-scrollbar {
  display: none;
}

.sec-rail-btn {
  border: 0;
  background: transparent;
  color: var(--mi-muted);
  font-size: 11px;
  height: 20px;
  line-height: 20px;
  padding: 0;
  cursor: pointer;
  border-radius: 5px;
  flex: 0 0 auto;
}

.sec-rail-btn:hover {
  background: var(--mi-field);
  color: var(--mi-primary);
  font-weight: 600;
}
</style>
