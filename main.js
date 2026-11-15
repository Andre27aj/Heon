// Héon — process principal Electron
const { app, BrowserWindow, ipcMain, Menu, shell, dialog, session, clipboard, webContents, ShareMenu, Notification, systemPreferences, nativeImage, ClipboardItem } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');
// Langue de l'interface (avant tout le reste : les modules lisent leurs textes au chargement).
// « auto » = langue du Mac ; sinon le choix des Réglages (userData/lang.json).
const I18N = require('./src/i18n.js');
const { T } = I18N;
const langFile = () => {
  const ud = app.getPath('userData');
  return path.join(/^(Héon|Héon|Heon)$/.test(path.basename(ud)) ? path.join(path.dirname(ud), 'Arco') : ud, 'lang.json');
};
let langPref = 'auto';
try {
  const l = JSON.parse(fs.readFileSync(langFile(), 'utf8')).lang;
  if (['auto', 'fr', 'en'].includes(l)) langPref = l;
} catch (_) {
  /* langue du Mac */
}
const systemLang = () => {
  try {
    return (app.getPreferredSystemLanguages() || [])[0] || app.getLocale() || 'fr';
  } catch (_) {
    return 'fr';
  }
};
I18N.setLang(langPref === 'auto' ? systemLang() : langPref);
const { parseArcSidebar } = require('./src/core.js');
const addons = require('./src/addons/main.js');
const passwords = require('./src/passwords.js');
const engine = require('./src/engine.js');
const importers = require('./src/importers.js');
const security = require('./src/security.js');
const downloads = require('./src/downloads.js');
const extensions = require('./src/extensions.js');
const updater = require('./src/updater.js');

// Toutes les pages (interface comprise) tournent dans le bac à sable de Chromium
app.enableSandbox();

// Partitions acceptées pour les onglets : profil séparé d'un espace (persistant) ou espace privé (en mémoire)
const PARTITION_RE = /^(persist:space|private)-[\w-]+$/;

const isMac = process.platform === 'darwin';
// Nom affiché : Héon. Nom interne : « Arco », gardé exprès — c'est sous ce nom que sont rangées
// les données (~/Library/Application Support/Arco) et la clé de chiffrement du trousseau
// (« Arco Safe Storage ») qui protège cookies et mots de passe. Le changer = tout perdre.
app.setName('Arco');
{
  const ud = app.getPath('userData');
  if (path.basename(ud) !== 'Arco' && /^(Héon|Héon|Heon)$/.test(path.basename(ud))) app.setPath('userData', path.join(path.dirname(ud), 'Arco'));
}
app.setAboutPanelOptions({ applicationName: T('Héon') });

// UA propre : sans "Electron/x" ni "arco/x" (certains sites bloquent sinon)
const cleanUA = (ua) => ua.replace(/\s?Electron\/\S+/i, '').replace(/\s?arco\/\S+/i, '');
app.userAgentFallback = cleanUA(app.userAgentFallback);

const pendingUrls = [];
const hostOf = (u) => {
  try {
    return new URL(u).hostname.replace(/^www\./, '');
  } catch (_) {
    return '';
  }
};

// ---------- Widevine (Netflix, Disney+, Prime Video…) ----------
// Disponible seulement avec l'Electron de castlabs (« +wvcus »), qui ajoute le module `components`
// et télécharge le module Widevine de Google au premier lancement. Avec l'Electron standard : rien.
let widevine = 'absent';
async function widevineReady() {
  const { components } = require('electron');
  if (!components || typeof components.whenReady !== 'function') return;
  widevine = 'loading';
  // au tout premier lancement le téléchargement peut prendre quelques secondes : on n'attend pas plus de 8 s
  const ok = await Promise.race([
    components.whenReady().then(
      () => true,
      (e) => (console.warn('widevine:', e && e.message), false)
    ),
    new Promise((r) => setTimeout(() => r(null), 8000)),
  ]);
  widevine = ok ? 'ready' : ok === null ? 'loading' : 'error';
  if (ok === null) components.whenReady().then(() => (widevine = 'ready'), () => (widevine = 'error'));
}

// ---------- connexion Google ----------
// Google refuse la connexion dans les navigateurs Electron (« Ce navigateur ou cette application
// ne sont peut-être pas sécurisés »). Sur sa page de connexion seulement, Héon se présente comme
// un Firefox récent (navigateur accepté) : en-têtes HTTP et navigator.userAgent cohérents, sans
// "client hints" Chromium. Le reste du web voit le vrai Chrome/Chromium de Héon.
const GOOGLE_LOGIN = /^https:\/\/accounts\.google\.com\//i;
const firefoxUA = (() => {
  // Firefox sort toutes les 4 semaines : 128 le 9 juillet 2024. On reste 2 versions en arrière.
  const v = 128 + Math.floor((Date.now() - Date.UTC(2024, 6, 9)) / (28 * 864e5)) - 2;
  const sys = isMac ? 'Macintosh; Intel Mac OS X 10.15' : process.platform === 'win32' ? 'Windows NT 10.0; Win64; x64' : 'X11; Linux x86_64';
  return `Mozilla/5.0 (${sys}; rv:${v}.0) Gecko/20100101 Firefox/${v}.0`;
})();
function googleLoginUA(contents) {
  contents.on('did-start-navigation', (e) => {
    if (!e.isMainFrame || e.isSameDocument) return;
    const want = GOOGLE_LOGIN.test(e.url) ? firefoxUA : contents.session.getUserAgent();
    if (contents.getUserAgent() !== want) contents.setUserAgent(want);
  });
}

// ---------- stockage ----------
const dataFile = (name) => path.join(app.getPath('userData'), name);
function readJSON(name, fallback) {
  try {
    return JSON.parse(fs.readFileSync(dataFile(name), 'utf8'));
  } catch (_) {
    return fallback;
  }
}
function writeJSON(name, data) {
  try {
    const p = dataFile(name);
    fs.mkdirSync(path.dirname(p), { recursive: true });
    fs.writeFileSync(p + '.tmp', JSON.stringify(data));
    fs.renameSync(p + '.tmp', p);
  } catch (e) {
    console.error('save failed', name, e);
  }
}
// État partagé entre les fenêtres (la dernière version enregistrée par l'une d'elles)
let liveState;
let liveHistory;

// ---------- fenêtres ----------
const windows = new Set(); // fenêtres principales
const littles = new Set(); // fenêtres Little Héon
let lastFocused = null;
const UI_DIR = path.join(__dirname, 'src');

// Seule l'interface de Héon (pages locales de src/, frame principale) peut appeler les IPC sensibles.
// Une page web — même compromise — ne peut ni lire l'état, ni les mots de passe, ni piloter Héon.
function isUiContents(wc) {
  if (!wc || wc.isDestroyed() || wc.getType() !== 'window') return false;
  try {
    const u = new URL(wc.getURL());
    return u.protocol === 'file:' && path.dirname(decodeURIComponent(u.pathname)) === UI_DIR;
  } catch (_) {
    return false;
  }
}
const isUi = (e) => isUiContents(e.sender) && (!e.senderFrame || e.senderFrame === e.sender.mainFrame);

const alive = (w) => w && !w.isDestroyed();
const mainWin = () => [...windows].find(alive) || null;
function activeWin() {
  const f = BrowserWindow.getFocusedWindow();
  if (f && windows.has(f)) return f;
  if (alive(lastFocused) && windows.has(lastFocused)) return lastFocused;
  return mainWin();
}
function send(channel, ...args) {
  // raccourcis du menu : vers la fenêtre au premier plan (Little Héon compris)
  const f = BrowserWindow.getFocusedWindow();
  const w = f && littles.has(f) ? f : activeWin();
  if (alive(w)) w.webContents.send(channel, ...args);
}
function sendWhenReady(w, channel, ...args) {
  if (!alive(w)) return;
  if (w.webContents.isLoading()) w.webContents.once('did-finish-load', () => w.webContents.send(channel, ...args));
  else w.webContents.send(channel, ...args);
}
// Fenêtre qui affiche ce contenu web (onglet <webview>) ; Little Héon renvoie vers la fenêtre principale
function hostWindowOf(contents) {
  const host = contents && contents.hostWebContents;
  const w = host ? BrowserWindow.fromWebContents(host) : contents ? BrowserWindow.fromWebContents(contents) : null;
  return w && windows.has(w) ? w : activeWin();
}
function sendTo(contents, channel, ...args) {
  const w = hostWindowOf(contents);
  if (alive(w)) w.webContents.send(channel, ...args);
}
function broadcastUi(channel, ...args) {
  for (const w of [...windows, ...littles]) if (alive(w)) w.webContents.send(channel, ...args);
}

// Les <webview> : préférences verrouillées, quelle que soit la page qui les crée
function lockWebviews(wc) {
  wc.on('will-attach-webview', (e, prefs, params) => {
    if (!isUiContents(wc)) return e.preventDefault();
    delete prefs.preload;
    prefs.nodeIntegration = false;
    prefs.contextIsolation = true;
    prefs.webSecurity = true;
    prefs.sandbox = true;
    prefs.allowRunningInsecureContent = false;
    prefs.experimentalFeatures = false;
    // Les addons (preload de session, monde isolé) doivent aussi tourner dans les iframes
    // (lecteurs vidéo intégrés). Node reste désactivé partout.
    prefs.nodeIntegrationInSubFrames = true;
    prefs.plugins = true; // lecteur PDF intégré de Chromium
    if (params.partition && !PARTITION_RE.test(params.partition)) delete params.partition;
    if (!/^(https?:|about:blank|file:)/i.test(params.src || 'about:blank')) params.src = 'about:blank';
  });
  wc.on('will-navigate', (e) => e.preventDefault()); // l'interface ne quitte jamais sa page
  wc.setWindowOpenHandler(() => ({ action: 'deny' }));
}

const uiPrefs = () => ({
  preload: path.join(__dirname, 'preload.js'),
  contextIsolation: true,
  nodeIntegration: false,
  sandbox: true,
  webviewTag: true,
  spellcheck: true,
});
const macChrome = (x = 16, y = 16) =>
  isMac
    ? { titleBarStyle: 'hiddenInset', trafficLightPosition: { x, y }, vibrancy: 'sidebar', visualEffectState: 'active', backgroundColor: '#00000000' }
    : { backgroundColor: '#B9A9F0', autoHideMenuBar: true };

// Fenêtre de navigation privée : session en mémoire propre à la fenêtre, rien n'est écrit,
// tout est effacé à la fermeture (cookies, cache, stockage, historique).
function createPrivateWindow() {
  const pid = `w${Date.now().toString(36)}${Math.random().toString(36).slice(2, 7)}`;
  const from = alive(activeWin()) ? activeWin().getBounds() : { width: 1280, height: 860 };
  const w = new BrowserWindow({
    x: from.x != null ? from.x + 40 : undefined,
    y: from.y != null ? from.y + 40 : undefined,
    width: from.width || 1280,
    height: from.height || 860,
    minWidth: 720,
    minHeight: 460,
    show: false,
    title: T('Navigation privée — Héon'),
    ...macChrome(),
    ...(isMac ? { vibrancy: 'under-window', backgroundColor: '#00000000' } : { backgroundColor: '#1c1c22' }),
    webPreferences: uiPrefs(),
  });
  windows.add(w);
  privateWins.set(w, `private-${pid}`);
  lastFocused = w;
  w.loadFile(path.join(UI_DIR, 'index.html'), { query: { w: 'private', p: pid } });
  w.once('ready-to-show', () => w.show());
  lockWebviews(w.webContents);
  w.on('focus', () => (lastFocused = w));
  w.on('closed', () => {
    const partition = privateWins.get(w);
    windows.delete(w);
    privateWins.delete(w);
    if (lastFocused === w) lastFocused = null;
    const ses = session.fromPartition(partition);
    ses.clearStorageData().catch(() => {});
    ses.clearCache().catch(() => {});
    ses.clearAuthCache().catch(() => {});
  });
  return w;
}
const privateWins = new Map(); // fenêtre -> partition en mémoire

function createWindow() {
  const secondary = windows.size > 0;
  const saved = readJSON('window.json', { width: 1440, height: 920 });
  const from = secondary && alive(activeWin()) ? activeWin().getBounds() : saved;
  const w = new BrowserWindow({
    x: from.x != null ? from.x + (secondary ? 32 : 0) : undefined,
    y: from.y != null ? from.y + (secondary ? 32 : 0) : undefined,
    width: from.width || 1440,
    height: from.height || 920,
    minWidth: 720,
    minHeight: 460,
    show: false,
    title: T('Héon'),
    ...macChrome(),
    webPreferences: uiPrefs(),
  });
  windows.add(w);
  lastFocused = w;
  if (!secondary && saved.maximized) w.maximize();
  w.loadFile(path.join(UI_DIR, 'index.html'), secondary ? { query: { w: 'new' } } : undefined);
  w.once('ready-to-show', () => w.show());
  lockWebviews(w.webContents);

  let t;
  const saveBounds = () => {
    clearTimeout(t);
    t = setTimeout(() => {
      if (!alive(w) || w.isFullScreen()) return;
      writeJSON('window.json', { ...w.getNormalBounds(), maximized: w.isMaximized() });
    }, 400);
  };
  w.on('resize', saveBounds);
  w.on('move', saveBounds);
  w.on('focus', () => (lastFocused = w));
  w.on('closed', () => {
    windows.delete(w);
    if (lastFocused === w) lastFocused = null;
  });
  return w;
}

// ---------- Little Héon ----------
// Un lien venu d'une autre app (Mail, Discord…) s'ouvre dans une petite fenêtre rapide.
// Depuis là : « Ouvrir dans Héon » (dans l'espace de son choix) ou fermer.
function openLittle(url) {
  const lw = new BrowserWindow({
    width: 980,
    height: 700,
    minWidth: 480,
    minHeight: 320,
    show: false,
    title: T('Little Héon'),
    ...macChrome(14, 15),
    webPreferences: uiPrefs(),
  });
  littles.add(lw);
  lockWebviews(lw.webContents);
  lw.loadFile(path.join(UI_DIR, 'little.html'), { query: { u: url } });
  lw.once('ready-to-show', () => {
    lw.show();
    lw.focus();
  });
  lw.on('closed', () => littles.delete(lw));
  return lw;
}

function openInMain(url, spaceId) {
  let w = mainWin();
  if (!w) w = createWindow();
  sendWhenReady(w, 'tab:open', { url, spaceId: spaceId || null });
  if (w.isMinimized()) w.restore();
  w.show();
  w.focus();
}

// Lien externe : règle de l'utilisateur (ce site → cet espace), sinon Little Héon (ou un onglet)
function handleExternalUrl(url) {
  if (!/^https?:|^file:/i.test(url || '')) return;
  if (!app.isReady()) return pendingUrls.push(url);
  if (!windows.size) {
    // Héon ouvert sans fenêtre (macOS) : on recrée la fenêtre, puis on traite le lien
    const w = createWindow();
    return w.webContents.once('did-finish-load', () => handleExternalUrl(url));
  }
  const settings = (liveState && liveState.settings) || {};
  const host = hostOf(url);
  const rule = (settings.linkRules || []).find((r) => r && r.host && r.spaceId && (host === r.host || host.endsWith('.' + r.host)));
  if (rule) return openInMain(url, rule.spaceId);
  if (settings.externalLinks === 'tab') return openInMain(url);
  openLittle(url);
}

// Ctrl+Tab : sélecteur d'onglets avec aperçus (comme ⌘+Tab sur macOS). Tant que Ctrl reste
// enfoncé, chaque Tab avance d'un onglet ; relâcher Ctrl va sur l'onglet choisi.
// Les touches sont lues ici, avant la page, pour marcher même quand un site a le focus.
// Échap / Entrée pendant le choix : annuler / valider (ceux-là ne vont pas à la page).
const switching = new WeakSet();
function bindTabSwitcher(contents) {
  contents.on('before-input-event', (ev, input) => {
    if (input.type === 'keyDown' && input.key === 'Tab' && input.control && !input.meta && !input.alt) {
      const w = contents.getType() === 'webview' ? hostWindowOf(contents) : isUiContents(contents) && BrowserWindow.fromWebContents(contents);
      if (!w || !windows.has(w)) return;
      // pas de preventDefault : Chromium ignorerait alors les touches relâchées ensuite,
      // et on ne saurait plus quand Ctrl est lâché (Ctrl+Tab ne fait rien dans une page)
      switching.add(w);
      w.webContents.send('switcher', input.shift ? -1 : 1);
    } else if (input.type === 'keyDown' && input.control && (input.key === 'Escape' || input.key === 'Enter')) {
      const w = contents.getType() === 'webview' ? hostWindowOf(contents) : BrowserWindow.fromWebContents(contents);
      if (!w || !switching.has(w)) return;
      ev.preventDefault();
      switching.delete(w);
      w.webContents.send(input.key === 'Escape' ? 'switcher:cancel' : 'switcher:release');
    } else if (input.type === 'keyUp' && input.key === 'Control') {
      const w = contents.getType() === 'webview' ? hostWindowOf(contents) : BrowserWindow.fromWebContents(contents);
      if (!w || !switching.has(w)) return;
      switching.delete(w);
      w.webContents.send('switcher:release');
    }
  });
}
// ---------- contenus web (onglets) ----------
app.on('web-contents-created', (_e, contents) => {
  const type = contents.getType();
  // onglets et petites fenêtres de connexion (« Se connecter avec Google » ouvre une popup)
  if (type === 'webview' || type === 'window') googleLoginUA(contents);
  // jamais de <webview> ailleurs que dans l'interface de Héon
  contents.on('will-attach-webview', (e) => {
    if (!isUiContents(contents)) e.preventDefault();
  });
  if (type === 'webview' || type === 'window') bindTabSwitcher(contents);
  if (type !== 'webview') return;

  contents.setWindowOpenHandler(({ url, disposition, features }) => {
    // Popups (OAuth, paiement…) : vraie petite fenêtre, sinon nouvel onglet
    if (disposition === 'new-window' && features && /^https?:|^about:blank/i.test(url)) {
      return {
        action: 'allow',
        overrideBrowserWindowOptions: {
          width: 520,
          height: 720,
          autoHideMenuBar: true,
          webPreferences: { contextIsolation: true, nodeIntegration: false, sandbox: true, plugins: true, webviewTag: false },
        },
      };
    }
    // Maj+clic sur un lien : Peek (fenêtre flottante par-dessus la page)
    if (disposition === 'new-window' && /^https?:/i.test(url)) {
      sendTo(contents, 'peek:open', { url, wcId: contents.id });
      return { action: 'deny' };
    }
    if (/^https?:|^about:blank/i.test(url)) sendTo(contents, 'tab:open', { url, background: disposition === 'background-tab' });
    else if (/^(mailto|tel|sms|facetime|zoommtg|zoomus|msteams|slack|discord|spotify|tg|whatsapp|webcal|itms-apps|macappstore|maps|music|vscode|figma|notion|obsidian):/i.test(url))
      shell.openExternal(url).catch(() => {});
    return { action: 'deny' };
  });

  // Liens vers d'autres apps (zoommtg:, slack:, spotify:…) : on demande avant d'ouvrir une app
  contents.on('will-navigate', (e, url) => {
    if (/^(https?|about|data|blob|chrome|view-source):/i.test(url)) return;
    e.preventDefault();
    if (/^file:/i.test(url)) return; // une page web n'ouvre pas de fichier local
    const scheme = url.split(':')[0];
    const w = hostWindowOf(contents);
    dialog
      .showMessageBox(w, {
        type: 'question',
        buttons: [T('Annuler'), T('Ouvrir')],
        defaultId: 1,
        cancelId: 0,
        message: T`${hostOf(contents.getURL()) || T('Ce site')} veut ouvrir une autre application (« ${scheme}: »).`,
      })
      .then(({ response }) => response === 1 && shell.openExternal(url).catch(() => {}));
  });

  contents.on('context-menu', (_e, p) => pageMenu(contents, p));
  // pincer pour zoomer (trackpad), comme dans Safari
  contents.on('dom-ready', () => contents.setVisualZoomLevelLimits(1, 4).catch(() => {}));
});

// ---------- gestes (envoyés par src/addons/page.js depuis la page principale d'un onglet) ----------
const fromTabMainFrame = (e) => e.sender.getType() === 'webview' && e.senderFrame === e.sender.mainFrame;
ipcMain.on('nav:swipe', (e, d) => {
  if (!fromTabMainFrame(e) || !d) return;
  const dir = d.dir < 0 ? -1 : 1;
  const can = canNav(e.sender, dir);
  sendTo(e.sender, 'swipe', { wcId: e.sender.id, dir, p: can ? Math.max(0, Math.min(1, Number(d.p) || 0)) : 0, done: !!d.done && can });
  if (d.done && can) goNav(e.sender, dir);
});
// Pré-connexion (comme Chrome) : DNS + TCP + TLS ouverts avant le clic, pour que la page arrive tout de suite.
// Limité aux adresses http(s), une fois par origine toutes les 10 s.
const preconnected = new Map(); // `${partition}|${origin}` -> horodatage
function preconnect(ses, partition, url, sockets = 1) {
  let origin;
  try {
    const u = new URL(String(url || ''));
    if (u.protocol !== 'https:' && u.protocol !== 'http:') return;
    origin = u.origin;
  } catch (_) {
    return;
  }
  const key = `${partition}|${origin}`;
  const now = Date.now();
  if (now - (preconnected.get(key) || 0) < 10e3) return;
  preconnected.set(key, now);
  if (preconnected.size > 500) for (const [k, t] of preconnected) if (now - t > 10e3) preconnected.delete(k);
  try {
    ses.preconnect({ url: origin, numSockets: Math.max(1, Math.min(4, sockets | 0)) });
  } catch (_) {
    /* session détruite */
  }
}
// depuis une page : lien survolé ou pressé (session de l'onglet)
ipcMain.on('net:preconnect-link', (e, url) => {
  if (e.sender.getType() !== 'webview' || !e.sender.session) return;
  preconnect(e.sender.session, e.sender.session.storagePath || 'mem', url);
});

// ⌘+clic sur un lien dans une page (src/addons/page.js) : onglet en arrière-plan,
// ou affiché si Maj est aussi enfoncé. Seuls de vrais clics (isTrusted) l'envoient.
ipcMain.on('link:open-tab', (e, url, foreground) => {
  if (e.sender.getType() !== 'webview') return;
  const u = String(url || '');
  if (!/^https?:/i.test(u) || u.length > 8192) return;
  sendTo(e.sender, 'tab:open', { url: u, background: !foreground });
});

ipcMain.on('peek:request', (e, url) => {
  if (!fromTabMainFrame(e) || !/^https?:/i.test(String(url || ''))) return;
  sendTo(e.sender, 'peek:open', { url: String(url), wcId: e.sender.id });
});

// Handoff : la page affichée est proposée sur l'iPhone / l'iPad (et inversement)
app.on('continue-activity', (e, type, _info, details) => {
  const url = details && details.webpageURL;
  if (type === 'NSUserActivityTypeBrowsingWeb' && /^https?:/i.test(url || '')) {
    e.preventDefault();
    openInMain(url);
  }
});

function canNav(contents, dir) {
  const h = contents.navigationHistory;
  if (h) return dir < 0 ? h.canGoBack() : h.canGoForward();
  return dir < 0 ? contents.canGoBack() : contents.canGoForward();
}
function goNav(contents, dir) {
  const h = contents.navigationHistory;
  if (h) return dir < 0 ? h.goBack() : h.goForward();
  return dir < 0 ? contents.goBack() : contents.goForward();
}
const translateUrl = (u) => `https://translate.google.com/translate?sl=auto&tl=${I18N.lang()}&hl=${I18N.lang()}&u=${encodeURIComponent(u)}`;

function pageMenu(contents, p) {
  const sep = { type: 'separator' };
  const items = [];
  if (p.misspelledWord && p.dictionarySuggestions && p.dictionarySuggestions.length) {
    for (const s of p.dictionarySuggestions.slice(0, 5)) items.push({ label: s, click: () => contents.replaceMisspelling(s) });
    items.push(sep);
  }
  if (p.linkURL) {
    items.push(
      { label: T('Ouvrir le lien dans un nouvel onglet'), click: () => sendTo(contents, 'tab:open', { url: p.linkURL, background: true }) },
      { label: T('Ouvrir dans Peek (⇧ clic)'), click: () => sendTo(contents, 'peek:open', { url: p.linkURL, wcId: contents.id }) },
      { label: T('Ouvrir le lien en split view'), click: () => sendTo(contents, 'tab:open', { url: p.linkURL, split: true }) },
      { label: T('Copier le lien'), click: () => clipboard.writeText(security.cleanUrl(p.linkURL) || p.linkURL) },
      ...(isMac && /^https?:/i.test(p.linkURL) ? [{ label: T('Partager'), role: 'shareMenu', sharingItem: { urls: [security.cleanUrl(p.linkURL) || p.linkURL] } }] : []),
      { label: T('Enregistrer le lien sous…'), click: () => contents.downloadURL(p.linkURL) },
      sep
    );
  }
  if (p.mediaType === 'image' && p.srcURL) {
    items.push(
      { label: T('Ouvrir l’image dans un nouvel onglet'), click: () => sendTo(contents, 'tab:open', { url: p.srcURL, background: true }) },
      { label: T('Copier l’image'), click: () => contents.copyImageAt(p.x, p.y) },
      { label: T('Copier l’adresse de l’image'), click: () => clipboard.writeText(p.srcURL) },
      { label: T('Enregistrer l’image…'), click: () => contents.downloadURL(p.srcURL) },
      sep
    );
  }
  if (p.isEditable) {
    items.push(
      { label: T('Couper'), enabled: p.editFlags.canCut, click: () => contents.cut() },
      { label: T('Copier'), enabled: p.editFlags.canCopy, click: () => contents.copy() },
      { label: T('Coller'), enabled: p.editFlags.canPaste, click: () => contents.paste() },
      { label: T('Tout sélectionner'), click: () => contents.selectAll() },
      sep
    );
  } else if (p.selectionText && p.selectionText.trim()) {
    const txt = p.selectionText.trim();
    const short = txt.length > 28 ? txt.slice(0, 28) + '…' : txt;
    items.push({ label: T('Copier'), click: () => contents.copy() }, { label: T`Rechercher « ${short} »`, click: () => sendTo(contents, 'tab:search', txt) }, sep);
  }
  if (!p.linkURL && !p.isEditable && !p.selectionText && p.mediaType === 'none') {
    const pageUrl = contents.getURL();
    items.push(
      { label: T('Précédent'), enabled: canNav(contents, -1), click: () => goNav(contents, -1) },
      { label: T('Suivant'), enabled: canNav(contents, 1), click: () => goNav(contents, 1) },
      { label: T('Recharger'), click: () => contents.reload() },
      sep,
      { label: T('Copier l’URL de la page'), click: () => clipboard.writeText(security.cleanUrl(pageUrl) || pageUrl) },
      ...(isMac && /^https?:/i.test(pageUrl) ? [{ label: T('Partager'), role: 'shareMenu', sharingItem: { urls: [security.cleanUrl(pageUrl) || pageUrl] } }] : []),
      ...(/^https?:/i.test(pageUrl)
        ? [
            { label: T('Mode lecture'), click: () => sendTo(contents, 'command', 'reader') },
            { label: T('Mode sombre pour ce site'), click: () => sendTo(contents, 'command', 'dark-site') },
          ]
        : []),
      ...(/^https?:/i.test(pageUrl) && !/translate\.(goog|google)/.test(pageUrl) ? [{ label: T('Traduire la page en français'), click: () => contents.loadURL(translateUrl(pageUrl)) }] : []),
      { label: T('Imprimer…'), click: () => contents.print({}, () => {}) },
      sep
    );
    const host = addons.hostOf(pageUrl);
    if (host) items.push({ label: T`Booster ${host}…`, click: () => sendTo(contents, 'command', 'boost') }, sep);
    const snap = addons.snapshot();
    if (host && snap.enabled.adblock) {
      const allowed = addons.isAllowed(host);
      items.push(
        {
          label: allowed ? T`Réactiver le bloqueur de pubs sur ${host}` : T`Désactiver le bloqueur de pubs sur ${host}`,
          click: () => {
            addons.setAllowed(host, !allowed);
            contents.reload();
          },
        },
        sep
      );
    }
  }
  items.push({ label: T('Inspecter'), click: () => contents.inspectElement(p.x, p.y) });
  // nettoie les séparateurs en double
  const clean = items.filter((it, i, a) => !(it.type === 'separator' && (i === 0 || a[i - 1].type === 'separator')));
  const w = BrowserWindow.fromWebContents(contents.hostWebContents || contents) || activeWin();
  if (w) Menu.buildFromTemplate(clean).popup({ window: w });
}

// ---------- sessions : permissions, téléchargements, addons ----------
const perms = {};
let permsLoaded = false;
const sessionsReady = new WeakSet();
const SAFE_PERMS = new Set(['fullscreen', 'clipboard-sanitized-write', 'pointerLock', 'keyboardLock', 'window-management', 'speaker-selection']);
const PERM_LABELS = {
  media: T('utiliser ta caméra et/ou ton micro'),
  geolocation: T('connaître ta position'),
  notifications: T('t’envoyer des notifications'),
  'clipboard-read': 'lire ton presse-papiers',
  midi: T('accéder à tes appareils MIDI'),
  midiSysex: T('accéder à tes appareils MIDI'),
  openExternal: T('ouvrir une autre application'),
  'display-capture': T('capturer ton écran'),
  hid: T('accéder à un périphérique HID'),
  serial: T('accéder à un port série'),
  usb: T('accéder à un périphérique USB'),
  'idle-detection': 'savoir quand tu es inactif',
  'storage-access': T('accéder à ses cookies depuis un autre site'),
  'top-level-storage-access': T('accéder à ses cookies depuis un autre site'),
};
const originOf = (u) => {
  try {
    return new URL(u).origin;
  } catch (_) {
    return '';
  }
};

// Appelé pour la session par défaut et pour chaque profil d'espace / espace privé
function setupSession(ses) {
  if (!ses || sessionsReady.has(ses)) return;
  sessionsReady.add(ses);
  if (!permsLoaded) {
    Object.assign(perms, readJSON('permissions.json', {}));
    permsLoaded = true;
  }
  ses.setUserAgent(cleanUA(ses.getUserAgent()));
  // Requêtes vers la page de connexion Google : même identité Firefox que la page elle-même
  ses.webRequest.onBeforeSendHeaders({ urls: ['https://accounts.google.com/*'] }, (d, cb) => {
    const h = d.requestHeaders;
    h['User-Agent'] = firefoxUA;
    for (const k of Object.keys(h)) if (/^sec-ch-ua/i.test(k)) delete h[k];
    cb({ requestHeaders: h });
  });
  addons.attachSession(ses);
  downloads.attach(ses);

  // Demandes de permission : on demande à l'utilisateur (et on retient, sauf espace privé)
  ses.setPermissionRequestHandler((wc, permission, callback, details) => {
    if (SAFE_PERMS.has(permission)) return callback(true);
    if (!wc || wc.getType() !== 'webview') return callback(false);
    const origin = originOf(details.requestingUrl || wc.getURL());
    if (!/^https:|^http:\/\/(localhost|127\.0\.0\.1)/.test(origin)) return callback(false); // jamais en http
    const key = `${origin}|${permission}`;
    if (key in perms) return callback(perms[key]);
    const w = hostWindowOf(wc);
    if (!w) return callback(false);
    dialog
      .showMessageBox(w, {
        type: 'question',
        buttons: [T('Autoriser'), T('Bloquer')],
        defaultId: 1,
        cancelId: 1,
        message: `${origin.replace(/^https?:\/\//, '')} veut ${PERM_LABELS[permission] || T`la permission « ${permission} »`}`,
        checkboxLabel: T('Se souvenir de mon choix pour ce site'),
        checkboxChecked: true,
      })
      .then(({ response, checkboxChecked }) => {
        const ok = response === 0;
        if (checkboxChecked && ses.isPersistent()) {
          perms[key] = ok;
          writeJSON('permissions.json', perms);
        }
        callback(ok);
      })
      .catch(() => callback(false));
  });
  // Vérifications silencieuses (navigator.permissions.query…) : seulement ce qui a été accordé
  ses.setPermissionCheckHandler((wc, permission, requestingOrigin) => {
    if (SAFE_PERMS.has(permission)) return true;
    if (/^chrome-extension:/.test(requestingOrigin || '')) return true;
    if (wc && isUiContents(wc)) return false;
    return perms[`${originOf(requestingOrigin)}|${permission}`] === true;
  });
  // Périphériques (HID, série, USB, Bluetooth) : refusés
  ses.setDevicePermissionHandler(() => false);
  ses.on('select-hid-device', (e, _d, cb) => (e.preventDefault(), cb('')));
  ses.on('select-serial-port', (e, _p, _wc, cb) => (e.preventDefault(), cb('')));
  ses.on('select-usb-device', (e, _d, cb) => (e.preventDefault(), cb('')));
}

async function loadExtension(p) {
  const ses = session.defaultSession;
  const api = ses.extensions && typeof ses.extensions.loadExtension === 'function' ? ses.extensions : ses;
  return api.loadExtension(p, { allowFileAccess: false });
}

// ---------- import Arc ----------
function arcSidebarCandidates() {
  const out = [];
  const home = os.homedir();
  if (isMac) out.push(path.join(home, 'Library', 'Application Support', 'Arc', 'StorableSidebar.json'));
  if (process.platform === 'win32') {
    const pk = path.join(process.env.LOCALAPPDATA || path.join(home, 'AppData', 'Local'), 'Packages');
    try {
      for (const d of fs.readdirSync(pk)) if (/^TheBrowserCompany\.Arc/i.test(d)) out.push(path.join(pk, d, 'LocalCache', 'Local', 'Arc', 'StorableSidebar.json'));
    } catch (_) {
      /* pas d'Arc */
    }
  }
  return out;
}

// ---------- IPC (interface de Héon uniquement) ----------
const uiHandle = (ch, fn) => ipcMain.handle(ch, (e, ...a) => (isUi(e) ? fn(e, ...a) : null));
const uiOn = (ch, fn) =>
  ipcMain.on(ch, (e, ...a) => {
    if (isUi(e)) return fn(e, ...a);
    e.returnValue = null;
  });
const winOf = (e) => BrowserWindow.fromWebContents(e.sender) || activeWin();
// depuis la barre de commande : URLs proposées (session de l'espace)
uiOn('net:preconnect', (_e, urls, partition) => {
  const p = String(partition || '');
  if (p && !PARTITION_RE.test(p)) return;
  const ses = p ? session.fromPartition(p) : session.defaultSession;
  for (const u of (Array.isArray(urls) ? urls : [urls]).slice(0, 3)) preconnect(ses, p, u);
});
const syncOthers = (e, channel, data) => {
  for (const w of windows) if (alive(w) && w.webContents !== e.sender && !privateWins.has(w)) w.webContents.send(channel, data);
};

uiHandle('state:load', () => ({
  state: liveState !== undefined ? liveState : readJSON('state.json', null),
  history: liveHistory !== undefined ? liveHistory : readJSON('history.json', []),
}));
const fromPrivate = (e) => {
  const w = BrowserWindow.fromWebContents(e.sender);
  return !!(w && privateWins.has(w));
};
uiOn('state:save', (e, s) => {
  if (fromPrivate(e)) return; // une fenêtre privée n'écrit jamais rien
  liveState = s;
  writeJSON('state.json', s);
  syncOthers(e, 'state:sync', s);
});
uiOn('state:save-sync', (e, s) => {
  if (fromPrivate(e)) return (e.returnValue = true);
  liveState = s;
  writeJSON('state.json', s);
  syncOthers(e, 'state:sync', s);
  e.returnValue = true;
});
uiOn('history:save', (e, h) => {
  if (fromPrivate(e)) return;
  liveHistory = h;
  writeJSON('history.json', h);
  syncOthers(e, 'history:sync', h);
});

uiHandle('arc:detect', () => arcSidebarCandidates().some((p) => fs.existsSync(p)));
uiHandle('arc:import', async (e) => {
  let file = arcSidebarCandidates().find((p) => fs.existsSync(p));
  if (!file) {
    const r = await dialog.showOpenDialog(winOf(e), {
      title: T('Choisis le fichier StorableSidebar.json d’Arc'),
      properties: ['openFile', 'showHiddenFiles'],
      filters: [{ name: 'JSON', extensions: ['json'] }],
    });
    if (r.canceled || !r.filePaths[0]) return { error: 'cancel' };
    file = r.filePaths[0];
  }
  try {
    const data = parseArcSidebar(JSON.parse(fs.readFileSync(file, 'utf8')));
    try {
      fs.copyFileSync(file, dataFile('arc-backup-StorableSidebar.json')); // copie avant qu'Arc ne disparaisse
    } catch (_) {
      /* tant pis */
    }
    return { data, file };
  } catch (err) {
    return { error: err.message || String(err) };
  }
});

uiHandle('menu:popup', (e, items) => {
  return new Promise((resolve) => {
    let done = false;
    const finish = (v) => {
      if (!done) {
        done = true;
        resolve(v);
      }
    };
    const build = (list) =>
      list.map((it) => {
        if (it.type === 'separator') return { type: 'separator' };
        const o = { label: String(it.label || ''), enabled: it.enabled !== false };
        if (it.checked !== undefined) {
          o.type = 'checkbox';
          o.checked = !!it.checked;
        }
        if (it.submenu) o.submenu = build(it.submenu);
        else o.click = () => finish(it.id);
        return o;
      });
    const menu = Menu.buildFromTemplate(build(items || []));
    menu.popup({ window: winOf(e), callback: () => setTimeout(() => finish(null), 80) });
  });
});

uiOn('clipboard:write', (_e, t) => clipboard.writeText(String(t || '')));
uiOn('shell:reveal', (_e, p) => typeof p === 'string' && p && shell.showItemInFolder(p));
uiOn('shell:external', (_e, u) => /^https?:|^mailto:/i.test(u || '') && shell.openExternal(u));
uiOn('emoji:panel', () => app.showEmojiPanel && app.showEmojiPanel());
uiOn('win:traffic', (e, visible) => {
  const w = winOf(e);
  if (isMac && w && typeof w.setWindowButtonVisibility === 'function') w.setWindowButtonVisibility(!!visible);
});
uiHandle('app:default-browser', () => {
  const ok = app.setAsDefaultProtocolClient('http') && app.setAsDefaultProtocolClient('https');
  return { ok, packaged: app.isPackaged };
});
uiHandle('widevine:status', () => widevine);
// Profil séparé ou espace privé : cookies, cache, stockage effacés
uiHandle('space:clear-data', async (_e, partition) => {
  if (!PARTITION_RE.test(String(partition || ''))) return false;
  const ses = session.fromPartition(partition);
  await ses.clearStorageData().catch(() => {});
  await ses.clearCache().catch(() => {});
  await ses.clearAuthCache().catch(() => {});
  return true;
});

// Effacer les données de navigation : cookies et stockage des sites (tous, ou seulement ceux
// visités pendant la période choisie), cache. Profil commun + profils séparés des espaces.
// (l'historique, lui, est dans l'interface ; les mots de passe ne sont jamais touchés)
uiHandle('data:clear', async (_e, opts) => {
  const o = opts && typeof opts === 'object' ? opts : {};
  const parts = ['', ...(Array.isArray(o.partitions) ? o.partitions : []).map(String).filter((p) => PARTITION_RE.test(p) && p.startsWith('persist:'))];
  const origins = Array.isArray(o.origins) ? [...new Set(o.origins.map(String).filter((x) => /^https?:\/\/[^/\s]+$/i.test(x)))].slice(0, 5000) : null;
  const dataTypes = ['cookies', 'localStorage', 'indexedDB', 'serviceWorkers', 'fileSystems', 'webSQL'];
  for (const p of parts) {
    const ses = p ? session.fromPartition(p) : session.defaultSession;
    if (o.cookies) {
      if (!origins) await ses.clearData({ dataTypes }).catch(() => {});
      else if (origins.length) await ses.clearData({ dataTypes, origins }).catch(() => {});
      await ses.clearAuthCache().catch(() => {});
    }
    if (o.cache) {
      await ses.clearCache().catch(() => {});
      await ses.clearHostResolverCache().catch(() => {});
    }
  }
  return true;
});

// Capture d'écran d'un onglet (⇧⌘2) : zone choisie, page visible ou page entière.
// Copiée dans le presse-papier ; « Enregistrer » la met dans Téléchargements.
let lastShot = null;
uiHandle('shot:capture', async (e, wcId, rect, full) => {
  const wc = webContents.fromId(Number(wcId));
  if (!wc || wc.isDestroyed() || wc.hostWebContents !== e.sender) return null;
  let img = null;
  if (full) {
    // page entière : Chromium la dessine en une fois (protocole DevTools, sur cet onglet seulement)
    const dbg = wc.debugger;
    let mine = false;
    try {
      if (!dbg.isAttached()) {
        dbg.attach('1.3');
        mine = true;
      }
      const m = await dbg.sendCommand('Page.getLayoutMetrics');
      const cs = m.cssContentSize || m.contentSize;
      const width = Math.max(1, Math.ceil(cs.width));
      const height = Math.max(1, Math.min(Math.ceil(cs.height), 12000));
      const r = await dbg.sendCommand('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: 0, y: 0, width, height, scale: 1 } });
      img = nativeImage.createFromBuffer(Buffer.from(r.data, 'base64'));
    } catch (_) {
      img = null;
    } finally {
      if (mine)
        try {
          dbg.detach();
        } catch (_) {}
    }
    if (!img || img.isEmpty()) img = await wc.capturePage().catch(() => null); // repli : la partie visible
  } else {
    const ok = rect && ['x', 'y', 'width', 'height'].every((k) => Number.isFinite(rect[k]));
    const r = ok ? { x: Math.max(0, Math.round(rect.x)), y: Math.max(0, Math.round(rect.y)), width: Math.max(1, Math.round(rect.width)), height: Math.max(1, Math.round(rect.height)) } : undefined;
    img = await wc.capturePage(r).catch(() => null);
  }
  if (!img || img.isEmpty()) return null;
  lastShot = img.toPNG();
  // presse-papier d'Electron 45+ : même modèle que navigator.clipboard (ClipboardItem + Blob)
  await clipboard.write([new ClipboardItem({ 'image/png': new Blob([lastShot], { type: 'image/png' }) })]).catch(() => {});
  return img.getSize();
});
uiHandle('shot:save', async () => {
  if (!lastShot) return null;
  const d = new Date();
  const p2 = (n) => String(n).padStart(2, '0');
  const name = `Capture Héon ${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())} à ${p2(d.getHours())}.${p2(d.getMinutes())}.${p2(d.getSeconds())}.png`;
  const file = path.join(app.getPath('downloads'), name);
  await fs.promises.writeFile(file, lastShot);
  shell.showItemInFolder(file);
  return file;
});

// Langue : lue par l'interface au chargement (preload), changée dans les Réglages
ipcMain.on('lang:get', (e) => {
  e.returnValue = I18N.lang();
});
uiHandle('lang:set', async (_e, pref) => {
  if (!['auto', 'fr', 'en'].includes(pref)) return null;
  langPref = pref;
  try {
    fs.writeFileSync(langFile(), JSON.stringify({ lang: pref }));
  } catch (_) {}
  I18N.setLang(pref === 'auto' ? systemLang() : pref);
  buildMenu();
  addons.refresh && addons.refresh(); // les pages reçoivent la nouvelle langue
  // l'interface se recharge (l'état a été enregistré juste avant par l'interface)
  setTimeout(() => {
    for (const w of [...windows, ...littles]) if (alive(w)) w.webContents.reload();
  }, 150);
  return I18N.lang();
});
uiHandle('lang:pref', () => langPref);

// Peek : Échap ferme la fenêtre flottante même quand la page a le focus
const peekBound = new WeakSet();
uiOn('peek:bind', (e, wcId) => {
  const wc = webContents.fromId(Number(wcId));
  if (!wc || wc.hostWebContents !== e.sender || peekBound.has(wc)) return;
  peekBound.add(wc);
  wc.on('before-input-event', (ev, input) => {
    if (input.type === 'keyDown' && input.key === 'Escape' && !input.isAutoRepeat && !input.meta && !input.control) {
      ev.preventDefault();
      sendTo(wc, 'command', 'peek-close');
    }
  });
});

// aperçu d'un onglet pour le sélecteur (petite image)
uiHandle('tab:thumb', async (e, wcId) => {
  const wc = webContents.fromId(Number(wcId));
  if (!wc || wc.isDestroyed() || wc.hostWebContents !== e.sender) return null;
  try {
    const img = await wc.capturePage(undefined, { stayHidden: true });
    if (img.isEmpty()) return null;
    // PNG : une page sans couleur de fond est transparente (en JPEG elle deviendrait noire)
    return 'data:image/png;base64,' + img.resize({ width: 400, quality: 'good' }).toPNG().toString('base64');
  } catch (_) {
    return null;
  }
});

// Fonds d'espace (image, GIF ou vidéo) : copiés dans userData/backgrounds sous un nom aléatoire,
// relus par l'interface (qui en fait une URL blob:). Jamais de chemin venant de l'interface.
const BG_DIR = () => path.join(app.getPath('userData'), 'backgrounds');
const BG_MAX = 80 * 1024 * 1024;
const BG_MIME = { png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', avif: 'image/avif', mp4: 'video/mp4', m4v: 'video/mp4', mov: 'video/quicktime', webm: 'video/webm' };
const BG_FILE_RE = /^[a-f0-9]{16}\.(png|jpe?g|gif|webp|avif|mp4|webm|mov|m4v)$/;
uiHandle('bg:pick', async (e) => {
  const r = await dialog.showOpenDialog(winOf(e), {
    title: T('Fond de l’espace : image, GIF ou vidéo'),
    defaultPath: app.getPath('pictures'),
    properties: ['openFile'],
    filters: [{ name: T('Images et vidéos'), extensions: Object.keys(BG_MIME) }],
  });
  if (r.canceled || !r.filePaths[0]) return null;
  const src = r.filePaths[0];
  const ext = path.extname(src).slice(1).toLowerCase();
  if (!BG_MIME[ext]) return { error: T('Format non pris en charge.') };
  const size = (await fs.promises.stat(src)).size;
  if (size > BG_MAX) return { error: T('Fichier trop lourd (80 Mo maximum).') };
  await fs.promises.mkdir(BG_DIR(), { recursive: true });
  const file = `${require('crypto').randomBytes(8).toString('hex')}.${ext}`;
  await fs.promises.copyFile(src, path.join(BG_DIR(), file));
  return { file, kind: BG_MIME[ext].startsWith('video/') ? 'video' : 'image' };
});
uiHandle('bg:read', async (_e, file) => {
  if (!BG_FILE_RE.test(String(file || ''))) return null;
  try {
    const data = await fs.promises.readFile(path.join(BG_DIR(), file));
    return { data, mime: BG_MIME[file.split('.').pop()] };
  } catch (_) {
    return null;
  }
});
// ménage : fichiers plus utilisés par aucun espace (fond remplacé, espace supprimé…).
// Seulement après 10 min : un fond tout juste choisi (pas encore enregistré, ou choisi dans
// une autre fenêtre) n'est jamais supprimé.
uiOn('bg:gc', async (_e, keep) => {
  const used = new Set((Array.isArray(keep) ? keep : []).filter((f) => BG_FILE_RE.test(String(f))));
  const files = await fs.promises.readdir(BG_DIR()).catch(() => []);
  for (const f of files) {
    if (!BG_FILE_RE.test(f) || used.has(f)) continue;
    const p = path.join(BG_DIR(), f);
    const st = await fs.promises.stat(p).catch(() => null);
    if (st && Date.now() - st.mtimeMs > 10 * 60e3) fs.promises.unlink(p).catch(() => {});
  }
});

// Impression d'un onglet de cette fenêtre (⌘P)
uiOn('page:print', (e, wcId) => {
  const wc = webContents.fromId(Number(wcId));
  if (wc && !wc.isDestroyed() && wc.hostWebContents === e.sender) wc.print({}, () => {});
});

// Import depuis Chrome / Brave / Edge / Vivaldi / Safari
uiHandle('browser:detect', () => importers.detect());
uiHandle('browser:import', (_e, key) => importers.importFrom(String(key || '')));
uiOn('open:fda-settings', () => shell.openExternal(T('x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles')).catch(() => {}));

uiHandle('ext:load', async (e) => {
  const r = await dialog.showOpenDialog(winOf(e), { title: T('Dossier d’extension décompressée (avec manifest.json)'), properties: ['openDirectory'] });
  if (r.canceled || !r.filePaths[0]) return { error: 'cancel' };
  try {
    const ext = await loadExtension(r.filePaths[0]);
    return { path: r.filePaths[0], name: ext.name };
  } catch (err) {
    return { error: err.message || String(err) };
  }
});

// Partager (AirDrop, Messages, Mail, Notes…) : menu de partage natif de macOS
uiOn('share:url', (e, url) => {
  if (!isMac || !/^https?:/i.test(String(url || ''))) return;
  new ShareMenu({ urls: [security.cleanUrl(url) || url] }).popup({ window: winOf(e) });
});
// Handoff : l'onglet affiché devient l'activité en cours (rien pour la navigation privée)
uiOn('handoff:set', (e, url) => {
  if (!isMac) return;
  const w = BrowserWindow.fromWebContents(e.sender);
  if (w && w !== BrowserWindow.getFocusedWindow()) return;
  if (/^https?:/i.test(String(url || '')) && !(w && privateWins.has(w))) app.setUserActivity('NSUserActivityTypeBrowsingWeb', {}, String(url));
  else app.invalidateCurrentActivity();
});
uiHandle('system:accent', () => (isMac && systemPreferences.getAccentColor ? systemPreferences.getAccentColor() : null));

// Fenêtres
uiOn('window:new', () => createWindow());
uiOn('window:private', () => createPrivateWindow());
uiHandle('little:info', () => ({
  spaces: ((liveState && liveState.spaces) || []).filter((s) => !s.private).map((s) => ({ id: s.id, name: s.name, emoji: s.emoji || '', color: s.color })),
}));
uiOn('little:promote', (e, url, spaceId) => {
  if (!/^https?:|^file:/i.test(String(url || ''))) return;
  openInMain(String(url), spaceId ? String(spaceId) : null);
  const w = BrowserWindow.fromWebContents(e.sender);
  if (w && littles.has(w)) w.close();
});

// ---------- menu de l'app (raccourcis) ----------
// Raccourcis personnalisés (Réglages › Raccourcis clavier) : { commande: raccourci, ou '' = aucun }
const SHORTCUTS_FILE = () => dataFile('shortcuts.json');
const ACCEL_RE = /^((Cmd|Ctrl|CmdOrCtrl|Alt|Shift)\+){0,4}([A-Z0-9]|F([1-9]|1[0-9]|20)|[=\-\[\];',./`\\]|Plus|Space|Tab|Backspace|Delete|Enter|Up|Down|Left|Right)$/;
let shortcutOverrides = {};
try {
  const o = JSON.parse(fs.readFileSync(SHORTCUTS_FILE(), 'utf8'));
  for (const [k, v] of Object.entries(o || {})) if (/^[a-z0-9-]{1,40}$/.test(k) && (v === '' || ACCEL_RE.test(String(v)))) shortcutOverrides[k] = String(v);
} catch (_) {
  /* aucun raccourci personnalisé */
}
let shortcutList = []; // [{ cmd, label, menu, def, now }] rempli par buildMenu
let menuRecording = false; // pendant qu'on enregistre un raccourci : aucun raccourci du menu ne se déclenche

function buildMenu() {
  const c = (cmd) => () => send('command', cmd);
  const list = [];
  let menuName = '';
  const item = (label, accelerator, cmd, extra) => {
    const custom = extra && extra.registerAccelerator === false ? undefined : shortcutOverrides[cmd];
    const now = custom !== undefined ? custom || undefined : accelerator;
    if (cmd && !(extra && extra.registerAccelerator === false)) list.push({ cmd, label: label.replace(/…$/, ''), menu: menuName, def: accelerator || '', now: now || '' });
    return { label, accelerator: now, click: c(cmd), ...extra, ...(menuRecording ? { registerAccelerator: false } : {}) };
  };
  const section = (name, submenu) => ((menuName = name), { label: name, submenu: submenu() });
  const hidden = (accelerator, cmd) => ({ label: cmd, accelerator, click: c(cmd), visible: false, acceleratorWorksWhenHidden: true });
  const checkUpdates = async () => {
    const r = await updater.check();
    if (!r) {
      const w = activeWin();
      dialog.showMessageBox(w, { type: 'info', message: T('Héon est à jour.'), detail: app.isPackaged ? T('Aucune version plus récente compilée dans le dossier du projet.') : T('Mode développement : pas de mise à jour.') });
    }
  };
  const template = [
    ...(isMac
      ? [
          {
            label: (menuName = T('Héon')),
            submenu: [
              { role: 'about', label: T('À propos de Héon') },
              { label: T('Rechercher des mises à jour…'), click: checkUpdates },
              { type: 'separator' },
              item(T('Réglages…'), 'CmdOrCtrl+,', 'settings'),
              item(T('Addons et sécurité…'), 'CmdOrCtrl+Shift+A', 'addons'),
              item(T('Mots de passe…'), 'Alt+CmdOrCtrl+P', 'passwords'),
              item(T('Extensions…'), undefined, 'extensions'),
              item(T('Importer depuis Arc…'), undefined, 'import-arc'),
              item(T('Importer depuis un autre navigateur…'), undefined, 'import-browser'),
              { type: 'separator' },
              { role: 'services' },
              { type: 'separator' },
              { role: 'hide', label: T('Masquer Héon') },
              { role: 'hideOthers', label: T('Masquer les autres') },
              { role: 'unhide', label: T('Tout afficher') },
              { type: 'separator' },
              { role: 'quit', label: T('Quitter Héon') },
            ],
          },
        ]
      : []),
    section(T('Fichier'), () => [
        item(T('Nouvel onglet'), 'CmdOrCtrl+T', 'new-tab'),
        { label: T('Nouvelle fenêtre'), accelerator: 'CmdOrCtrl+N', click: () => createWindow() },
        { label: T('Nouvelle fenêtre de navigation privée'), accelerator: 'CmdOrCtrl+Shift+N', click: () => createPrivateWindow() },
        item(T('Ouvrir une adresse…'), 'CmdOrCtrl+L', 'location'),
        item(T('Ouvrir le lien dans la fenêtre principale'), 'CmdOrCtrl+O', 'open-in-main'),
        item(T('Nouvel espace'), 'Ctrl+CmdOrCtrl+N', 'new-space'),
        item(T('Nouvel espace privé'), 'CmdOrCtrl+Shift+P', 'new-private'),
        item(T('Nouveau dossier'), 'CmdOrCtrl+Alt+N', 'new-folder'),
        { type: 'separator' },
        item(T('Rouvrir l’onglet fermé'), 'CmdOrCtrl+Shift+T', 'reopen'),
        item(T('Fermer l’onglet'), 'CmdOrCtrl+W', 'close-tab'),
        { role: 'close', label: T('Fermer la fenêtre'), accelerator: 'CmdOrCtrl+Shift+W' },
        { type: 'separator' },
        item(T('Imprimer…'), 'CmdOrCtrl+P', 'print'),
        ...(isMac
          ? []
          : [{ type: 'separator' }, item(T('Réglages…'), 'Ctrl+,', 'settings'), item(T('Addons et sécurité…'), 'Ctrl+Shift+A', 'addons'), { label: T('Rechercher des mises à jour…'), click: checkUpdates }, { role: 'quit', label: T('Quitter') }]),
    ]),
    section(T('Édition'), () => [
        { role: 'undo', label: T('Annuler') },
        { role: 'redo', label: T('Rétablir') },
        { type: 'separator' },
        { role: 'cut', label: T('Couper') },
        { role: 'copy', label: T('Copier') },
        { role: 'paste', label: T('Coller') },
        { role: 'pasteAndMatchStyle', label: T('Coller sans le style') },
        { role: 'selectAll', label: T('Tout sélectionner') },
        { type: 'separator' },
        item(T('Rechercher dans la page'), 'CmdOrCtrl+F', 'find'),
        item(T('Copier le lien'), 'CmdOrCtrl+Shift+C', 'copy-url'),
    ]),
    section(T('Affichage'), () => [
        item(T('Afficher/masquer la sidebar'), 'CmdOrCtrl+S', 'toggle-sidebar'),
        item(T('Split view'), 'Ctrl+Shift+=', 'split'),
        item(T('Mode lecture'), 'Alt+CmdOrCtrl+R', 'reader'),
        item(T('Mode sombre pour ce site'), 'Alt+CmdOrCtrl+D', 'dark-site'),
        item(T('Capture d’écran…'), 'Shift+CmdOrCtrl+2', 'screenshot'),
        item(T('Traduire la page'), 'Alt+CmdOrCtrl+T', 'translate'),
        { type: 'separator' },
        item(T('Recharger'), 'CmdOrCtrl+R', 'reload'),
        item(T('Recharger sans cache'), 'CmdOrCtrl+Shift+R', 'hard-reload'),
        { type: 'separator' },
        item(T('Zoom avant'), 'CmdOrCtrl+=', 'zoom-in'),
        hidden('CmdOrCtrl+Plus', 'zoom-in'),
        item(T('Zoom arrière'), 'CmdOrCtrl+-', 'zoom-out'),
        item(T('Taille réelle'), 'CmdOrCtrl+0', 'zoom-reset'),
        { type: 'separator' },
        item(T('Outils de développement (page)'), isMac ? 'Alt+Cmd+I' : 'Ctrl+Shift+I', 'devtools'),
        { label: T('Outils de développement (Héon)'), accelerator: isMac ? 'Alt+Cmd+Shift+I' : 'Ctrl+Alt+Shift+I', click: () => alive(activeWin()) && activeWin().webContents.toggleDevTools() },
        { type: 'separator' },
        { role: 'togglefullscreen', label: T('Plein écran') },
    ]),
    section(T('Navigation'), () => [
        item(T('Précédent'), 'CmdOrCtrl+[', 'back'),
        item(T('Suivant'), 'CmdOrCtrl+]', 'forward'),
        { type: 'separator' },
        item(T('Archive et historique'), 'CmdOrCtrl+Y', 'archive'),
        item(T('Effacer les données de navigation…'), 'Shift+CmdOrCtrl+Backspace', 'clear-data'),
        item(T('Téléchargements'), 'Alt+CmdOrCtrl+L', 'downloads'),
    ]),
    section(T('Onglets'), () => [
        item(T('Épingler / désépingler'), 'CmdOrCtrl+D', 'pin'),
        // Ctrl+Tab est lu par bindTabSwitcher (sélecteur avec aperçus) : affiché ici, pas intercepté
        item(T('Onglet suivant'), 'Ctrl+Tab', 'next-tab', { registerAccelerator: false }),
        item(T('Onglet précédent'), 'Ctrl+Shift+Tab', 'prev-tab', { registerAccelerator: false }),
        hidden('Alt+CmdOrCtrl+Down', 'next-tab'),
        hidden('Alt+CmdOrCtrl+Up', 'prev-tab'),
        { type: 'separator' },
        item(T('Espace suivant'), 'Alt+CmdOrCtrl+Right', 'next-space'),
        item(T('Espace précédent'), 'Alt+CmdOrCtrl+Left', 'prev-space'),
        { type: 'separator' },
        ...Array.from({ length: 9 }, (_, i) => hidden(T`CmdOrCtrl+${i + 1}`, `tab-${i + 1}`)),
        ...Array.from({ length: 9 }, (_, i) => hidden(T`Ctrl+${i + 1}`, `space-${i + 1}`)),
    ]),
    { role: 'windowMenu', label: T('Fenêtre') },
  ];
  // Sur Windows/Linux, Ctrl+chiffre sert déjà aux onglets
  if (!isMac) {
    const tabs = template.find((m) => m.label === T('Onglets'));
    tabs.submenu = tabs.submenu.filter((x) => !(x.label && x.label.startsWith('space-')));
  }
  if (menuRecording) {
    // enregistrement d'un raccourci : les touches doivent arriver à l'interface, pas au menu
    const off = (items) => items.forEach((x) => x && (x.accelerator && (x.registerAccelerator = false), Array.isArray(x.submenu) && off(x.submenu)));
    off(template);
  }
  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
  shortcutList = list;
}

uiHandle('shortcuts:list', () => shortcutList.map((x) => ({ ...x })));
// accel : nouveau raccourci, '' pour aucun, null pour revenir au raccourci d'origine
uiHandle('shortcuts:set', (_e, cmd, accel) => {
  const entry = shortcutList.find((x) => x.cmd === cmd);
  if (!entry) return { error: T('Commande inconnue.') };
  if (accel != null && accel !== '' && !ACCEL_RE.test(String(accel))) return { error: T('Raccourci invalide.') };
  const target = accel == null ? entry.def : String(accel);
  // le même raccourci ailleurs : retiré de l'autre commande (« CmdOrCtrl+Shift+2 » = « Shift+Cmd+2 »)
  const norm = (a) => {
    const parts = String(a || '').replace(/CmdOrCtrl/g, isMac ? 'Cmd' : 'Ctrl').split('+');
    const key = parts.pop();
    return [...parts.sort(), key].join('+').toLowerCase();
  };
  const taken = target ? shortcutList.filter((x) => x.cmd !== cmd && x.now && norm(x.now) === norm(target)) : [];
  for (const t of taken) shortcutOverrides[t.cmd] = '';
  if (accel == null) delete shortcutOverrides[cmd];
  else shortcutOverrides[cmd] = String(accel);
  try {
    fs.writeFileSync(SHORTCUTS_FILE(), JSON.stringify(shortcutOverrides, null, 2));
  } catch (_) {}
  buildMenu();
  return { ok: true, freed: taken.map((t) => t.label) };
});
uiHandle('shortcuts:reset', () => {
  shortcutOverrides = {};
  fs.promises.unlink(SHORTCUTS_FILE()).catch(() => {});
  buildMenu();
  return true;
});
uiOn('shortcuts:recording', (_e, on) => {
  if (menuRecording === !!on) return;
  menuRecording = !!on;
  buildMenu();
});

// ---------- démarrage ----------
app.on('open-url', (e, url) => {
  e.preventDefault();
  handleExternalUrl(url);
});

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', (_e, argv) => {
    const url = argv.find((a) => /^https?:/i.test(a));
    if (url) return handleExternalUrl(url);
    const w = activeWin();
    if (w) {
      if (w.isMinimized()) w.restore();
      w.focus();
    } else createWindow();
  });

  // Profils d'espace et espaces privés créés à la volée par les <webview partition="…">
  app.on('session-created', (ses) => app.isReady() && setupSession(ses));

  app.whenReady().then(async () => {
    const userData = app.getPath('userData');
    liveState = readJSON('state.json', null);
    liveHistory = readJSON('history.json', []);
    security.init({
      userData,
      flags: () => addons.flags(),
      isUi,
      onBlock: (wc, info) => !wc.isDestroyed() && sendTo(wc, 'security:blocked', { wcId: wc.id, ...info }),
    });
    addons.init({
      userData,
      isUi,
      preRequest: security.preRequest,
      onChange: (key, value) => {
        if (key === 'secureDns') security.configureDns(value);
        if (key === 'phishing' && value) security.loadLists();
      },
    }); // le bloqueur se charge en arrière-plan
    passwords.init({ userData, isUi, getWin: activeWin, send: (ch, data, wc) => sendTo(wc, ch, data) });
    downloads.init({
      userData,
      isUi,
      broadcast: broadcastUi,
      getWin: activeWin,
      onDone: (d) => {
        if (d.state !== 'completed') return;
        if (isMac && app.dock) app.dock.downloadFinished(d.path); // la pile Téléchargements du Dock rebondit
        // Héon en arrière-plan : notification macOS
        if (!BrowserWindow.getFocusedWindow() && Notification.isSupported() && !d.private) {
          const n = new Notification({ title: T('Téléchargement terminé'), body: d.name, silent: false });
          n.on('click', () => shell.showItemInFolder(d.path));
          n.show();
        }
      },
    });
    // Dock : clic droit sur l'icône
    if (isMac && app.dock) {
      app.dock.setMenu(
        Menu.buildFromTemplate([
          { label: T('Nouvelle fenêtre'), click: () => createWindow() },
          { label: T('Nouvelle fenêtre de navigation privée'), click: () => createPrivateWindow() },
        ])
      );
    }
    extensions.init({
      isUi,
      getWin: activeWin,
      openTab: (url) => openInMain(url),
      parentFor: (wc) => hostWindowOf(wc),
      onInstalled: (wc, r) => sendTo(wc, 'ext:installed', { path: r.path, name: r.name }), // l'interface la mémorise
    });
    updater.init({ isUi, broadcast: broadcastUi });
    engine.init({ isUi, broadcast: broadcastUi, userData, channel: updater.channel() });
    setupSession(session.defaultSession);
    buildMenu();
    for (const p of (liveState && liveState.settings && liveState.settings.extensions) || []) {
      try {
        await loadExtension(p);
      } catch (e) {
        console.warn('extension', p, e.message);
      }
    }
    const argUrl = process.argv.slice(1).find((a) => /^https?:/i.test(a));
    if (argUrl) pendingUrls.push(argUrl);
    if (isMac && !app.isPackaged && app.dock) {
      try {
        app.dock.setIcon(path.join(__dirname, 'build', 'icon.png'));
      } catch (_) {
        /* pas d'icône en dev */
      }
    }
    await widevineReady();
    const w = createWindow();
    w.webContents.once('did-finish-load', () => {
      while (pendingUrls.length) handleExternalUrl(pendingUrls.shift());
    });
    app.on('activate', () => {
      if (!windows.size) createWindow();
      else if (alive(activeWin())) activeWin().show();
    });
  });
}

app.on('window-all-closed', () => {
  if (!isMac) app.quit();
});
