<script setup lang="ts">
import { computed, defineAsyncComponent, onMounted, ref } from 'vue';
import type { TerminalKind } from '@shared/ipc';
import logoUrl from '../assets/logo_64.png';
import CfwSwitch from '../components/CfwSwitch.vue';
const CodeEditorModal = defineAsyncComponent(() => import('../components/CodeEditorModal.vue'));
import { formatBytes, useAppStore } from '../stores/app';

const app = useAppStore();

const DEFAULT_DNS_SERVERS = ['114.114.114.114', '223.5.5.5', '8.8.8.8'];
const DEFAULT_FAKE_IP_FILTER = [
  '+.stun.*.*',
  '+.stun.*.*.*',
  '+.stun.*.*.*.*',
  '+.stun.*.*.*.*.*',
  '*.n.n.srv.nintendo.net',
  '+.stun.playstation.net',
  'xbox.*.*.microsoft.com',
  '*.*.xboxlive.com',
  '*.msftncsi.com',
  '*.msftconnecttest.com',
  'WORKGROUP',
];

const portModalOpen = ref(false);
const portDraft = ref('7890');
const portError = ref('');

const terminalModalOpen = ref(false);
const terminalAdmin = ref(false);
const copyCmdModalOpen = ref(false);
const customCmdOpen = ref(false);
const customCmdDraft = ref(
  'export https_proxy=http://127.0.0.1:%mixedPort%;export http_proxy=http://127.0.0.1:%mixedPort%;export all_proxy=socks5://127.0.0.1:%mixedPort%',
);

const logModalOpen = ref(false);
const lanOpen = ref(false);
const lanIps = ref<string[]>([]);
const memOpen = ref(false);
const memText = ref('');
const dnsOpen = ref(false);
const dnsHost = ref('');
const dnsAnswers = ref<Array<{ name?: string; data?: string; TTL?: number }>>([]);
const dnsQueried = ref(false);
const dnsError = ref('');
const firewallEnabled = ref(false);

const tapOpen = ref(false);
const tapCustomize = ref(false);
const tapIp = ref('10.0.0.1');
const tapSubnet = ref('255.255.255.0');
const tapGateway = ref('10.0.0.0');

const serviceOpen = ref(false);
const serviceErrOpen = ref(false);
const serviceErrTitle = ref('');
const serviceErrMsg = ref('');

const tunOpen = ref(false);
const tunStack = ref('system');
const tunAutoRoute = ref(true);
const tunAutoDetect = ref(true);
const dnsServers = ref<string[]>([...DEFAULT_DNS_SERVERS]);
const fallbackDns = ref<string[]>([]);
const fakeIpFilter = ref<string[]>([...DEFAULT_FAKE_IP_FILTER]);

const mixinOpen = ref(false);
const mixinDraft = ref('');
const mixinLang = ref<'yaml' | 'js'>('yaml');

const coreDisplay = computed(() => {
  const v = app.snapshot.coreVersion || 'Mihomo';
  return v.startsWith('Meta.Core') ? v : v.replace(/^Mihomo\s*/i, 'Meta.Core ');
});

const logLevelLabel = computed(() => app.t(app.snapshot.logLevel));

const isServiceActive = computed(
  () => app.snapshot.mode === 'service' && app.snapshot.serviceState === 'running',
);

function openPortModal() {
  portDraft.value = String(app.snapshot.port);
  portError.value = '';
  portModalOpen.value = true;
}

async function commitPort() {
  const num = Number(portDraft.value);
  if (!Number.isInteger(num) || num < 0 || num > 65535) {
    portError.value = app.t('Port must be an integer between 0 to 65535');
    return;
  }
  portModalOpen.value = false;
  await app.setSetting('port', num);
}

async function toggleRandomPort() {
  const next = !app.snapshot.randomPort;
  await app.setSetting('randomPort', next);
  app.notify(`${app.t('Random Port')}: ${next ? 'ON' : 'OFF'}`);
}

async function copyText(text: string, message?: string) {
  try {
    await navigator.clipboard.writeText(text);
    app.notify(message ?? `${app.t('Copied')}: ${text}`);
  } catch {
    app.notify(text);
  }
}

async function launchTerminal(kind: TerminalKind) {
  terminalModalOpen.value = false;
  await app.runTask(() => app.openTerminal({ terminal: kind, admin: terminalAdmin.value }));
}

function openCopyCommands() {
  terminalModalOpen.value = false;
  copyCmdModalOpen.value = true;
}

async function copyPresetCommand(kind: 'CMD' | 'PowerShell' | 'Custom') {
  const proxy = `http://127.0.0.1:${app.snapshot.port}`;
  if (kind === 'CMD') {
    copyCmdModalOpen.value = false;
    await copyText(
      `set "http_proxy=${proxy}" & set "https_proxy=${proxy}"`,
      app.t('Commands copied'),
    );
    return;
  }
  if (kind === 'PowerShell') {
    copyCmdModalOpen.value = false;
    await copyText(
      `$Env:http_proxy="${proxy}";$Env:https_proxy="${proxy}"`,
      app.t('Commands copied'),
    );
    return;
  }
  const saved = app.settings.systemProxyCommand;
  if (typeof saved === 'string' && saved.trim()) {
    customCmdDraft.value = saved;
  }
  copyCmdModalOpen.value = false;
  customCmdOpen.value = true;
}

async function commitCustomCommand() {
  const tpl = customCmdDraft.value.trim();
  if (!tpl) return;
  await app.patchSettings({ systemProxyCommand: tpl });
  const expanded = tpl.replaceAll('%mixedPort%', String(app.snapshot.port));
  customCmdOpen.value = false;
  await copyText(expanded, app.t('Commands copied'));
}

async function copyControllerUrl() {
  const url = app.controller.baseUrl || `http://${app.controller.host}:${app.controller.port}`;
  await copyText(url, `${app.t('Controller URL copied')}: ${url}`);
}

async function toggleFirewall() {
  const target = !firewallEnabled.value;
  const ok = await app.runTask(() => window.cfw!.firewallToggle(target));
  if (typeof ok === 'boolean') {
    firewallEnabled.value = ok;
    app.notify(app.t(ok ? 'Firewall Enabled' : 'Firewall Disabled'));
  }
}

async function queryDns() {
  const host = dnsHost.value.trim();
  if (!host || !window.cfw) return;
  dnsError.value = '';
  dnsQueried.value = false;
  try {
    const res = await window.cfw.mihomoRequest<{
      Answer?: Array<{ name?: string; data?: string; TTL?: number }>;
    }>('GET', `/dns/query?name=${encodeURIComponent(host)}&type=A`);
    dnsAnswers.value = res?.Answer ?? [];
    dnsQueried.value = true;
  } catch (err) {
    dnsAnswers.value = [];
    dnsError.value = err instanceof Error ? err.message : String(err);
  }
}

async function reloadApp() {
  await app.relaunchApp();
}

onMounted(() => {
  void window.cfw
    ?.firewallStatus()
    .then((v) => {
      firewallEnabled.value = Boolean(v);
    })
    .catch(() => undefined);
});

async function openLanModal() {
  lanIps.value = (await window.cfw?.getLanIps()) ?? [];
  lanOpen.value = true;
}

async function selectLogLevel(level: string) {
  logModalOpen.value = false;
  await app.setSetting('logLevel', level);
}

async function openMemoryModal() {
  memOpen.value = true;
  memText.value = app.t('Loading...');
  try {
    const res = await window.cfw?.mihomoRequest<{ inuse?: number }>('GET', '/memory');
    memText.value = res?.inuse ? `${formatBytes(res.inuse)}` : '0 B';
  } catch {
    memText.value = '-';
  }
}

async function flushDns() {
  await app.runTask(() => window.cfw!.coreFlushDns(), app.t('DNS flushed'));
}

async function flushFakeIp() {
  await app.runTask(() => window.cfw!.coreFlushFakeIp(), app.t('FakeIP flushed'));
}

async function restartCore() {
  await app.runTask(() => window.cfw!.coreRestart(), app.t('Core restarted'));
}

function openTapModal() {
  const saved = (app.settings.tapInfo as Record<string, string> | undefined) ?? {};
  tapIp.value = saved.ip || '10.0.0.1';
  tapSubnet.value = saved.subnet || '255.255.255.0';
  tapGateway.value = saved.gateway || '10.0.0.0';
  tapCustomize.value = false;
  tapOpen.value = true;
}

async function runTap(action: 'install' | 'remove') {
  if (action === 'install') {
    await app.patchSettings({
      tapInfo: { ip: tapIp.value.trim(), subnet: tapSubnet.value.trim(), gateway: tapGateway.value.trim() },
    });
  }
  await app.runTask(
    () =>
      window.cfw!.tapAction(action, {
        ip: tapIp.value.trim(),
        subnet: tapSubnet.value.trim(),
        gateway: tapGateway.value.trim(),
      }),
    app.t(action === 'install' ? 'Install' : 'Remove'),
  );
  tapOpen.value = false;
}

function cleanList(items: string[]): string[] {
  return items.map((s) => s.trim()).filter(Boolean);
}

function formatYamlList(key: string, items: string[]): string[] {
  const clean = cleanList(items);
  if (clean.length === 0) return [`  ${key}: []`];
  return [
    `  ${key}:`,
    ...clean.map((v) => `    - ${/[*:#[\]{},&!|>'"%@`]/.test(v) ? JSON.stringify(v) : v}`),
  ];
}

const dnsYamlPreview = computed(() =>
  [
    'dns:',
    '  enable: true',
    '  enhanced-mode: fake-ip',
    ...formatYamlList('nameserver', dnsServers.value),
    ...formatYamlList('fallback', fallbackDns.value),
    ...formatYamlList('fake-ip-filter', fakeIpFilter.value),
  ].join('\n'),
);

function openTunModal() {
  const tun = (app.settings.tun as Record<string, unknown> | undefined) ?? {};
  const dns = (app.settings.dns as Record<string, unknown> | undefined) ?? {};
  tunStack.value = typeof tun.stack === 'string' ? tun.stack : 'system';
  tunAutoRoute.value = tun['auto-route'] !== false;
  tunAutoDetect.value = tun['auto-detect-interface'] !== false;
  dnsServers.value =
    Array.isArray(dns.nameserver) && dns.nameserver.length > 0
      ? dns.nameserver.map(String)
      : [...DEFAULT_DNS_SERVERS];
  fallbackDns.value = Array.isArray(dns.fallback) ? dns.fallback.map(String) : [];
  fakeIpFilter.value =
    Array.isArray(dns['fake-ip-filter']) && dns['fake-ip-filter'].length > 0
      ? dns['fake-ip-filter'].map(String)
      : [...DEFAULT_FAKE_IP_FILTER];
  tunOpen.value = true;
}

function resetTunDefaults() {
  tunStack.value = 'system';
  tunAutoRoute.value = true;
  tunAutoDetect.value = true;
  dnsServers.value = [...DEFAULT_DNS_SERVERS];
  fallbackDns.value = [];
  fakeIpFilter.value = [...DEFAULT_FAKE_IP_FILTER];
}

async function saveTun() {
  try {
    const prevTun = (app.settings.tun as Record<string, unknown> | undefined) ?? {};
    const prevDns = (app.settings.dns as Record<string, unknown> | undefined) ?? {};
    await app.patchSettings({
      tun: {
        ...prevTun,
        stack: tunStack.value,
        'auto-route': tunAutoRoute.value,
        'auto-detect-interface': tunAutoDetect.value,
      },
      dns: {
        ...prevDns,
        nameserver: cleanList(dnsServers.value),
        fallback: cleanList(fallbackDns.value),
        'fake-ip-filter': cleanList(fakeIpFilter.value),
      },
    });
    tunOpen.value = false;
    app.notify(app.t('Save'));
  } catch (err) {
    app.notify(err instanceof Error ? err.message : String(err), true);
  }
}

async function onTunToggle(enable: boolean) {
  if (enable && !app.snapshot.isIsolatedHome && !isServiceActive.value) {
    app.notify(app.t('To enable this mode, please install Service Mode first!'), true);
    serviceOpen.value = true;
    return;
  }
  await app.setSetting('tunEnable', enable);
}

function openMixinEditor() {
  const isJs = app.settings.mixinType === 'js';
  mixinLang.value = isJs ? 'js' : 'yaml';
  const raw = isJs ? app.settings.mixinJs : app.settings.mixin;
  mixinDraft.value = typeof raw === 'string' ? raw : '';
  mixinOpen.value = true;
}

async function saveMixin(text: string) {
  try {
    if (mixinLang.value === 'js') {
      await app.patchSettings({ mixinJs: text });
    } else {
      await app.patchSettings({ mixin: text });
    }
    mixinOpen.value = false;
    app.notify(app.t('Save'));
  } catch (err) {
    app.notify(err instanceof Error ? err.message : String(err), true);
  }
}

async function runServiceOp(action: 'install' | 'reinstall' | 'uninstall') {
  if (action === 'install' && isServiceActive.value) {
    app.notify(app.t('The service is already installed.'), true);
    return;
  }
  serviceOpen.value = false;
  try {
    await app.serviceAction(action);
    if (!app.snapshot.isIsolatedHome) {
      await app.relaunchApp();
    } else {
      app.notify(app.t(action === 'install' ? 'Install' : action === 'uninstall' ? 'Uninstall' : 'Update'));
    }
  } catch (err) {
    const verb = action === 'install' ? 'install' : action === 'uninstall' ? 'uninstall' : 'update';
    serviceErrTitle.value =
      app.snapshot.locale === 'zh-CN'
        ? { install: '安装服务失败', uninstall: '卸载服务失败', update: '更新服务失败' }[verb]
        : `Fail to ${verb} service`;
    serviceErrMsg.value = err instanceof Error ? err.message : String(err);
    serviceErrOpen.value = true;
  }
}

async function openLoopback() {
  await app.runTask(() => app.openLoopback());
}
</script>

<template>
  <div class="gen-page">
    <div class="gen-hero" :title="app.t('Reload APP')" style="cursor: pointer" @click="reloadApp">
      <img :src="logoUrl" alt="Clash" class="gen-logo" />
      <span class="gen-title">CFW Mihomo {{ app.snapshot.edition }}</span>
      <span class="gen-version">v {{ app.snapshot.version.replace(/\.0$/, '') }}</span>
    </div>

    <div class="gen-list">
      <!-- 1. Port -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Port') }}</span>
        </div>
        <div class="gen-right">
          <button
            class="cfw-icon-btn"
            :title="app.t('Open terminal with proxy set up')"
            @click="terminalModalOpen = true"
          >
            <svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor">
              <path d="M20 4H4a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V6a2 2 0 0 0-2-2zm-8 13H6v-2h6v2zm-1.4-4.5L6.5 16l-1.4-1.4 2.7-2.6-2.7-2.6L6.5 8l4.1 4.5z" />
            </svg>
          </button>
          <button
            class="cfw-icon-btn"
            :class="{ active: app.snapshot.randomPort }"
            :aria-pressed="app.snapshot.randomPort"
            :title="app.t('Random Port')"
            @click="toggleRandomPort"
          >
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <path d="M17 2l4 4-4 4" />
              <path d="M3 11V9a4 4 0 0 1 4-4h14" />
              <path d="M7 22l-4-4 4-4" />
              <path d="M21 13v2a4 4 0 0 1-4 4H3" />
              <line v-if="!app.snapshot.randomPort" x1="3" y1="3" x2="21" y2="21" />
            </svg>
          </button>
          <button class="cfw-link" @click="openPortModal">{{ app.snapshot.port }}</button>
        </div>
      </div>

      <!-- 2. Allow LAN -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Allow LAN') }}</span>
          <button class="cfw-icon-btn" :title="app.t('LAN Addresses')" @click="openLanModal">
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <circle cx="12" cy="5" r="2.5" />
              <circle cx="5" cy="19" r="2.5" />
              <circle cx="19" cy="19" r="2.5" />
              <path d="M12 7.5V12M12 12l-5.5 4.8M12 12l5.5 4.8" />
            </svg>
          </button>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.allowLan" @change="(v) => app.setSetting('allowLan', v)" />
        </div>
      </div>

      <!-- 3. Log Level -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Log Level') }}</span>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="logModalOpen = true">{{ logLevelLabel }}</button>
        </div>
      </div>

      <!-- 4. IPv6 -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('IPv6') }}</span>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.ipv6" @change="(v) => app.setSetting('ipv6', v)" />
        </div>
      </div>

      <!-- 5. Clash Core -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Clash Core') }}</span>
          <button
            class="cfw-icon-btn"
            :class="{ active: firewallEnabled }"
            :aria-pressed="firewallEnabled"
            :style="firewallEnabled ? { color: '#22a06b' } : undefined"
            :title="app.t(firewallEnabled ? 'Firewall Enabled' : 'Firewall')"
            @click="toggleFirewall"
          >
            <svg width="16" height="16" viewBox="0 0 24 24" :fill="firewallEnabled ? '#22a06b' : 'none'" :stroke="firewallEnabled ? '#22a06b' : 'currentColor'" stroke-width="2">
              <path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z" />
              <path v-if="firewallEnabled" d="M8.5 12.2l2.3 2.3 4.7-4.8" fill="none" stroke="#ffffff" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" />
              <path v-else d="M12 8v4M12 16h.01" />
            </svg>
          </button>
          <button class="cfw-icon-btn" :title="app.t('Memory')" @click="openMemoryModal">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor">
              <path d="M19.14 12.94c.04-.31.06-.63.06-.94s-.02-.63-.06-.94l2.03-1.58a.5.5 0 0 0 .12-.64l-1.92-3.32a.5.5 0 0 0-.6-.22l-2.39.96a7.02 7.02 0 0 0-1.62-.94l-.36-2.54a.5.5 0 0 0-.49-.42h-3.84a.5.5 0 0 0-.49.42l-.36 2.54c-.59.24-1.13.56-1.62.94l-2.39-.96a.5.5 0 0 0-.6.22L2.71 8.84a.5.5 0 0 0 .12.64l2.03 1.58c-.04.31-.06.63-.06.94s.02.63.06.94l-2.03 1.58a.5.5 0 0 0-.12.64l1.92 3.32c.13.22.39.3.6.22l2.39-.96c.49.38 1.03.7 1.62.94l.36 2.54c.04.24.25.42.49.42h3.84c.24 0 .45-.18.49-.42l.36-2.54c.59-.24 1.13-.56 1.62-.94l2.39.96c.22.08.47 0 .6-.22l1.92-3.32a.5.5 0 0 0-.12-.64l-2.03-1.58zM12 15.5a3.5 3.5 0 1 1 0-7 3.5 3.5 0 0 1 0 7z" />
            </svg>
          </button>
          <button class="cfw-icon-btn" :title="app.t('DNS Query')" @click="dnsOpen = true">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
              <rect x="3" y="4" width="18" height="6" rx="1.5" />
              <rect x="3" y="14" width="18" height="6" rx="1.5" />
              <circle cx="7" cy="7" r="1" fill="currentColor" />
              <circle cx="7" cy="17" r="1" fill="currentColor" />
            </svg>
          </button>
          <button class="cfw-icon-btn" :title="app.t('Restart Core')" @click="restartCore">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor">
              <path d="M8 5v14l11-7z" />
            </svg>
          </button>
        </div>
        <div class="gen-right">
          <button class="cfw-link" :title="app.controller.baseUrl" @click="copyControllerUrl">{{ coreDisplay }}</button>
        </div>
      </div>

      <!-- 6. Home Directory -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Home Directory') }}</span>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="app.openPath('home')">{{ app.t('Open Folder') }}</button>
        </div>
      </div>

      <!-- 7. UWP Loopback -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('UWP Loopback') }}</span>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="openLoopback">{{ app.t('Launch Helper') }}</button>
        </div>
      </div>

      <!-- 8. TAP Device -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('TAP Device') }}</span>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="openTapModal">{{ app.t('Manage') }}</button>
        </div>
      </div>

      <!-- 9. Service Mode -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Service Mode') }}</span>
          <svg
            width="16"
            height="16"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            stroke-width="2"
            :style="{ color: app.globeColor }"
          >
            <circle cx="12" cy="12" r="9.5" />
            <path d="M16 11a4 4 0 0 0-7.4-2L7 11" />
            <path d="M7 7v4h4" />
            <path d="M8 13a4 4 0 0 0 7.4 2l1.6-2" />
          </svg>
        </div>
        <div class="gen-right">
          <button class="cfw-link" @click="serviceOpen = true">{{ app.t('Manage') }}</button>
        </div>
      </div>

      <!-- 10. TUN Mode -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('TUN Mode') }}</span>
          <span class="gen-info-icon" tabindex="0" role="note" :title="app.t('Mihomo TUN virtual adapter')" :aria-label="app.t('Mihomo TUN virtual adapter')">i</span>
          <button class="cfw-icon-btn" :title="app.t('Manage')" @click="openTunModal">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor">
              <path d="M19.14 12.94c.04-.31.06-.63.06-.94s-.02-.63-.06-.94l2.03-1.58a.5.5 0 0 0 .12-.64l-1.92-3.32a.5.5 0 0 0-.6-.22l-2.39.96a7.02 7.02 0 0 0-1.62-.94l-.36-2.54a.5.5 0 0 0-.49-.42h-3.84a.5.5 0 0 0-.49.42l-.36 2.54c-.59.24-1.13.56-1.62.94l-2.39-.96a.5.5 0 0 0-.6.22L2.71 8.84a.5.5 0 0 0 .12.64l2.03 1.58c-.04.31-.06.63-.06.94s.02.63.06.94l-2.03 1.58a.5.5 0 0 0-.12.64l1.92 3.32c.13.22.39.3.6.22l2.39-.96c.49.38 1.03.7 1.62.94l.36 2.54c.04.24.25.42.49.42h3.84c.24 0 .45-.18.49-.42l.36-2.54c.59-.24 1.13-.56 1.62-.94l2.39.96c.22.08.47 0 .6-.22l1.92-3.32a.5.5 0 0 0-.12-.64l-2.03-1.58zM12 15.5a3.5 3.5 0 1 1 0-7 3.5 3.5 0 0 1 0 7z" />
            </svg>
          </button>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.tunEnable" @change="onTunToggle" />
        </div>
      </div>

      <!-- 11. Mixin -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Mixin') }}</span>
          <span class="gen-info-icon" tabindex="0" role="note" :title="app.t('YAML mixin merged into active profile')" :aria-label="app.t('YAML mixin merged into active profile')">i</span>
          <button class="cfw-icon-btn" :title="app.t('Edit')" @click="openMixinEditor">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor">
              <path d="M19.14 12.94c.04-.31.06-.63.06-.94s-.02-.63-.06-.94l2.03-1.58a.5.5 0 0 0 .12-.64l-1.92-3.32a.5.5 0 0 0-.6-.22l-2.39.96a7.02 7.02 0 0 0-1.62-.94l-.36-2.54a.5.5 0 0 0-.49-.42h-3.84a.5.5 0 0 0-.49.42l-.36 2.54c-.59.24-1.13.56-1.62.94l-2.39-.96a.5.5 0 0 0-.6.22L2.71 8.84a.5.5 0 0 0 .12.64l2.03 1.58c-.04.31-.06.63-.06.94s.02.63.06.94l-2.03 1.58a.5.5 0 0 0-.12.64l1.92 3.32c.13.22.39.3.6.22l2.39-.96c.49.38 1.03.7 1.62.94l.36 2.54c.04.24.25.42.49.42h3.84c.24 0 .45-.18.49-.42l.36-2.54c.59-.24 1.13-.56 1.62-.94l2.39.96c.22.08.47 0 .6-.22l1.92-3.32a.5.5 0 0 0-.12-.64l-2.03-1.58zM12 15.5a3.5 3.5 0 1 1 0-7 3.5 3.5 0 0 1 0 7z" />
            </svg>
          </button>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.mixinEnable" @change="(v) => app.setSetting('mixinEnable', v)" />
        </div>
      </div>

      <!-- 12. System Proxy -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('System Proxy') }}</span>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.systemProxy" @change="(v) => app.setSetting('systemProxy', v)" />
        </div>
      </div>

      <!-- 13. Start with Windows -->
      <div class="gen-item">
        <div class="gen-left">
          <span class="gen-label">{{ app.t('Start with Windows') }}</span>
        </div>
        <div class="gen-right">
          <CfwSwitch :checked="app.snapshot.autoLaunch" @change="(v) => app.setSetting('autoLaunch', v)" />
        </div>
      </div>
    </div>

    <!-- Change Mixed Port Modal -->
    <div v-if="portModalOpen" class="cfw-modal-backdrop" @click.self="portModalOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Change Mixed Port') }}</h3>
        <p class="cfw-row-sub" style="margin: 0 0 10px">{{ app.t('mixed = http + socks') }}</p>
        <input
          v-model="portDraft"
          class="cfw-input"
          style="width: 100%"
          placeholder="0 - 65535"
          @keyup.enter="commitPort"
        />
        <p v-if="portError" class="cfw-row-sub" style="color: var(--mi-error); margin: 6px 0 0">
          {{ portError }}
        </p>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="portModalOpen = false">{{ app.t('Cancel') }}</button>
          <button class="cfw-btn primary" @click="commitPort">{{ app.t('Save') }}</button>
        </div>
      </div>
    </div>

    <!-- Open Terminal Modal -->
    <div v-if="terminalModalOpen" class="cfw-modal-backdrop" @click.self="terminalModalOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Open terminal with proxy set up') }}</h3>
        <p class="cfw-row-sub" style="margin: 0 0 12px">{{ app.t('Select a terminal') }}</p>
        <label class="admin-check">
          <input v-model="terminalAdmin" type="checkbox" />
          <span>{{ app.t('run as admin') }}</span>
        </label>
        <div class="modal-btn-col">
          <button class="cfw-btn" @click="launchTerminal('CMD')">CMD</button>
          <button class="cfw-btn" @click="launchTerminal('PowerShell')">PowerShell</button>
          <button class="cfw-btn" @click="launchTerminal('Windows Terminal')">Windows Terminal</button>
          <button class="cfw-btn primary" @click="openCopyCommands">{{ app.t('Copy Commands Only') }}</button>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="terminalModalOpen = false">{{ app.t('Cancel') }}</button>
        </div>
      </div>
    </div>

    <!-- Copy Proxy Commands Modal -->
    <div v-if="copyCmdModalOpen" class="cfw-modal-backdrop" @click.self="copyCmdModalOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Copy proxy setting commands') }}</h3>
        <p class="cfw-row-sub" style="margin: 0 0 12px">{{ app.t('Select a terminal') }}</p>
        <div class="modal-btn-col">
          <button class="cfw-btn" @click="copyPresetCommand('CMD')">CMD</button>
          <button class="cfw-btn" @click="copyPresetCommand('PowerShell')">PowerShell</button>
          <button class="cfw-btn" @click="copyPresetCommand('Custom')">{{ app.t('Custom') }}</button>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="copyCmdModalOpen = false">{{ app.t('Cancel') }}</button>
        </div>
      </div>
    </div>

    <!-- Custom Copy Command Modal -->
    <div v-if="customCmdOpen" class="cfw-modal-backdrop" @click.self="customCmdOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Copy Command') }}</h3>
        <textarea v-model="customCmdDraft" class="cfw-textarea" rows="3" />
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="customCmdOpen = false">{{ app.t('Cancel') }}</button>
          <button class="cfw-btn primary" @click="commitCustomCommand">{{ app.t('Copy') }}</button>
        </div>
      </div>
    </div>

    <!-- Log Level Modal -->
    <div v-if="logModalOpen" class="cfw-modal-backdrop" @click.self="logModalOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Change Log Level') }}</h3>
        <div class="modal-btn-col">
          <button
            v-for="lv in ['silent', 'error', 'warning', 'info', 'debug']"
            :key="lv"
            class="cfw-btn"
            :class="{ primary: app.snapshot.logLevel === lv }"
            @click="selectLogLevel(lv)"
          >
            {{ app.t(lv) }} ({{ lv }})
          </button>
        </div>
      </div>
    </div>

    <!-- LAN IPs Modal -->
    <div v-if="lanOpen" class="cfw-modal-backdrop" @click.self="lanOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('LAN Addresses') }}</h3>
        <div v-if="lanIps.length === 0" class="cfw-row-sub">{{ app.t('No IPv4 interfaces detected.') }}</div>
        <div
          v-for="ip in lanIps"
          :key="ip"
          class="cfw-row"
          style="padding-inline: 0; cursor: pointer"
          @click="copyText(`${ip}:${app.snapshot.port}`)"
        >
          <code style="user-select: text">{{ ip }}:{{ app.snapshot.port }}</code>
          <span class="cfw-row-sub">{{ app.t('Copy') }}</span>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn primary" @click="lanOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

    <!-- Memory Modal -->
    <div v-if="memOpen" class="cfw-modal-backdrop" @click.self="memOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Clash Core Memory') }}</h3>
        <div style="font-size: 22px; font-weight: 600; color: var(--mi-primary); margin: 10px 0">
          {{ memText }}
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn primary" @click="memOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

    <!-- DNS Modal -->
    <div v-if="dnsOpen" class="cfw-modal-backdrop" @click.self="dnsOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('DNS Query') }}</h3>
        <div style="display: flex; gap: 8px; margin-bottom: 10px">
          <input
            v-model="dnsHost"
            class="cfw-input"
            style="flex: 1"
            placeholder="example.com"
            @keyup.enter="queryDns"
          />
          <button class="cfw-btn primary" @click="queryDns">{{ app.t('Query') }}</button>
        </div>
        <div v-if="dnsError" class="cfw-row-sub" style="color: var(--mi-error); margin-bottom: 8px">
          {{ dnsError }}
        </div>
        <div v-else-if="dnsQueried" class="dns-results">
          <div v-if="dnsAnswers.length === 0" class="cfw-row-sub">{{ app.t('No records') }}</div>
          <div v-for="(ans, i) in dnsAnswers" :key="i" class="dns-answer-row">
            <span style="user-select: text">{{ ans.data || '-' }}</span>
            <span class="cfw-row-sub">TTL {{ ans.TTL ?? '-' }}</span>
          </div>
        </div>
        <div style="display: flex; gap: 8px; flex-wrap: wrap; margin-top: 10px">
          <button class="cfw-btn" @click="flushDns">{{ app.t('Flush DNS') }}</button>
          <button class="cfw-btn" @click="flushFakeIp">{{ app.t('Flush FakeIP') }}</button>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="dnsOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

    <!-- TAP Device Modal -->
    <div v-if="tapOpen" class="cfw-modal-backdrop" @click.self="tapOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('TAP device management') }}</h3>
        <p class="cfw-row-sub" style="margin: 0 0 12px; line-height: 1.5">
          {{ app.t('TAP modal hint') }}
        </p>
        <div v-if="tapCustomize" class="tap-form">
          <label>{{ app.t('IP Address') }}</label>
          <input v-model="tapIp" class="cfw-input" />
          <label>{{ app.t('Subnet Mask') }}</label>
          <input v-model="tapSubnet" class="cfw-input" />
          <label>{{ app.t('Default Gateway') }}</label>
          <input v-model="tapGateway" class="cfw-input" />
        </div>
        <div style="display: flex; flex-wrap: wrap; gap: 8px; margin-top: 10px">
          <button class="cfw-btn primary" @click="runTap('install')">{{ app.t('Install') }}</button>
          <button class="cfw-btn danger" @click="runTap('remove')">{{ app.t('Remove') }}</button>
          <button class="cfw-btn" @click="tapCustomize = !tapCustomize">{{ app.t('Customize') }}</button>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="tapOpen = false">{{ app.t('Close') }}</button>
        </div>
      </div>
    </div>

    <!-- Service Mode Modal (Rust SCM host MihomoService.exe — no dead schtasks UI) -->
    <div v-if="serviceOpen" class="cfw-modal-backdrop" @click.self="serviceOpen = false">
      <div class="cfw-modal">
        <h3>{{ app.t('Service management') }}</h3>
        <p class="cfw-row-sub" style="margin: 0 0 8px; line-height: 1.5">
          {{ app.t('Service modal hint') }}
        </p>
        <p style="margin: 0 0 14px; font-size: 13px">
          {{ app.t('Current status:') }}
          <strong :style="{ color: isServiceActive ? 'var(--mi-success)' : 'var(--mi-muted)' }">
            {{
              isServiceActive
                ? app.t('Active')
                : app.snapshot.serviceState === 'probe_failed'
                  ? app.t('Service query failed')
                  : app.t('Inactive')
            }}
          </strong>
        </p>
        <div style="display: flex; flex-wrap: wrap; gap: 8px">
          <button class="cfw-btn primary" @click="runServiceOp('install')">{{ app.t('Install') }}</button>
          <button class="cfw-btn danger" @click="runServiceOp('uninstall')">{{ app.t('Uninstall') }}</button>
          <button v-if="app.snapshot.serviceNeedUpdate" class="cfw-btn" @click="runServiceOp('reinstall')">
            {{ app.t('Update') }}
          </button>
        </div>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="serviceOpen = false">{{ app.t('Cancel') }}</button>
        </div>
      </div>
    </div>

    <!-- Service Error Modal -->
    <div v-if="serviceErrOpen" class="cfw-modal-backdrop" @click.self="serviceErrOpen = false">
      <div class="cfw-modal">
        <h3>{{ serviceErrTitle }}</h3>
        <p class="cfw-row-sub" style="margin: 0 0 14px; white-space: pre-wrap; user-select: text">
          {{ serviceErrMsg }}
        </p>
        <div class="cfw-modal-actions">
          <button class="cfw-btn" @click="serviceErrOpen = false">{{ app.t('Cancel') }}</button>
          <button class="cfw-btn primary" @click="serviceErrOpen = false; reloadApp()">
            {{ app.t('Reload APP') }}
          </button>
        </div>
      </div>
    </div>

    <!-- TUN Modal -->
    <div v-if="tunOpen" class="cfw-modal-backdrop" @click.self="tunOpen = false">
      <div class="cfw-modal tun-modal">
        <h3>{{ app.t('TUN Mode Settings') }}</h3>
        <div class="tun-grid">
          <div class="tun-left">
            <div class="cfw-row" style="padding-inline: 0; min-height: 36px">
              <span>{{ app.t('TUN Stack') }}</span>
              <select v-model="tunStack" class="cfw-select">
                <option value="system">system</option>
                <option value="gvisor">gvisor</option>
                <option value="mixed">mixed</option>
              </select>
            </div>
            <div class="cfw-row" style="padding-inline: 0; min-height: 36px">
              <span>{{ app.t('Auto Route') }}</span>
              <CfwSwitch :checked="tunAutoRoute" @change="(v) => (tunAutoRoute = v)" />
            </div>
            <div class="cfw-row" style="padding-inline: 0; min-height: 36px">
              <span>{{ app.t('Auto Detect Interface') }}</span>
              <CfwSwitch :checked="tunAutoDetect" @change="(v) => (tunAutoDetect = v)" />
            </div>

            <div class="tun-section-label">{{ app.t('DNS Servers') }}</div>
            <div v-for="(_, idx) in dnsServers" :key="`ns-${idx}`" class="tun-list-row">
              <input v-model="dnsServers[idx]" class="cfw-input tun-input" />
              <button class="cfw-btn sm danger" @click="dnsServers.splice(idx, 1)">−</button>
            </div>
            <button class="cfw-btn sm tun-add-btn" @click="dnsServers.push('')">+</button>

            <div class="tun-section-label">{{ app.t('Fallback DNS Servers') }}</div>
            <div v-for="(_, idx) in fallbackDns" :key="`fb-${idx}`" class="tun-list-row">
              <input v-model="fallbackDns[idx]" class="cfw-input tun-input" />
              <button class="cfw-btn sm danger" @click="fallbackDns.splice(idx, 1)">−</button>
            </div>
            <button class="cfw-btn sm tun-add-btn" @click="fallbackDns.push('')">+</button>

            <div class="tun-section-label">{{ app.t('Fake IP Filter') }}</div>
            <div v-for="(_, idx) in fakeIpFilter" :key="`fi-${idx}`" class="tun-list-row">
              <input v-model="fakeIpFilter[idx]" class="cfw-input tun-input" />
              <button class="cfw-btn sm danger" @click="fakeIpFilter.splice(idx, 1)">−</button>
            </div>
            <button class="cfw-btn sm tun-add-btn" @click="fakeIpFilter.push('')">+</button>
          </div>

          <pre class="tun-preview">{{ dnsYamlPreview }}</pre>
        </div>
        <div class="cfw-modal-actions" style="justify-content: space-between">
          <button class="cfw-btn danger" @click="resetTunDefaults">{{ app.t('Reset DNS Settings') }}</button>
          <div style="display: flex; gap: 8px">
            <button class="cfw-btn" @click="tunOpen = false">{{ app.t('Cancel') }}</button>
            <button class="cfw-btn primary" @click="saveTun">{{ app.t('Save') }}</button>
          </div>
        </div>
      </div>
    </div>

    <CodeEditorModal
      :open="mixinOpen"
      :title="`${app.t('Mixin')} (${mixinLang.toUpperCase()})`"
      :model-value="mixinDraft"
      :lang="mixinLang"
      @close="mixinOpen = false"
      @save="saveMixin"
    />
  </div>
</template>

<style scoped>
.gen-page {
  height: 100%;
  display: flex;
  flex-direction: column;
  padding: 0 20px 14px;
  overflow-y: auto;
}

.gen-hero {
  display: flex;
  align-items: center;
  justify-content: flex-start;
  gap: 14px;
  width: 100%;
  max-width: 650px;
  margin: 0 auto;
  height: 64px;
  flex: 0 0 64px;
  padding: 0 4px;
}

.gen-logo {
  width: 50px;
  height: 50px;
  object-fit: contain;
}

.gen-title {
  font-size: 24px;
  font-weight: 600;
  letter-spacing: -0.02em;
  color: var(--fgc);
}

.gen-version {
  font-size: 13px;
  color: var(--mi-muted);
  margin-top: 7px;
}

.gen-list {
  display: flex;
  flex-direction: column;
  width: 100%;
  max-width: 650px;
  margin: 0 auto;
  padding: 0;
  background: var(--mi-surface-container);
  border: 1px solid var(--bc);
  border-radius: 16px;
  overflow: hidden;
  flex: 0 0 auto;
}

.gen-item {
  display: flex;
  align-items: center;
  justify-content: space-between;
  min-height: 37px;
  padding: 0 18px;
  border-bottom: 1px solid var(--bc);
  transition: background 0.15s ease;
}

.gen-item:last-child {
  border-bottom: 0;
}

.gen-item:hover {
  background: var(--mi-surface-container-high);
}

.gen-left {
  display: flex;
  align-items: center;
  gap: 6px;
}

.gen-label {
  font-size: 15px;
  font-weight: 420;
  color: var(--fgc);
  margin-right: 4px;
}

.gen-right {
  display: flex;
  align-items: center;
  gap: 8px;
}

.gen-info-icon {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 15px;
  height: 15px;
  border-radius: 50%;
  background: var(--mi-muted);
  color: var(--bgc);
  font-size: 10px;
  font-weight: 700;
  font-style: normal;
  cursor: help;
}

.modal-btn-col {
  display: flex;
  flex-direction: column;
  gap: 8px;
}

.admin-check {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  font-size: 13px;
  margin-bottom: 12px;
  cursor: pointer;
}

.tap-form {
  display: flex;
  flex-direction: column;
  gap: 6px;
  margin-bottom: 8px;
}

.tap-form label {
  font-size: 12px;
  color: var(--mi-muted);
}

.dns-results {
  max-height: 160px;
  overflow-y: auto;
  border: 1px solid var(--bc);
  border-radius: 10px;
  padding: 6px 10px;
  background: var(--bgc);
}

.dns-answer-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 3px 0;
  font-size: 12.5px;
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
}

.tun-modal {
  width: min(680px, 94vw);
  max-height: 86vh;
  display: flex;
  flex-direction: column;
}

.tun-grid {
  display: flex;
  gap: 14px;
  min-height: 0;
  flex: 1;
}

.tun-left {
  flex: 1 1 0;
  min-width: 0;
  max-height: 54vh;
  overflow-y: auto;
  padding-right: 6px;
}

.tun-section-label {
  font-size: 12px;
  font-weight: 600;
  color: var(--fgc);
  margin: 10px 0 4px;
}

.tun-list-row {
  display: flex;
  gap: 6px;
  margin-bottom: 5px;
}

.tun-input {
  flex: 1;
  min-width: 0;
  padding: 4px 8px;
  font-size: 12px;
}

.tun-add-btn {
  width: 100%;
  margin-bottom: 6px;
  border: 1px solid var(--mi-success);
  color: var(--mi-success);
  background: transparent;
}

.tun-preview {
  flex: 1 1 0;
  min-width: 0;
  margin: 0;
  max-height: 54vh;
  overflow: auto;
  padding: 10px 12px;
  border: 1px solid var(--bc);
  border-radius: 10px;
  background: var(--bgc);
  color: var(--fgc);
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11.5px;
  line-height: 1.45;
  user-select: text;
}
</style>
