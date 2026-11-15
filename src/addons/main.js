// Héon — addons (process principal)
// Bloqueur de pubs (Ghostery, listes EasyList/EasyPrivacy) + scripts injectés dans les pages
// (vitesse vidéo, YouTube sans miniatures / sans Shorts, Voiranime+).
// La config vit dans <userData>/addons.json ; l'UI de Héon la lit/modifie via IPC.
const { ipcMain, net, webContents } = require('electron');
const path = require('path');
const fs = require('fs');
const crypto = require('crypto');

const DEFAULTS = {
  adblock: true,
  videoSpeed: true,
  ytNoThumbs: true,
  ytNoShorts: true,
  voiranime: true,
  autoPip: true,
  // sécurité (src/security.js)
  httpsOnly: true,
  cleanLinks: true,
  phishing: true,
  secureDns: true,
};
const ENGINE_MAX_AGE = 3 * 24 * 3600 * 1000;

let dataDir = null;
let store = { enabled: { ...DEFAULTS }, speeds: {}, adblockAllow: [], boosts: {}, dark: { all: false, sites: {} } };
let blocker = null;
let loading = null;
const attached = new WeakSet();
let ipcReady = false;
let preRequest = null; // fourni par main.js (src/security.js)

// ---------- stockage ----------
const file = (n) => path.join(dataDir, n);
function load() {
  try {
    const s = JSON.parse(fs.readFileSync(file('addons.json'), 'utf8'));
    store = {
      enabled: { ...DEFAULTS, ...(s.enabled || {}) },
      speeds: s.speeds && typeof s.speeds === 'object' ? s.speeds : {},
      adblockAllow: Array.isArray(s.adblockAllow) ? s.adblockAllow : [],
      boosts: s.boosts && typeof s.boosts === 'object' ? s.boosts : {},
      dark: { all: !!(s.dark && s.dark.all), sites: s.dark && s.dark.sites && typeof s.dark.sites === 'object' ? s.dark.sites : {} },
    };
  } catch (_) {
    /* premier lancement */
  }
}
let saveT;
function save() {
  clearTimeout(saveT);
  saveT = setTimeout(() => {
    try {
      fs.mkdirSync(dataDir, { recursive: true });
      fs.writeFileSync(file('addons.json.tmp'), JSON.stringify(store));
      fs.renameSync(file('addons.json.tmp'), file('addons.json'));
    } catch (e) {
      console.error('addons: save failed', e);
    }
  }, 300);
}

// ---------- helpers ----------
const hostOf = (u) => {
  try {
    return new URL(u).hostname.replace(/^www\./, '');
  } catch (_) {
    return '';
  }
};
// "m.youtube.com" est couvert par "youtube.com" dans la liste
const isAllowed = (host) => !!host && store.adblockAllow.some((h) => host === h || host.endsWith('.' + h));
const urlOf = (wc) => {
  try {
    return wc && !wc.isDestroyed() ? wc.getURL() : '';
  } catch (_) {
    return '';
  }
};
const topHostOf = (wc) => hostOf(urlOf(wc));
// Seulement pour les pages web : jamais pour l'interface de Héon (file://) ni les requêtes sans onglet.
const blocking = (wc) => {
  if (!store.enabled.adblock || !blocker) return false;
  const u = urlOf(wc);
  // jamais sur la page de connexion Google : rien ne doit gêner ni toucher l'identification
  return /^https?:/i.test(u) && !/^https:\/\/accounts\.google\.com\//i.test(u) && !isAllowed(hostOf(u));
};

// Boost du site : réglé pour l'hôte exact ou un domaine parent (« youtube.com » couvre « m.youtube.com »)
function boostFor(host) {
  const h = (host || '').replace(/^www\./, '');
  let best = null;
  for (const [k, b] of Object.entries(store.boosts)) if ((h === k || h.endsWith('.' + k)) && (!best || k.length > best.k.length)) best = { k, b };
  return best ? best.b : null;
}

// Config envoyée aux pages (pas tout le store : juste ce qui sert)
const mediaHeld = new Set(); // ids des webContents dont les médias attendent l'affichage
function pageConfig(topHost) {
  const h = (topHost || '').replace(/^www\./, '');
  return { ...store.enabled, speed: store.speeds[h] || 1, boost: boostFor(h), dark: darkFor(h), lang: require('../i18n.js').lang() };
}
// Mode sombre des sites : réglage du site (ou de son domaine parent), sinon le réglage global
function darkSiteRule(host) {
  const h = (host || '').replace(/^www\./, '').toLowerCase();
  let best = null;
  for (const [k, v] of Object.entries(store.dark.sites)) if ((h === k || h.endsWith('.' + k)) && (!best || k.length > best.k.length)) best = { k, v: !!v };
  return best;
}
function darkFor(host) {
  const r = darkSiteRule(host);
  return r ? r.v : !!store.dark.all;
}

function broadcast() {
  for (const wc of webContents.getAllWebContents()) {
    if (wc.isDestroyed() || !/^https?:/i.test(wc.getURL())) continue;
    const cfg = pageConfig(topHostOf(wc));
    try {
      for (const f of wc.mainFrame.framesInSubtree) {
        try {
          f.send('arco-addons:update', cfg);
        } catch (_) {
          /* frame en cours de destruction */
        }
      }
    } catch (_) {
      /* idem */
    }
  }
}

// ---------- image dans l'image ----------
// Exécuté dans chaque frame (les lecteurs sont souvent dans une iframe) avec un geste utilisateur,
// sans quoi Chromium refuse requestPictureInPicture.
const PIP_ENTER = `(() => {
  if (document.pictureInPictureElement) return true;
  const v = [...document.querySelectorAll('video')]
    .filter((x) => !x.paused && !x.ended && x.readyState > 2 && x.offsetWidth * x.offsetHeight > 20000 && !x.disablePictureInPicture)
    .sort((a, b) => b.offsetWidth * b.offsetHeight - a.offsetWidth * a.offsetHeight)[0];
  if (!v) return false;
  v.requestPictureInPicture().catch(() => {});
  return true;
})()`;
const PIP_EXIT = `document.pictureInPictureElement ? (document.exitPictureInPicture().catch(() => {}), true) : false`;
async function pip(wcId, enter) {
  const wc = webContents.fromId(wcId);
  if (!wc || wc.isDestroyed()) return false;
  let any = false;
  for (const f of wc.mainFrame.framesInSubtree) {
    try {
      if (await f.executeJavaScript(enter ? PIP_ENTER : PIP_EXIT, true)) {
        any = true;
        if (enter) break;
      }
    } catch (_) {
      /* frame détruite ou bloquée */
    }
  }
  return any;
}

// ---------- bloqueur ----------
function loadBlocker() {
  if (loading) return loading;
  const { ElectronBlocker } = require('@ghostery/adblocker-electron');
  const bin = file('adblock-engine.bin');
  let fresh = false;
  try {
    const st = fs.statSync(bin);
    blocker = ElectronBlocker.deserialize(new Uint8Array(fs.readFileSync(bin)));
    fresh = Date.now() - st.mtimeMs < ENGINE_MAX_AGE;
  } catch (_) {
    blocker = null; // pas de cache ou format périmé
  }
  if (fresh) return (loading = Promise.resolve(blocker));
  loading = ElectronBlocker.fromPrebuiltAdsAndTracking((u, o) => net.fetch(u, o))
    .then((b) => {
      blocker = b;
      try {
        fs.mkdirSync(dataDir, { recursive: true });
        fs.writeFileSync(bin, b.serialize());
      } catch (e) {
        console.warn('addons: cache bloqueur non écrit', e.message);
      }
      return b;
    })
    .catch((e) => {
      console.warn('addons: listes de blocage indisponibles', e.message);
      return blocker; // on garde l'ancien cache s'il existe
    })
    .finally(() => {
      loading = null;
    });
  return loading;
}

// Ghostery injecte styles et scriptlets via event.sender (= la page principale), même quand
// la demande vient d'une iframe, et ne rattrape pas les échecs (promesses rejetées).
// On lui passe un "event" qui vise la bonne frame et absorbe les erreurs.
function frameTarget(e) {
  const wc = e.sender;
  const frame = e.senderFrame;
  const isMain = !frame || frame === wc.mainFrame;
  const run = (raw) => {
    // Un même script (anti-pub de YouTube…) ne doit tourner qu'une fois par page : injecté deux fois,
    // il redéclare ses variables (« already declared ») et s'enroule sur lui-même (pile saturée).
    const key = '__arco_s_' + crypto.createHash('sha1').update(raw).digest('hex').slice(0, 16);
    const code = `(() => { if (window[${JSON.stringify(key)}]) return; Object.defineProperty(window, ${JSON.stringify(key)}, { value: 1 });\n${raw}\n})();`;
    try {
      const p = isMain ? wc.executeJavaScript(code, true) : frame.executeJavaScript(code, true);
      if (p && p.catch) p.catch(() => {});
    } catch (_) {
      /* frame détruite */
    }
  };
  return {
    frameId: e.frameId,
    processId: e.processId,
    sender: {
      insertCSS: (css, opts) => {
        if (isMain) return wc.insertCSS(css, opts).catch(() => {});
        // pas d'insertCSS par frame dans Electron : on passe par une balise <style>
        run(`(()=>{const s=document.createElement('style');s.textContent=${JSON.stringify(css)};(document.head||document.documentElement).appendChild(s)})()`);
      },
      executeJavaScript: (code) => run(code),
    },
  };
}

function setupIpc() {
  if (ipcReady) return;
  ipcReady = true;

  // Appelés par le preload de Ghostery (filtres cosmétiques)
  ipcMain.handle('@ghostery/adblocker/inject-cosmetic-filters', (e, url, msg) => {
    if (!blocking(e.sender)) return;
    return blocker.onInjectCosmeticFilters(frameTarget(e), url, msg);
  });
  ipcMain.handle('@ghostery/adblocker/is-mutation-observer-enabled', (e) => !!(blocking(e.sender) && blocker.config.enableMutationObserver));

  // Appelés par src/addons/page.js
  ipcMain.on('arco-addons:config', (e, topHost) => {
    const c = pageConfig(typeof topHost === 'string' ? topHost : topHostOf(e.sender));
    e.returnValue = mediaHeld.has(e.sender.id) ? { ...c, mediaHold: true } : c;
  });
  ipcMain.on('arco-addons:speed', (_e, topHost, rate) => {
    const h = String(topHost || '').replace(/^www\./, '');
    const r = Number(rate);
    if (!h || !(r >= 0.1 && r <= 16)) return;
    if (r === 1) delete store.speeds[h];
    else store.speeds[h] = Math.round(r * 100) / 100;
    save();
  });

  // Appelés par l'UI de Héon uniquement (fenêtre principale, page locale)
  const fromArco = (e) => uiCheck(e);
  ipcMain.handle('arco-addons:get', (e) => (fromArco(e) ? snapshot() : null));
  ipcMain.handle('arco-addons:set', (e, key, value) => {
    if (!fromArco(e) || !(key in DEFAULTS)) return null;
    store.enabled[key] = !!value;
    save();
    if (key === 'adblock' && value && !blocker) loadBlocker();
    if (onChange) onChange(key, !!value);
    broadcast();
    return snapshot();
  });
  ipcMain.handle('arco-addons:allow', (e, host, allow) => {
    if (!fromArco(e)) return null;
    setAllowed(host, allow);
    return snapshot();
  });
  ipcMain.handle('arco-addons:dark-get', (e, host) => {
    if (!fromArco(e)) return null;
    const r = darkSiteRule(host);
    return { all: !!store.dark.all, site: r ? r.v : null, on: darkFor(host) };
  });
  // value : true / false (règle pour ce site) ou null (suivre le réglage global)
  ipcMain.handle('arco-addons:dark-set', (e, host, value) => {
    if (!fromArco(e)) return null;
    const h = String(host || '').replace(/^www\./, '').toLowerCase();
    if (!h || h.length > 253) return null;
    if (value === null || value === !!store.dark.all) delete store.dark.sites[h];
    else store.dark.sites[h] = !!value;
    save();
    broadcast();
    return darkFor(h);
  });
  ipcMain.handle('arco-addons:dark-all', (e, on) => {
    if (!fromArco(e)) return null;
    store.dark.all = !!on;
    // les exceptions qui disaient la même chose que le réglage global ne servent plus
    for (const [k, v] of Object.entries(store.dark.sites)) if (!!v === store.dark.all) delete store.dark.sites[k];
    save();
    broadcast();
    return store.dark.all;
  });
  ipcMain.handle('arco-addons:boost-get', (e, host) => {
    if (!fromArco(e)) return null;
    const h = String(host || '').replace(/^www\./, '').toLowerCase();
    return store.boosts[h] || { css: '', js: '', enabled: true };
  });
  ipcMain.handle('arco-addons:boost-set', (e, host, boost) => {
    if (!fromArco(e)) return null;
    const h = String(host || '').replace(/^www\./, '').toLowerCase();
    if (!h) return null;
    const css = String((boost && boost.css) || '').slice(0, 200000);
    const js = String((boost && boost.js) || '').slice(0, 200000);
    if (!css.trim() && !js.trim()) delete store.boosts[h];
    else store.boosts[h] = { css, js, enabled: !boost || boost.enabled !== false, updated: Date.now() };
    save();
    broadcast(); // le CSS s'applique tout de suite ; le JS au prochain chargement
    return snapshot();
  });
  // Onglet ouvert en arrière-plan (⌘+clic, survol…) : ses vidéos et sons attendent qu'on l'affiche.
  // La page (et chacune de ses iframes) le demande au démarrage ; si elle tourne déjà, on la prévient.
  ipcMain.on('arco-addons:media-hold', (e, wcId, on) => {
    if (!fromArco(e)) return;
    const wc = webContents.fromId(Number(wcId));
    if (!wc || wc.isDestroyed() || wc.hostWebContents !== e.sender) return;
    if (on) {
      if (!mediaHeld.has(wc.id)) wc.once('destroyed', () => mediaHeld.delete(wc.id));
      mediaHeld.add(wc.id);
    } else mediaHeld.delete(wc.id);
    try {
      for (const f of wc.mainFrame.framesInSubtree) f.send('arco-media:hold', !!on);
    } catch (_) {
      /* page en cours de fermeture */
    }
  });
  ipcMain.handle('arco-addons:pip', (e, wcId, enter) => (fromArco(e) && store.enabled.autoPip ? pip(Number(wcId), !!enter) : false));
}

function setAllowed(host, allow) {
  const h = String(host || '').replace(/^www\./, '').toLowerCase();
  if (!h) return;
  store.adblockAllow = store.adblockAllow.filter((x) => x !== h);
  if (allow) store.adblockAllow.push(h);
  save();
}

function snapshot() {
  return { enabled: { ...store.enabled }, adblockAllow: [...store.adblockAllow], adblockReady: !!blocker, speeds: { ...store.speeds }, boosts: Object.keys(store.boosts).sort() };
}

// ---------- sessions ----------
function attachSession(ses) {
  if (!ses || attached.has(ses)) return;
  attached.add(ses);
  ses.registerPreloadScript({ type: 'frame', id: 'arco-addons', filePath: path.join(__dirname, 'page.js') });
  try {
    ses.registerPreloadScript({ type: 'frame', id: 'arco-adblock', filePath: require.resolve('@ghostery/adblocker-electron-preload') });
  } catch (e) {
    console.warn('addons: preload Ghostery introuvable', e.message);
  }
  // Un seul écouteur par événement et par session dans Electron : on fait le tri ici.
  // D'abord la sécurité (HTTPS, sites dangereux, liens nettoyés), puis le bloqueur de pubs.
  ses.webRequest.onBeforeRequest({ urls: ['<all_urls>'] }, (details, cb) => {
    let pre = null;
    try {
      pre = preRequest && preRequest(details);
    } catch (e) {
      console.warn('addons: preRequest', e.message);
    }
    if (pre) return cb(pre);
    if (!blocking(details.webContents)) return cb({});
    blocker.onBeforeRequest(details, cb);
  });
  ses.webRequest.onHeadersReceived({ urls: ['<all_urls>'] }, (details, cb) => {
    if (!blocking(details.webContents)) return cb({});
    blocker.onHeadersReceived(details, cb);
  });
}

// opts : { userData, sessions?, overrides? }
// Retourne une promesse résolue quand le bloqueur est prêt (à ne pas attendre au démarrage :
// au tout premier lancement, le téléchargement des listes prend quelques secondes).
let onChange = null;
let uiCheck = (e) => e.sender.getType() === 'window' && /^file:/i.test(e.sender.getURL());
function init(opts) {
  dataDir = opts.userData;
  if (opts.isUi) uiCheck = opts.isUi;
  preRequest = opts.preRequest || null;
  onChange = opts.onChange || null;
  load();
  if (opts.overrides) Object.assign(store.enabled, opts.overrides);
  setupIpc();
  for (const s of opts.sessions || []) attachSession(s);
  return store.enabled.adblock ? loadBlocker() : Promise.resolve(null);
}

module.exports = { init, refresh: () => broadcast(), attachSession, isAllowed: (h) => isAllowed(String(h || '').replace(/^www\./, '')), setAllowed, snapshot, hostOf, flags: () => store.enabled };
