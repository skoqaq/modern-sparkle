import { createRouter, createWebHashHistory } from 'vue-router';
import GeneralView from '../views/GeneralView.vue';

export const router = createRouter({
  history: createWebHashHistory(),
  routes: [
    { path: '/', redirect: '/home/general' },
    { path: '/home/general', name: 'general', component: GeneralView },
    { path: '/home/proxy', name: 'proxies', component: () => import('../views/ProxiesView.vue') },
    { path: '/home/server', name: 'profiles', component: () => import('../views/ProfilesView.vue') },
    { path: '/home/log', name: 'logs', component: () => import('../views/LogsView.vue') },
    { path: '/home/connection', name: 'connections', component: () => import('../views/ConnectionsView.vue') },
    { path: '/home/router', name: 'rules', component: () => import('../views/RulesView.vue') },
    { path: '/home/setting', name: 'settings', component: () => import('../views/SettingsView.vue') },
    { path: '/home/about', name: 'core', component: () => import('../views/CoreView.vue') },
  ],
});
