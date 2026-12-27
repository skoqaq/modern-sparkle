import { createRouter, createWebHashHistory } from 'vue-router';
import GeneralView from '../views/GeneralView.vue';
import ProxiesView from '../views/ProxiesView.vue';
import ProfilesView from '../views/ProfilesView.vue';
import LogsView from '../views/LogsView.vue';
import ConnectionsView from '../views/ConnectionsView.vue';
import RulesView from '../views/RulesView.vue';
import SettingsView from '../views/SettingsView.vue';
import CoreView from '../views/CoreView.vue';

export const router = createRouter({
  history: createWebHashHistory(),
  routes: [
    { path: '/', redirect: '/home/general' },
    { path: '/home/general', name: 'general', component: GeneralView },
    { path: '/home/proxy', name: 'proxies', component: ProxiesView },
    { path: '/home/server', name: 'profiles', component: ProfilesView },
    { path: '/home/log', name: 'logs', component: LogsView },
    { path: '/home/connection', name: 'connections', component: ConnectionsView },
    { path: '/home/router', name: 'rules', component: RulesView },
    { path: '/home/setting', name: 'settings', component: SettingsView },
    { path: '/home/about', name: 'core', component: CoreView },
  ],
});
