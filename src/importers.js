// Héon — import des favoris et de l'historique d'autres navigateurs (process principal)
// Chrome / Brave / Edge / Vivaldi : fichier « Bookmarks » (JSON) + base « History » (SQLite).
// Safari : Bookmarks.plist + History.db (protégés par macOS : « Accès complet au disque »).
const { T } = require('./i18n.js');
const path = require('path');
const fs = require('fs');
const os = require('os');
const { execFileSync } = require('child_process');

const HOME = os.homedir();
const AS = path.join(HOME, 'Library', 'Application Support');
const CHROMIUM = {
  chrome: { name: 'Chrome', dir: path.join(AS, 'Google', 'Chrome') },
  brave: { name: 'Brave', dir: path.join(AS, 'BraveSoftware', T('Brave-Browser')) },
  edge: { name: 'Edge', dir: path.join(AS, T('Microsoft Edge')) },
  vivaldi: { name: 'Vivaldi', dir: path.join(AS, 'Vivaldi') },
};
const SAFARI_DIR = path.join(HOME, 'Library', 'Safari');
const HISTORY_LIMIT = 5000;

// ---------- détection ----------
function chromiumProfile(dir) {
  // profil utilisé en dernier, sinon « Default »
  try {
    const ls = JSON.parse(fs.readFileSync(path.join(dir, T('Local State')), 'utf8'));
    const last = ls.profile && ls.profile.last_used;
    if (last && fs.existsSync(path.join(dir, last, 'Bookmarks'))) return path.join(dir, last);
  } catch (_) {
    /* pas de Local State */
  }
  if (fs.existsSync(path.join(dir, 'Default'))) return path.join(dir, 'Default');
  return null;
}

function detect() {
  const out = [];
  for (const [key, b] of Object.entries(CHROMIUM)) if (chromiumProfile(b.dir)) out.push({ key, name: b.name });
  if (process.platform === 'darwin' && fs.existsSync(SAFARI_DIR)) out.push({ key: 'safari', name: 'Safari' });
  return out;
}

// ---------- SQLite (copie d'abord : le navigateur ouvert verrouille sa base) ----------
function querySqlite(file, sql) {
  const { DatabaseSync } = require('node:sqlite');
  const tmp = path.join(os.tmpdir(), `arco-import-${process.pid}-${Date.now()}.db`);
  fs.copyFileSync(file, tmp);
  for (const ext of ['-wal', '-shm']) if (fs.existsSync(file + ext)) fs.copyFileSync(file + ext, tmp + ext);
  try {
    const db = new DatabaseSync(tmp, { readOnly: true });
    try {
      return db.prepare(sql).all();
    } finally {
      db.close();
    }
  } finally {
    for (const ext of ['', '-wal', '-shm']) fs.rmSync(tmp + ext, { force: true });
  }
}

// ---------- Chromium ----------
function chromiumBookmarks(profile) {
  const json = JSON.parse(fs.readFileSync(path.join(profile, 'Bookmarks'), 'utf8'));
  const conv = (n) =>
    n.type === 'folder' ? { type: 'folder', name: n.name || T('Dossier'), children: (n.children || []).map(conv).filter(Boolean) } : n.type === 'url' && /^https?:/i.test(n.url || '') ? { type: 'tab', title: n.name || '', url: n.url } : null;
  const roots = json.roots || {};
  const bar = roots.bookmark_bar ? (roots.bookmark_bar.children || []).map(conv).filter(Boolean) : [];
  const other = roots.other ? (roots.other.children || []).map(conv).filter(Boolean) : [];
  const mobile = roots.synced ? (roots.synced.children || []).map(conv).filter(Boolean) : [];
  const tree = [...bar];
  if (other.length) tree.push({ type: 'folder', name: T('Autres favoris'), children: other });
  if (mobile.length) tree.push({ type: 'folder', name: T('Favoris mobiles'), children: mobile });
  return tree;
}

function chromiumHistory(profile) {
  const file = path.join(profile, 'History');
  if (!fs.existsSync(file)) return [];
  const rows = querySqlite(file, T`SELECT url, title, visit_count AS visits, last_visit_time AS t FROM urls WHERE hidden = 0 ORDER BY last_visit_time DESC LIMIT ${HISTORY_LIMIT}`);
  // temps WebKit : microsecondes depuis 1601
  return rows.filter((r) => /^https?:/i.test(r.url)).map((r) => ({ url: r.url, title: r.title || '', visits: Number(r.visits) || 1, last: Math.round(Number(r.t) / 1000 - 11644473600000) }));
}

// ---------- Safari ----------
// plist XML minimal (dict / array / string / integer / real / true / false / date / data)
function parsePlistXml(xml) {
  let i = 0;
  const next = () => {
    const m = /<(\/?)(\w+)[^>]*?(\/?)>/g;
    m.lastIndex = i;
    const r = m.exec(xml);
    if (!r) return null;
    i = r.index + r[0].length;
    return { close: !!r[1], tag: r[2], selfClose: !!r[3] };
  };
  const text = (tag) => {
    const end = xml.indexOf(`</${tag}>`, i);
    const s = xml.slice(i, end);
    i = end + tag.length + 3;
    return s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, '&');
  };
  const value = (t) => {
    if (!t) return null;
    switch (t.tag) {
      case 'dict': {
        const o = {};
        if (t.selfClose) return o;
        for (;;) {
          const k = next();
          if (!k || k.close) return o;
          const key = text('key');
          o[key] = value(next());
        }
      }
      case 'array': {
        const a = [];
        if (t.selfClose) return a;
        for (;;) {
          const v = next();
          if (!v || v.close) return a;
          a.push(value(v));
        }
      }
      case 'string':
        return t.selfClose ? '' : text('string');
      case 'integer':
      case 'real':
        return Number(text(t.tag));
      case 'true':
        return true;
      case 'false':
        return false;
      case 'date':
        return text('date');
      case 'data':
        return t.selfClose ? '' : (text('data'), null);
      default:
        return t.selfClose ? null : text(t.tag);
    }
  };
  let t = next();
  while (t && t.tag !== 'plist') t = next();
  return value(next());
}

function safariBookmarks() {
  const xml = execFileSync('/usr/bin/plutil', ['-convert', 'xml1', '-o', '-', path.join(SAFARI_DIR, 'Bookmarks.plist')], { maxBuffer: 64 * 1024 * 1024 }).toString('utf8');
  const root = parsePlistXml(xml) || {};
  const conv = (n) => {
    if (!n || typeof n !== 'object') return null;
    if (n.WebBookmarkType === 'WebBookmarkTypeLeaf' && /^https?:/i.test(n.URLString || '')) return { type: 'tab', title: (n.URIDictionary && n.URIDictionary.title) || '', url: n.URLString };
    if (n.WebBookmarkType === 'WebBookmarkTypeList') {
      if (n.Title === T('com.apple.ReadingList')) return { type: 'folder', name: T('Liste de lecture'), children: (n.Children || []).map(conv).filter(Boolean) };
      const name = n.Title === 'BookmarksBar' ? T('Barre des favoris') : n.Title === 'BookmarksMenu' ? T('Menu des favoris') : n.Title || T('Dossier');
      return { type: 'folder', name, children: (n.Children || []).map(conv).filter(Boolean) };
    }
    return null;
  };
  const top = (root.Children || []).map(conv).filter((n) => n && (n.type === 'tab' || n.children.length));
  // la barre des favoris à plat en tête, comme dans Safari
  const bar = top.find((n) => n.type === 'folder' && n.name === T('Barre des favoris'));
  return bar ? [...bar.children, ...top.filter((n) => n !== bar)] : top;
}

function safariHistory() {
  const file = path.join(SAFARI_DIR, 'History.db');
  if (!fs.existsSync(file)) return [];
  const rows = querySqlite(
    file,
    T`SELECT i.url AS url, v.title AS title, i.visit_count AS visits, MAX(v.visit_time) AS t
     FROM history_items i JOIN history_visits v ON v.history_item = i.id
     GROUP BY i.id ORDER BY t DESC LIMIT ${HISTORY_LIMIT}`
  );
  // temps Mac : secondes depuis 2001
  return rows.filter((r) => /^https?:/i.test(r.url)).map((r) => ({ url: r.url, title: r.title || '', visits: Number(r.visits) || 1, last: Math.round((Number(r.t) + 978307200) * 1000) }));
}

// ---------- entrée ----------
function importFrom(key) {
  try {
    if (key === 'safari') {
      return { name: 'Safari', bookmarks: safariBookmarks(), history: safariHistory() };
    }
    const b = CHROMIUM[key];
    const profile = b && chromiumProfile(b.dir);
    if (!profile) return { error: T('Navigateur introuvable.') };
    let history = [];
    try {
      history = chromiumHistory(profile);
    } catch (e) {
      console.warn('import: historique illisible', e.message);
    }
    return { name: b.name, bookmarks: chromiumBookmarks(profile), history };
  } catch (e) {
    // macOS refuse l'accès (Safari en particulier) sans « Accès complet au disque »
    if (/EPERM|EACCES|Operation not permitted|couldn.t be opened|permission/i.test(String(e.message) + String(e.stderr || ''))) return { error: 'fda' };
    return { error: e.message || String(e) };
  }
}

module.exports = { detect, importFrom, parsePlistXml, chromiumBookmarks, chromiumHistory };
