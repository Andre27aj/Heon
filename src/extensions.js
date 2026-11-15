// Héon — extensions Chrome (process principal)
// Liste, fenêtre de l'extension (le « popup » de la barre d'outils de Chrome), installation depuis le
// Chrome Web Store (téléchargement du .crx chez Google, vérification de l'en-tête, décompression) et retrait.
// Électron ne gère qu'une partie de l'API des extensions : certaines ne fonctionneront pas entièrement.
const { T } = require('./i18n.js');
const { app, ipcMain, session, net, BrowserWindow, dialog, nativeImage } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');
const { execFileSync } = require('child_process');

let isUi = () => false;
let getWin = () => null;
let openTab = () => {};
let popup = null;

const api = () => {
  const ses = session.defaultSession;
  return ses.extensions && typeof ses.extensions.getAllExtensions === 'function' ? ses.extensions : ses;
};
const extDir = () => path.join(app.getPath('userData'), 'extensions');

function iconOf(ext) {
  const m = ext.manifest || {};
  const icons = (m.action && m.action.default_icon) || (m.browser_action && m.browser_action.default_icon) || m.icons || {};
  const rel = typeof icons === 'string' ? icons : icons['32'] || icons['48'] || icons['38'] || icons['16'] || icons['128'] || Object.values(icons)[0];
  if (!rel) return '';
  try {
    const img = nativeImage.createFromPath(path.join(ext.path, rel));
    return img.isEmpty() ? '' : img.resize({ width: 32, height: 32 }).toDataURL();
  } catch (_) {
    return '';
  }
}
function popupOf(ext) {
  const m = ext.manifest || {};
  return (m.action && m.action.default_popup) || (m.browser_action && m.browser_action.default_popup) || (m.page_action && m.page_action.default_popup) || '';
}
function list() {
  return api()
    .getAllExtensions()
    .filter((e) => e.id !== 'mhjfbmdgcfjbbpaeojofohoefgiehjai') // lecteur PDF intégré
    .map((e) => ({ id: e.id, name: e.name, version: e.version, path: e.path, icon: iconOf(e), popup: !!popupOf(e) }));
}

// Fenêtre de l'extension, ancrée sous le bouton
function openPopup(id, anchor, parent) {
  const ext = api().getExtension(id);
  if (!ext) return false;
  const page = popupOf(ext);
  if (!page) return false;
  if (popup && !popup.isDestroyed()) popup.close();
  popup = new BrowserWindow({
    width: 360,
    height: 480,
    x: Math.round(anchor.x),
    y: Math.round(anchor.y),
    parent,
    frame: false,
    resizable: false,
    show: false,
    roundedCorners: true,
    hasShadow: true,
    fullscreenable: false,
    webPreferences: { session: session.defaultSession, sandbox: true, contextIsolation: true, nodeIntegration: false },
  });
  const p = popup;
  p.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https?:/i.test(url)) openTab(url);
    return { action: 'deny' };
  });
  p.on('blur', () => setTimeout(() => !p.isDestroyed() && !p.webContents.isDevToolsOpened() && p.close(), 120));
  p.webContents.on('did-finish-load', async () => {
    // taille du contenu, comme dans Chrome (bornée à 800×600)
    try {
      const s = await p.webContents.executeJavaScript('({ w: Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0), h: Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0) })');
      p.setContentSize(Math.min(800, Math.max(200, s.w || 360)), Math.min(600, Math.max(60, s.h || 480)));
    } catch (_) {
      /* taille par défaut */
    }
    if (!p.isDestroyed()) p.show();
  });
  p.loadURL(`chrome-extension://${id}/${page.replace(/^\//, '')}`).catch(() => !p.isDestroyed() && p.show());
  return true;
}

// ---------- Chrome Web Store ----------
const PERM_LABELS = {
  tabs: T('voir tes onglets et les sites visités'),
  history: T('lire et modifier ton historique'),
  cookies: T('lire et modifier les cookies'),
  webRequest: T('observer ton trafic web'),
  webRequestBlocking: T('bloquer ou modifier ton trafic web'),
  declarativeNetRequest: T('bloquer ou modifier des requêtes'),
  clipboardRead: 'lire ton presse-papiers',
  downloads: T('gérer tes téléchargements'),
  management: T('gérer tes extensions'),
  nativeMessaging: T('communiquer avec des programmes de ton Mac'),
  debugger: T('contrôler complètement les pages (débogueur)'),
  proxy: T('changer ta connexion (proxy)'),
  privacy: T('changer tes réglages de confidentialité'),
  scripting: T('injecter du code dans les pages'),
};
function describePermissions(m) {
  const out = [];
  const hosts = [...(m.host_permissions || []), ...(m.permissions || []).filter((p) => /[:*/]/.test(p))];
  const cs = (m.content_scripts || []).flatMap((c) => c.matches || []);
  const all = [...hosts, ...cs];
  if (all.some((h) => /<all_urls>|^\*:\/\/\*\/|^https?:\/\/\*\//.test(h))) out.push(T('lire et modifier tout ce que tu fais sur tous les sites'));
  else if (all.length) out.push(T`lire et modifier tes données sur : ${[...new Set(all.map((h) => h.replace(/^\*?:?\/\/|\/.*$/g, '')))].slice(0, 5).join(', ')}`);
  for (const p of m.permissions || []) if (PERM_LABELS[p]) out.push(PERM_LABELS[p]);
  return [...new Set(out)];
}

// Nom traduit (« __MSG_appName__ ») : français, sinon langue par défaut de l'extension, sinon anglais
function localizedName(m, dir) {
  const raw = m.name || '';
  const key = /^__MSG_(.+)__$/.exec(raw);
  if (!key) return raw;
  for (const loc of ['fr', T('fr_FR'), m.default_locale, 'en', T('en_US')].filter(Boolean)) {
    try {
      const msgs = JSON.parse(fs.readFileSync(path.join(dir, '_locales', loc, 'messages.json'), 'utf8'));
      const hit = Object.entries(msgs).find(([k]) => k.toLowerCase() === key[1].toLowerCase());
      if (hit && hit[1].message) return hit[1].message;
    } catch (_) {
      /* langue absente */
    }
  }
  return '';
}

function crxToZip(buf) {
  if (buf.length < 16 || buf.toString('latin1', 0, 4) !== 'Cr24') throw new Error(T('Fichier CRX invalide'));
  const version = buf.readUInt32LE(4);
  if (version === 3) return buf.subarray(12 + buf.readUInt32LE(8));
  if (version === 2) return buf.subarray(16 + buf.readUInt32LE(8) + buf.readUInt32LE(12));
  throw new Error(T('Version CRX inconnue'));
}

async function installFromStore(input, parent) {
  const m = /([a-p]{32})/.exec(String(input || ''));
  if (!m) return { error: T('Lien du Chrome Web Store ou identifiant introuvable.') };
  const id = m[1];
  const url = `https://clients2.google.com/service/update2/crx?response=redirect&prodversion=${process.versions.chrome}&acceptformat=crx2,crx3&x=id%3D${id}%26installsource%3Dondemand%26uc`;
  const r = await net.fetch(url);
  if (!r.ok) return { error: T`Téléchargement impossible (${r.status}).` };
  const zip = crxToZip(Buffer.from(await r.arrayBuffer()));
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'arco-ext-'));
  const zipFile = path.join(tmp, 'ext.zip');
  const out = path.join(tmp, 'ext');
  try {
    fs.writeFileSync(zipFile, zip);
    execFileSync('/usr/bin/ditto', ['-x', '-k', zipFile, out]);
    fs.rmSync(path.join(out, '_metadata'), { recursive: true, force: true }); // signature Chrome, inutile ici
    const manifest = JSON.parse(fs.readFileSync(path.join(out, 'manifest.json'), 'utf8'));
    const name = localizedName(manifest, out) || id;
    const perms = describePermissions(manifest);
    const ok = await dialog.showMessageBox(parent, {
      type: 'question',
      buttons: [T('Annuler'), T('Installer')],
      defaultId: 1,
      cancelId: 0,
      message: T`Installer « ${name} » ?`,
      detail: perms.length ? T`Cette extension pourra :\n• ${perms.join('\n• ')}` : T('Cette extension ne demande pas de permission particulière.'),
    });
    if (ok.response !== 1) return { error: 'cancel' };
    const dest = path.join(extDir(), id);
    fs.rmSync(dest, { recursive: true, force: true });
    fs.mkdirSync(extDir(), { recursive: true });
    fs.cpSync(out, dest, { recursive: true });
    const ext = await api().loadExtension(dest, { allowFileAccess: false });
    return { path: dest, name: ext.name, id: ext.id };
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
}

function setupIpc() {
  ipcMain.handle('ext:list', (e) => (isUi(e) ? list() : null));
  ipcMain.handle('ext:popup', (e, id, anchor) => (isUi(e) ? openPopup(String(id), anchor || { x: 100, y: 100 }, BrowserWindow.fromWebContents(e.sender)) : false));
  ipcMain.handle('ext:install-store', async (e, input) => {
    if (!isUi(e)) return null;
    try {
      return await installFromStore(input, BrowserWindow.fromWebContents(e.sender));
    } catch (err) {
      return { error: err.message || String(err) };
    }
  });
  // Bouton « Ajouter à Héon » sur les pages du Chrome Web Store (injecté par src/addons/page.js).
  // Accepté seulement depuis la page principale de chromewebstore.google.com, pour l'extension affichée ;
  // l'installation demande de toute façon une confirmation avec la liste des permissions.
  ipcMain.handle('ext:install-from-store-page', async (e, id) => {
    const frame = e.senderFrame;
    let u = null;
    try {
      u = new URL(frame.url);
    } catch (_) {
      return { error: 'page inconnue' };
    }
    if (e.sender.getType() !== 'webview' || frame !== e.sender.mainFrame || u.protocol !== 'https:' || u.hostname !== 'chromewebstore.google.com') return { error: T('refusé') };
    if (!/^[a-p]{32}$/.test(String(id)) || !u.pathname.includes(id)) return { error: T('refusé') };
    try {
      const r = await installFromStore(id, parentFor(e.sender));
      if (r && r.path) onInstalled(e.sender, r);
      return r;
    } catch (err) {
      return { error: err.message || String(err) };
    }
  });
  ipcMain.handle('ext:remove', (e, id) => {
    if (!isUi(e)) return null;
    const ext = api().getExtension(String(id));
    if (!ext) return { error: 'introuvable' };
    api().removeExtension(ext.id);
    // dossier supprimé seulement s'il a été installé par Héon
    if (ext.path.startsWith(extDir() + path.sep)) fs.rmSync(ext.path, { recursive: true, force: true });
    return { path: ext.path };
  });
}

let parentFor = () => null;
let onInstalled = () => {};
function init(opts) {
  isUi = opts.isUi;
  getWin = opts.getWin;
  openTab = opts.openTab;
  if (opts.parentFor) parentFor = opts.parentFor;
  if (opts.onInstalled) onInstalled = opts.onInstalled;
  setupIpc();
}

module.exports = { init, crxToZip, describePermissions };
