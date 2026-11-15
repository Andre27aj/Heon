// Pont sécurisé entre l'UI (renderer) et le process principal.
// Chargé seulement dans les fenêtres de Héon (jamais dans les pages web). Le process principal
// vérifie en plus que chaque appel vient bien de l'interface (src/*.html).
const { contextBridge, ipcRenderer } = require('electron');

const CHANNELS = new Set([
  'command',
  'tab:open',
  'tab:search',
  'peek:open',
  'pw:offer',
  'state:sync',
  'history:sync',
  'downloads:update',
  'downloads:started',
  'downloads:done',
  'update:ready',
  'security:blocked',
  'ext:installed',
  'swipe',
  'engine:status',
  'switcher',
  'switcher:release',
  'switcher:cancel',
]);

contextBridge.exposeInMainWorld('arco', {
  platform: process.platform,
  lang: (() => {
    try {
      return ipcRenderer.sendSync('lang:get');
    } catch (_) {
      return 'fr';
    }
  })(),
  setLang: (pref) => ipcRenderer.invoke('lang:set', pref),
  langPref: () => ipcRenderer.invoke('lang:pref'),
  load: () => ipcRenderer.invoke('state:load'),
  thumb: (wcId) => ipcRenderer.invoke('tab:thumb', wcId),
  bg: {
    pick: () => ipcRenderer.invoke('bg:pick'),
    read: (file) => ipcRenderer.invoke('bg:read', file),
    gc: (keep) => ipcRenderer.send('bg:gc', keep),
  },
  save: (s) => ipcRenderer.send('state:save', s),
  saveSync: (s) => ipcRenderer.sendSync('state:save-sync', s),
  saveHistory: (h) => ipcRenderer.send('history:save', h),
  menu: (items) => ipcRenderer.invoke('menu:popup', items),
  detectArc: () => ipcRenderer.invoke('arc:detect'),
  importArc: () => ipcRenderer.invoke('arc:import'),
  copy: (t) => ipcRenderer.send('clipboard:write', t),
  reveal: (p) => ipcRenderer.send('shell:reveal', p),
  openExternal: (u) => ipcRenderer.send('shell:external', u),
  emojiPanel: () => ipcRenderer.send('emoji:panel'),
  setTrafficLights: (v) => ipcRenderer.send('win:traffic', v),
  setDefaultBrowser: () => ipcRenderer.invoke('app:default-browser'),
  loadExtension: () => ipcRenderer.invoke('ext:load'),
  clearPartition: (partition) => ipcRenderer.invoke('space:clear-data', partition),
  clearData: (opts) => ipcRenderer.invoke('data:clear', opts),
  shortcuts: {
    list: () => ipcRenderer.invoke('shortcuts:list'),
    set: (cmd, accel) => ipcRenderer.invoke('shortcuts:set', cmd, accel),
    reset: () => ipcRenderer.invoke('shortcuts:reset'),
    recording: (on) => ipcRenderer.send('shortcuts:recording', !!on),
  },
  shot: {
    capture: (wcId, rect, full) => ipcRenderer.invoke('shot:capture', wcId, rect || null, !!full),
    save: () => ipcRenderer.invoke('shot:save'),
  },
  peekBind: (wcId) => ipcRenderer.send('peek:bind', wcId),
  print: (wcId) => ipcRenderer.send('page:print', wcId),
  newWindow: () => ipcRenderer.send('window:new'),
  privateWindow: () => ipcRenderer.send('window:private'),
  share: (url) => ipcRenderer.send('share:url', url),
  handoff: (url) => ipcRenderer.send('handoff:set', url),
  accentColor: () => ipcRenderer.invoke('system:accent'),
  widevine: () => ipcRenderer.invoke('widevine:status'),
  engine: (refresh) => ipcRenderer.invoke('engine:status', !!refresh),
  preconnect: (urls, partition) => ipcRenderer.send('net:preconnect', urls, partition || ''),
  addons: {
    get: () => ipcRenderer.invoke('arco-addons:get'),
    set: (key, value) => ipcRenderer.invoke('arco-addons:set', key, value),
    allow: (host, allow) => ipcRenderer.invoke('arco-addons:allow', host, allow),
    boostGet: (host) => ipcRenderer.invoke('arco-addons:boost-get', host),
    boostSet: (host, boost) => ipcRenderer.invoke('arco-addons:boost-set', host, boost),
    pip: (wcId, enter) => ipcRenderer.invoke('arco-addons:pip', wcId, enter),
    mediaHold: (wcId, on) => ipcRenderer.send('arco-addons:media-hold', wcId, !!on),
    darkGet: (host) => ipcRenderer.invoke('arco-addons:dark-get', host),
    darkSet: (host, value) => ipcRenderer.invoke('arco-addons:dark-set', host, value),
    darkAll: (on) => ipcRenderer.invoke('arco-addons:dark-all', !!on),
  },
  passwords: {
    list: () => ipcRenderer.invoke('pw:list'),
    answer: (id, answer) => ipcRenderer.invoke('pw:answer', id, answer),
    reveal: (id, copy) => ipcRenderer.invoke('pw:reveal', id, copy),
    remove: (id) => ipcRenderer.invoke('pw:delete', id),
    forgetNever: (origin) => ipcRenderer.invoke('pw:forget-never', origin),
    importCsv: (source) => ipcRenderer.invoke('pw:import-csv', source),
    exportCsv: () => ipcRenderer.invoke('pw:export-csv'),
    trashPlain: () => ipcRenderer.invoke('pw:trash-plain'),
    revealPlain: () => ipcRenderer.invoke('pw:reveal-plain'),
    openApple: () => ipcRenderer.invoke('pw:open-apple'),
  },
  browsers: {
    detect: () => ipcRenderer.invoke('browser:detect'),
    import: (key) => ipcRenderer.invoke('browser:import', key),
    openFdaSettings: () => ipcRenderer.send('open:fda-settings'),
  },
  downloads: {
    list: () => ipcRenderer.invoke('downloads:list'),
    open: (id) => ipcRenderer.invoke('downloads:open', id),
    reveal: (id) => ipcRenderer.invoke('downloads:reveal', id),
    quickLook: (id) => ipcRenderer.invoke('downloads:quicklook', id),
    action: (id, action) => ipcRenderer.invoke('downloads:action', id, action),
    clear: () => ipcRenderer.invoke('downloads:clear'),
  },
  extensions: {
    list: () => ipcRenderer.invoke('ext:list'),
    popup: (id, anchor) => ipcRenderer.invoke('ext:popup', id, anchor),
    installFromStore: (input) => ipcRenderer.invoke('ext:install-store', input),
    remove: (id) => ipcRenderer.invoke('ext:remove', id),
  },
  security: {
    why: (wcId, url) => ipcRenderer.invoke('security:why', wcId, url),
    allow: (kind, host) => ipcRenderer.invoke('security:allow', kind, host),
  },
  updates: {
    check: () => ipcRenderer.invoke('update:check'),
    apply: () => ipcRenderer.invoke('update:apply'),
  },
  little: {
    info: () => ipcRenderer.invoke('little:info'),
    promote: (url, spaceId) => ipcRenderer.send('little:promote', url, spaceId),
  },
  on: (channel, cb) => {
    if (!CHANNELS.has(channel)) return;
    ipcRenderer.on(channel, (_e, ...args) => cb(...args));
  },
});
