// Héon — gestionnaire de mots de passe (process principal)
// Chiffrés avec safeStorage (clé gardée dans le trousseau macOS), stockés dans passwords.json.
// Les pages (src/addons/page.js, monde isolé) ne reçoivent un mot de passe que pour l'origine
// réelle de la frame qui le demande (vérifiée ici, côté navigateur) et après un clic de l'utilisateur.
const { T } = require('./i18n.js');
const { app, ipcMain, safeStorage, systemPreferences, dialog, clipboard, shell } = require('electron');
const path = require('path');
const fs = require('fs');
const crypto = require('crypto');

let dataDir = null;
let getWin = () => null;
let sendUI = () => {};
let db = { entries: [], never: [] };
const pending = new Map(); // id -> { origin, username, password }

// ---------- stockage ----------
const file = () => path.join(dataDir, 'passwords.json');
function load() {
  try {
    const s = JSON.parse(fs.readFileSync(file(), 'utf8'));
    db = { entries: Array.isArray(s.entries) ? s.entries : [], never: Array.isArray(s.never) ? s.never : [] };
  } catch (_) {
    /* aucun mot de passe encore */
  }
}
function save() {
  try {
    fs.mkdirSync(dataDir, { recursive: true });
    fs.writeFileSync(file() + '.tmp', JSON.stringify(db), { mode: 0o600 });
    fs.renameSync(file() + '.tmp', file());
  } catch (e) {
    console.error('passwords: save failed', e);
  }
}
// API asynchrone (les méthodes synchrones disparaissent avec Electron 46). Même clé du trousseau
// « Arco Safe Storage » : les mots de passe chiffrés avant restent lisibles.
let availableP = null;
const available = () => (availableP ||= Promise.resolve(safeStorage.isAsyncEncryptionAvailable()).catch(() => false));
const enc = async (s) => (await safeStorage.encryptStringAsync(String(s))).toString('base64');
async function dec(b, entry) {
  try {
    const { result, shouldReEncrypt } = await safeStorage.decryptStringAsync(Buffer.from(b, 'base64'));
    if (shouldReEncrypt && entry) {
      entry.password = await enc(result);
      save();
    }
    return result;
  } catch (_) {
    return null;
  }
}

// ---------- origines ----------
let getDomain = (h) => h;
try {
  getDomain = require('tldts-experimental').getDomain; // dépendance du bloqueur
} catch (_) {
  /* repli : hôte exact */
}
function originOf(url) {
  try {
    const u = new URL(url);
    // https uniquement (et http local pour le développement)
    if (u.protocol === 'https:' || (u.protocol === 'http:' && /^(localhost|127\.0\.0\.1)$/.test(u.hostname))) return u.origin;
  } catch (_) {
    /* URL invalide */
  }
  return null;
}
const siteOf = (origin) => {
  try {
    const h = new URL(origin).hostname;
    return getDomain(h) || h;
  } catch (_) {
    return '';
  }
};
// Comptes proposés pour une origine : même origine d'abord, puis même site (login.x.com ↔ x.com)
function matches(origin) {
  const site = siteOf(origin);
  return db.entries
    .filter((e) => e.origin === origin || (site && siteOf(e.origin) === site))
    .sort((a, b) => (a.origin === origin ? 0 : 1) - (b.origin === origin ? 0 : 1) || (b.used || 0) - (a.used || 0));
}
const frameOrigin = (e) => originOf((e.senderFrame && e.senderFrame.url) || '');

// ---------- IPC pages ----------
function setupIpc() {
  // Liste des identifiants (jamais les mots de passe) pour la frame qui demande
  ipcMain.handle('pw:query', async (e) => {
    const origin = frameOrigin(e);
    if (!origin || !(await available())) return [];
    return matches(origin).map((x) => ({ id: x.id, username: x.username, site: new URL(x.origin).hostname }));
  });
  // Mot de passe d'un compte : uniquement si le compte correspond à l'origine de la frame
  ipcMain.handle('pw:fill', async (e, id) => {
    const origin = frameOrigin(e);
    if (!origin) return null;
    const x = matches(origin).find((m) => m.id === id);
    if (!x) return null;
    const password = await dec(x.password, x);
    if (password == null) return null;
    x.used = Date.now();
    save();
    return { username: x.username, password };
  });
  // Formulaire envoyé avec un mot de passe : proposer de l'enregistrer
  ipcMain.on('pw:captured', async (e, data) => {
    const origin = frameOrigin(e);
    if (!origin || !data || typeof data.password !== 'string' || !data.password || data.password.length > 512) return;
    const username = String(data.username || '').slice(0, 256);
    const priv = e.sender.session && !e.sender.session.isPersistent();
    if (!(await available())) return;
    // mot de passe fort proposé par Héon : enregistré d'office (sauf en navigation privée, où l'on demande)
    if (data.generated && !priv) {
      const r = await saveGenerated(origin, username, data.password);
      if (r) sendUI('pw:offer', { saved: true, host: hostOf(origin), username: r.username, update: r.updated }, e.sender);
      return;
    }
    if (priv && !data.generated) return; // espace privé : rien n'est gardé
    if (db.never.includes(origin)) return;
    const existing = db.entries.find((x) => x.origin === origin && x.username === username);
    if (existing && (await dec(existing.password, existing)) === data.password) return; // déjà connu
    for (const [k, p] of pending) if (p.origin === origin && p.username === username) pending.delete(k);
    const id = crypto.randomUUID();
    pending.set(id, { origin, username, password: data.password, generated: !!data.generated });
    setTimeout(() => pending.delete(id), 5 * 60e3);
    sendUI('pw:offer', { id, host: hostOf(origin), username, update: !!existing, generated: !!data.generated }, e.sender); // vers la fenêtre de cet onglet
  });

  // ---------- IPC interface de Héon ----------
  const fromArco = (e) => isUi(e);
  ipcMain.handle('pw:answer', async (e, id, answer) => {
    if (!fromArco(e)) return false;
    const p = pending.get(id);
    pending.delete(id);
    if (!p) return false;
    if (answer === 'never') {
      if (!db.never.includes(p.origin)) db.never.push(p.origin);
    } else if (answer === 'save') {
      const existing = db.entries.find((x) => x.origin === p.origin && x.username === p.username);
      const password = await enc(p.password);
      if (existing) Object.assign(existing, { password, updated: Date.now() });
      else db.entries.push({ id: crypto.randomUUID(), origin: p.origin, username: p.username, password, created: Date.now(), updated: Date.now() });
    }
    save();
    return true;
  });
  ipcMain.handle('pw:list', async (e) => {
    if (!fromArco(e)) return null;
    return {
      available: await available(),
      applePasswords: fs.existsSync(APPLE_PASSWORDS),
      entries: db.entries.map((x) => ({ id: x.id, host: hostOf(x.origin), origin: x.origin, username: x.username, updated: x.updated || x.created })).sort((a, b) => a.host.localeCompare(b.host)),
      never: [...db.never],
    };
  });
  // Afficher / copier : Touch ID (ou confirmation) d'abord
  ipcMain.handle('pw:reveal', async (e, id, copy) => {
    if (!fromArco(e)) return null;
    const x = db.entries.find((m) => m.id === id);
    if (!x) return null;
    if (!(await unlock(copy ? T('copier un mot de passe') : T('afficher un mot de passe')))) return { denied: true };
    const password = await dec(x.password, x);
    if (password == null) return null;
    if (copy) {
      clipboard.writeText(password);
      // efface le presse-papiers 60 s plus tard s'il contient toujours ce mot de passe
      setTimeout(() => clipboard.readText() === password && clipboard.writeText(''), 60e3);
      return { copied: true };
    }
    return { password };
  });
  ipcMain.handle('pw:delete', (e, id) => {
    if (!fromArco(e)) return false;
    db.entries = db.entries.filter((x) => x.id !== id);
    save();
    return true;
  });
  ipcMain.handle('pw:forget-never', (e, origin) => {
    if (!fromArco(e)) return false;
    db.never = db.never.filter((x) => x !== origin);
    save();
    return true;
  });
  ipcMain.handle('pw:import-csv', async (e, source) => {
    if (!fromArco(e)) return null;
    const apple = source === 'apple';
    const r = await dialog.showOpenDialog(getWin(), {
      title: apple ? T('Fichier exporté depuis l’app Mots de passe') : T('Fichier CSV exporté (Mots de passe d’Apple, Chrome, Firefox, Bitwarden, 1Password…)'),
      defaultPath: app.getPath('downloads'),
      properties: ['openFile'],
      filters: [{ name: 'CSV', extensions: ['csv'] }],
    });
    if (r.canceled || !r.filePaths[0]) return { error: 'cancel' };
    try {
      const res = await importCsv(fs.readFileSync(r.filePaths[0], 'utf8'));
      if (!res.error) plainFile = r.filePaths[0]; // fichier en clair : on proposera de le mettre à la corbeille
      return { ...res, file: path.basename(r.filePaths[0]) };
    } catch (err) {
      return { error: err.message };
    }
  });

  // Export au format de l'app Mots de passe d'Apple (Title,URL,Username,Password,Notes,OTPAuth),
  // que Mots de passe, Safari, Chrome, Firefox et Bitwarden savent tous importer.
  ipcMain.handle('pw:export-csv', async (e) => {
    if (!fromArco(e)) return null;
    if (!db.entries.length) return { error: T('Aucun mot de passe à exporter.') };
    if (!(await unlock(T('exporter tes mots de passe')))) return { error: 'cancel' };
    const r = await dialog.showSaveDialog(getWin(), {
      title: T('Exporter les mots de passe'),
      defaultPath: path.join(app.getPath('downloads'), T('Mots de passe Héon.csv')),
      filters: [{ name: 'CSV', extensions: ['csv'] }],
    });
    if (r.canceled || !r.filePath) return { error: 'cancel' };
    const rows = [['Title', 'URL', 'Username', 'Password', 'Notes', 'OTPAuth']];
    let skipped = 0;
    for (const x of db.entries) {
      const password = await dec(x.password, x);
      if (password == null) {
        skipped++;
        continue;
      }
      rows.push([`${hostOf(x.origin)} (${x.username || ''})`, x.origin + '/', x.username || '', password, '', '']);
    }
    try {
      fs.writeFileSync(r.filePath, toCsv(rows), { mode: 0o600 });
    } catch (err) {
      return { error: err.message };
    }
    plainFile = r.filePath;
    return { count: rows.length - 1, skipped, file: path.basename(r.filePath) };
  });

  // Met à la corbeille le dernier fichier en clair importé/exporté (jamais un autre chemin)
  ipcMain.handle('pw:trash-plain', async (e) => {
    if (!fromArco(e) || !plainFile) return false;
    const f = plainFile;
    plainFile = null;
    try {
      await shell.trashItem(f);
      return true;
    } catch (_) {
      return false;
    }
  });
  ipcMain.handle('pw:reveal-plain', (e) => {
    if (!fromArco(e) || !plainFile || !fs.existsSync(plainFile)) return false;
    shell.showItemInFolder(plainFile);
    return true;
  });

  ipcMain.handle('pw:open-apple', async (e) => {
    if (!fromArco(e)) return false;
    if (!fs.existsSync(APPLE_PASSWORDS)) return false;
    return !(await shell.openPath(APPLE_PASSWORDS));
  });
}

const APPLE_PASSWORDS = '/System/Applications/Passwords.app';

// Enregistre un mot de passe généré. Il est d'abord envoyé au moment où on l'utilise (identifiant
// parfois encore vide), puis à l'envoi du formulaire : on complète alors la même entrée au lieu d'en créer une 2e.
async function saveGenerated(origin, username, password) {
  const now = Date.now();
  for (const x of db.entries) {
    if (x.origin !== origin || !x.generated || now - (x.created || 0) > 30 * 60e3) continue;
    if ((await dec(x.password, x)) !== password) continue;
    if (username && x.username !== username) {
      // un compte du même nom existe déjà : son ancien mot de passe est remplacé
      const dup = db.entries.find((y) => y !== x && y.origin === origin && y.username === username);
      if (dup) db.entries = db.entries.filter((y) => y !== dup);
      x.username = username;
      x.updated = now;
      save();
      return { username, updated: !!dup };
    }
    return null; // rien de neuf
  }
  const enc_ = await enc(password);
  const existing = db.entries.find((x) => x.origin === origin && x.username === username);
  if (existing) Object.assign(existing, { password: enc_, updated: now, generated: true, created: now });
  else db.entries.push({ id: crypto.randomUUID(), origin, username, password: enc_, created: now, updated: now, generated: true });
  save();
  return { username, updated: !!existing };
}
let plainFile = null;

function toCsv(rows) {
  const cell = (v) => {
    const s = String(v ?? '');
    return /[",\r\n]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s;
  };
  return rows.map((r) => r.map(cell).join(',')).join('\n') + '\n';
}

const hostOf = (o) => {
  try {
    return new URL(o).hostname.replace(/^www\./, '');
  } catch (_) {
    return o;
  }
};

async function unlock(reason) {
  try {
    if (systemPreferences.canPromptTouchID && systemPreferences.canPromptTouchID()) {
      await systemPreferences.promptTouchID(reason);
      return true;
    }
  } catch (_) {
    return false; // annulé ou échec
  }
  // Pas de Touch ID : simple confirmation
  const r = await dialog.showMessageBox(getWin(), { type: 'warning', buttons: [T('Continuer'), T('Annuler')], defaultId: 1, cancelId: 1, message: T`Héon veut ${reason}.` });
  return r.response === 0;
}

// ---------- import CSV ----------
function parseCsv(text) {
  const rows = [];
  let row = [];
  let cell = '';
  let q = false;
  text = String(text).replace(/^﻿/, '');
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (q) {
      if (c === '"' && text[i + 1] === '"') {
        cell += '"';
        i++;
      } else if (c === '"') q = false;
      else cell += c;
    } else if (c === '"') q = true;
    else if (c === ',') {
      row.push(cell);
      cell = '';
    } else if (c === '\n' || c === '\r') {
      if (c === '\r' && text[i + 1] === '\n') i++;
      row.push(cell);
      rows.push(row);
      row = [];
      cell = '';
    } else cell += c;
  }
  if (cell || row.length) {
    row.push(cell);
    rows.push(row);
  }
  return rows.filter((r) => r.some((x) => x !== ''));
}

// Colonnes reconnues : Chrome/Edge/Brave (name,url,username,password), Safari (Title,URL,Username,Password,…),
// Firefox (url,username,password,…), Bitwarden (login_uri,login_username,login_password), 1Password (Title,Url,Username,Password)
function csvToEntries(text) {
  const rows = parseCsv(text);
  if (rows.length < 2) throw new Error(T('Fichier vide.'));
  const head = rows[0].map((h) => h.trim().toLowerCase());
  const col = (...names) => head.findIndex((h) => names.includes(h));
  const cUrl = col('url', 'login_uri', 'website', 'web site', 'login url');
  const cUser = col('username', 'login_username', 'login', 'email', 'user name');
  const cPass = col('password', 'login_password');
  if (cUrl < 0 || cPass < 0) throw new Error(T('Colonnes « url » et « password » introuvables.'));
  const out = [];
  for (const r of rows.slice(1)) {
    const raw = (r[cUrl] || '').trim();
    const origin = originOf(raw) || (raw && !/^[a-z]+:/i.test(raw) ? originOf('https://' + raw.replace(/^\/+/, '')) : null);
    const password = r[cPass] || '';
    if (!origin || !password) continue;
    out.push({ origin, username: cUser >= 0 ? r[cUser] || '' : '', password });
  }
  return out;
}

async function importCsv(text) {
  if (!(await available())) return { error: T('Chiffrement indisponible sur ce Mac.') };
  let added = 0;
  let updated = 0;
  for (const { origin, username, password } of csvToEntries(text)) {
    const existing = db.entries.find((x) => x.origin === origin && x.username === username);
    if (existing) {
      existing.password = await enc(password);
      existing.updated = Date.now();
      updated++;
    } else {
      db.entries.push({ id: crypto.randomUUID(), origin, username, password: await enc(password), created: Date.now(), updated: Date.now() });
      added++;
    }
  }
  save();
  return { added, updated };
}

let isUi = () => false;
function init(opts) {
  dataDir = opts.userData;
  getWin = opts.getWin;
  sendUI = opts.send;
  isUi = opts.isUi;
  load();
  setupIpc();
}

module.exports = { init, parseCsv, csvToEntries, originOf, toCsv };
