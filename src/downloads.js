// Héon — téléchargements (process principal)
// Liste (progression, pause, annulation, ouverture), mise en quarantaine macOS des fichiers reçus
// (Gatekeeper les vérifie à l'ouverture) et confirmation avant d'ouvrir un programme.
const { T } = require('./i18n.js');
const { app, ipcMain, shell, dialog, BrowserWindow } = require('electron');
const path = require('path');
const fs = require('fs');
const crypto = require('crypto');
const { execFile } = require('child_process');

const DANGEROUS = /\.(app|pkg|mpkg|dmg|command|sh|bash|zsh|tool|terminal|scpt|scptd|applescript|workflow|jar|py|pl|rb|exe|msi|bat|cmd|ps1|vbs|js|jse|wsf|lnk|scr|iso|webloc|inetloc|fileloc)$/i;
const MAX = 200;

let dataDir = null;
let isUi = () => false;
let broadcast = () => {};
let getWin = () => null;
let list = []; // { id, name, path, url, state, received, total, start, end, paused, private }
const items = new Map(); // id -> DownloadItem en cours

const file = () => path.join(dataDir, 'downloads.json');
function load() {
  try {
    const l = JSON.parse(fs.readFileSync(file(), 'utf8'));
    // un téléchargement « en cours » au moment de quitter est forcément interrompu
    list = (Array.isArray(l) ? l : []).map((d) => (d.state === 'progressing' ? { ...d, state: 'interrupted' } : d));
  } catch (_) {
    list = [];
  }
}
let saveT;
function save() {
  clearTimeout(saveT);
  saveT = setTimeout(() => {
    try {
      fs.mkdirSync(dataDir, { recursive: true });
      fs.writeFileSync(file() + '.tmp', JSON.stringify(list.filter((d) => !d.private).slice(0, MAX)));
      fs.renameSync(file() + '.tmp', file());
    } catch (e) {
      console.error('downloads: save failed', e);
    }
  }, 400);
}

function uniquePath(dir, name) {
  const safeName = String(name || 'telechargement').replace(/[/\\:]/g, '_').replace(/^\.+/, '') || 'telechargement';
  const ext = path.extname(safeName);
  const base = path.basename(safeName, ext);
  let p = path.join(dir, safeName);
  for (let i = 1; fs.existsSync(p); i++) p = path.join(dir, `${base} (${i})${ext}`);
  return p;
}

// Marque le fichier comme venant d'Internet : macOS (Gatekeeper) le vérifiera avant ouverture
function quarantine(p, url) {
  if (process.platform !== 'darwin') return;
  const flags = '0081';
  const ts = Math.floor(Date.now() / 1000).toString(16);
  execFile('/usr/bin/xattr', ['-p', 'com.apple.quarantine', p], (err) => {
    if (!err) return; // déjà marqué par Chromium
    execFile('/usr/bin/xattr', ['-w', 'com.apple.quarantine', `${flags};${ts};Héon;${crypto.randomUUID().toUpperCase()}`, p], () => {});
  });
  // provenance (affichée par Finder › Lire les informations)
  if (url && /^https?:/i.test(url)) execFile('/usr/bin/xattr', ['-w', T('com.apple.metadata:kMDItemWhereFroms'), url, p], () => {});
}

let progressT = 0;
function push(now) {
  const send = () => {
    progressT = 0;
    broadcast('downloads:update', snapshot());
    const active = list.filter((d) => d.state === 'progressing' && d.total > 0);
    const received = active.reduce((s, d) => s + d.received, 0);
    const total = active.reduce((s, d) => s + d.total, 0);
    for (const w of BrowserWindow.getAllWindows()) if (!w.isDestroyed()) w.setProgressBar(active.length ? received / total : -1);
  };
  if (now) {
    clearTimeout(progressT);
    send();
  } else if (!progressT) progressT = setTimeout(send, 250);
}

function snapshot() {
  return list.slice(0, MAX).map((d) => ({ ...d, exists: d.state !== 'completed' || fs.existsSync(d.path) }));
}

function attach(ses) {
  ses.on('will-download', (_e, item) => {
    const target = uniquePath(app.getPath('downloads'), item.getFilename());
    item.setSavePath(target);
    const id = crypto.randomUUID();
    const d = {
      id,
      name: path.basename(target),
      path: target,
      url: item.getURL(),
      state: 'progressing',
      received: 0,
      total: item.getTotalBytes(),
      start: Date.now(),
      paused: false,
      private: !ses.isPersistent(),
    };
    list.unshift(d);
    items.set(id, item);
    broadcast('downloads:started', { id, name: d.name });
    push(true);
    item.on('updated', (_ev, state) => {
      d.received = item.getReceivedBytes();
      d.total = item.getTotalBytes();
      d.paused = item.isPaused();
      if (state === 'interrupted') d.state = 'interrupted';
      push(false);
    });
    item.once('done', (_ev, state) => {
      items.delete(id);
      d.state = state; // completed | cancelled | interrupted
      d.received = item.getReceivedBytes();
      d.end = Date.now();
      if (state === 'completed') quarantine(d.path, d.url);
      broadcast('downloads:done', { id, name: d.name, state, path: d.path });
      try {
        onDone(d);
      } catch (_) {
        /* Dock / notification indisponibles */
      }
      push(true);
      save();
    });
    save();
  });
}

async function openFile(d) {
  if (!fs.existsSync(d.path)) return { error: T('Fichier introuvable (déplacé ou supprimé ?)') };
  if (DANGEROUS.test(d.path)) {
    const r = await dialog.showMessageBox(getWin(), {
      type: 'warning',
      buttons: [T('Annuler'), T('Ouvrir quand même')],
      defaultId: 0,
      cancelId: 0,
      message: T`« ${d.name} » est un programme ou un script.`,
      detail: T`Il vient de ${hostOf(d.url) || 'Internet'}. N’ouvre-le que si tu as confiance en ce site : un programme peut modifier ton Mac.`,
    });
    if (r.response !== 1) return { cancelled: true };
  }
  const err = await shell.openPath(d.path);
  return err ? { error: err } : { ok: true };
}
const hostOf = (u) => {
  try {
    return new URL(u).hostname;
  } catch (_) {
    return '';
  }
};

function setupIpc() {
  const find = (id) => list.find((d) => d.id === id);
  ipcMain.handle('downloads:list', (e) => (isUi(e) ? snapshot() : null));
  ipcMain.handle('downloads:open', (e, id) => (isUi(e) && find(id) ? openFile(find(id)) : null));
  ipcMain.handle('downloads:reveal', (e, id) => {
    const d = isUi(e) && find(id);
    if (d && fs.existsSync(d.path)) shell.showItemInFolder(d.path);
    else if (d) shell.openPath(path.dirname(d.path));
    return !!d;
  });
  ipcMain.handle('downloads:action', (e, id, action) => {
    if (!isUi(e)) return false;
    const item = items.get(id);
    if (item) {
      if (action === 'pause' && item.canResume()) item.pause();
      else if (action === 'resume' && item.canResume()) item.resume();
      else if (action === 'cancel') item.cancel();
    }
    if (action === 'remove') {
      if (item) item.cancel();
      list = list.filter((d) => d.id !== id);
      save();
    }
    push(true);
    return true;
  });
  // Quick Look (barre d'espace dans le Finder)
  ipcMain.handle('downloads:quicklook', (e, id) => {
    const d = isUi(e) && find(id);
    if (!d || !fs.existsSync(d.path)) return false;
    const w = BrowserWindow.fromWebContents(e.sender);
    if (w) w.previewFile(d.path, d.name);
    return true;
  });
  ipcMain.handle('downloads:clear', (e) => {
    if (!isUi(e)) return false;
    list = list.filter((d) => d.state === 'progressing');
    save();
    push(true);
    return true;
  });
}

let onDone = () => {};
function init(opts) {
  dataDir = opts.userData;
  isUi = opts.isUi;
  if (opts.onDone) onDone = opts.onDone;
  broadcast = opts.broadcast;
  getWin = opts.getWin;
  load();
  setupIpc();
}

module.exports = { init, attach, uniquePath, DANGEROUS };
