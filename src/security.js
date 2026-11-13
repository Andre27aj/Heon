// Arco — sécurité (process principal)
// - HTTPS uniquement : les pages en http:// passent en https:// (sauf réseau local) ; si le site ne
//   répond pas en https, l'onglet propose de continuer en http (pour ce site, jusqu'à la fermeture).
// - Liens nettoyés : retire les paramètres de pistage (utm_*, fbclid, gclid…) des adresses visitées.
// - Anti-hameçonnage / malware : listes publiques (phishing-filter, URLhaus) ; la page est bloquée
//   avec un avertissement, contournable en connaissance de cause.
// - DNS chiffré (DNS-over-HTTPS) : Cloudflare + Quad9, repli automatique sur le DNS du système.
const { app, net, ipcMain } = require('electron');
const path = require('path');
const fs = require('fs');

const LISTS = [
  { kind: 'phishing', url: 'https://malware-filter.gitlab.io/malware-filter/phishing-filter.txt' },
  { kind: 'malware', url: 'https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-online.txt' },
];
const LIST_MAX_AGE = 2 * 24 * 3600 * 1000;
const TRACKING_PARAM = /^(utm_[a-z_]+|fbclid|gclid|dclid|gbraid|wbraid|msclkid|mc_eid|mc_cid|igshid|igsh|yclid|_hsenc|_hsmi|mkt_tok|oly_anon_id|oly_enc_id|vero_id|vero_conv|rb_clickid|s_cid|twclid|ttclid|li_fat_id|epik|_openstat|wickedid)$/i;
const LOCAL_HOST = /^(localhost|127\.\d+\.\d+\.\d+|\[::1\]|10\.\d+\.\d+\.\d+|192\.168\.\d+\.\d+|172\.(1[6-9]|2\d|3[01])\.\d+\.\d+|[^.]+|.+\.(local|lan|home|internal|test|localhost))$/i;

let dataDir = null;
let getFlags = () => ({ httpsOnly: true, cleanLinks: true, phishing: true, secureDns: true });
const domains = new Map(); // domaine -> 'phishing' | 'malware'
const prefixes = new Map(); // hôte -> [[chemin, kind]]
const httpAllowed = new Set(); // hôtes autorisés en http (session)
const dangerAllowed = new Set(); // hôtes dangereux acceptés par l'utilisateur (session)
const lastBlock = new Map(); // webContentsId -> { kind, url, host }

// ---------- listes ----------
function parseList(text, kind) {
  let n = 0;
  for (let line of String(text).split('\n')) {
    line = line.trim();
    if (!line || line[0] === '!' || line[0] === '[' || line[0] === '#' || line.startsWith('@@')) continue;
    line = line.replace(/\$.*$/, '');
    if (line.startsWith('||')) line = line.slice(2);
    else if (/^https?:\/\//i.test(line)) line = line.replace(/^https?:\/\//i, '');
    else if (!/^[a-z0-9.-]+\.[a-z]{2,}(\/|\^|$)/i.test(line)) continue;
    line = line.replace(/\^/g, '');
    const slash = line.indexOf('/');
    const host = (slash < 0 ? line : line.slice(0, slash)).toLowerCase().replace(/:\d+$/, '');
    if (!host || host.includes('*') || !host.includes('.')) continue;
    if (slash < 0 || slash === line.length - 1) domains.set(host, kind);
    else {
      const arr = prefixes.get(host) || [];
      arr.push([line.slice(slash), kind]);
      prefixes.set(host, arr);
    }
    n++;
  }
  return n;
}

async function loadLists() {
  const file = path.join(dataDir, 'security-lists.json');
  let cache = null;
  try {
    cache = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (_) {
    /* pas encore de cache */
  }
  const use = (c) => {
    domains.clear();
    prefixes.clear();
    for (const l of c.lists || []) parseList(l.text || '', l.kind);
  };
  if (cache) use(cache);
  if (cache && Date.now() - (cache.at || 0) < LIST_MAX_AGE) return;
  try {
    const lists = [];
    for (const l of LISTS) {
      const r = await net.fetch(l.url);
      if (!r.ok) throw new Error(`${l.url} → ${r.status}`);
      lists.push({ kind: l.kind, text: await r.text() });
    }
    const next = { at: Date.now(), lists };
    use(next);
    fs.mkdirSync(dataDir, { recursive: true });
    fs.writeFileSync(file, JSON.stringify(next));
  } catch (e) {
    console.warn('security: listes indisponibles', e.message);
  }
}

function dangerOf(u) {
  const host = u.hostname.toLowerCase();
  let h = host;
  for (;;) {
    if (domains.has(h)) return domains.get(h);
    const i = h.indexOf('.');
    if (i < 0) break;
    h = h.slice(i + 1);
  }
  const arr = prefixes.get(host);
  if (arr) {
    const p = u.pathname + u.search;
    for (const [pre, kind] of arr) if (p.startsWith(pre)) return kind;
  }
  return null;
}

// ---------- liens ----------
function cleanUrl(raw) {
  let u;
  try {
    u = new URL(raw);
  } catch (_) {
    return null;
  }
  let changed = false;
  for (const k of [...u.searchParams.keys()]) {
    if (TRACKING_PARAM.test(k)) {
      u.searchParams.delete(k);
      changed = true;
    }
  }
  return changed ? u.toString() : null;
}

// Appelé avant le bloqueur de pubs, pour chaque requête (voir src/addons/main.js)
function preRequest(details) {
  const isMain = details.resourceType === 'mainFrame';
  if (!isMain && details.resourceType !== 'subFrame') return null;
  const flags = getFlags();
  let u;
  try {
    u = new URL(details.url);
  } catch (_) {
    return null;
  }
  if (!/^https?:$/.test(u.protocol)) return null;
  const host = u.hostname.toLowerCase();
  // 1. sites dangereux (page principale)
  if (isMain && flags.phishing !== false && !dangerAllowed.has(host)) {
    const kind = dangerOf(u);
    if (kind) {
      const info = { kind, url: details.url, host };
      if (details.webContentsId != null) lastBlock.set(details.webContentsId, info);
      // la navigation annulée ne déclenche pas d'erreur côté onglet : on prévient l'interface directement
      if (details.webContents) setTimeout(() => onBlock(details.webContents, info), 30);
      return { cancel: true };
    }
  }
  // 2. HTTPS uniquement
  if (flags.httpsOnly !== false && u.protocol === 'http:' && !LOCAL_HOST.test(host) && !httpAllowed.has(host) && (details.method || 'GET') === 'GET') {
    u.protocol = 'https:';
    if (u.port === '80') u.port = '';
    if (isMain && details.webContentsId != null) lastBlock.set(details.webContentsId, { kind: 'https', url: details.url, httpsUrl: u.toString(), host });
    return { redirectURL: u.toString() };
  }
  // 3. paramètres de pistage
  if (isMain && flags.cleanLinks !== false) {
    const clean = cleanUrl(details.url);
    if (clean) return { redirectURL: clean };
  }
  return null;
}

// ---------- DNS chiffré ----------
function configureDns(on) {
  try {
    app.configureHostResolver(
      on ? { secureDnsMode: 'automatic', secureDnsServers: ['https://cloudflare-dns.com/dns-query', 'https://dns.quad9.net/dns-query'] } : { secureDnsMode: 'off' }
    );
  } catch (e) {
    console.warn('security: DNS', e.message);
  }
}

// ---------- IPC ----------
function setupIpc(isUi) {
  // L'onglet n'a pas chargé : est-ce à cause de nous (https impossible, site dangereux) ?
  ipcMain.handle('security:why', (e, wcId, failedUrl) => {
    if (!isUi(e)) return null;
    const b = lastBlock.get(Number(wcId));
    if (!b) return null;
    if (b.kind === 'https') {
      const norm = (x) => String(x || '').replace(/\/$/, '');
      return norm(failedUrl) === norm(b.httpsUrl) ? b : null;
    }
    return b;
  });
  ipcMain.handle('security:allow', (e, kind, host) => {
    if (!isUi(e)) return false;
    const h = String(host || '').toLowerCase();
    if (!h) return false;
    if (kind === 'https') httpAllowed.add(h);
    else dangerAllowed.add(h);
    return true;
  });
}

let onBlock = () => {};
function init(opts) {
  dataDir = opts.userData;
  getFlags = opts.flags;
  if (opts.onBlock) onBlock = opts.onBlock;
  setupIpc(opts.isUi);
  configureDns(getFlags().secureDns !== false);
  if (getFlags().phishing !== false) loadLists();
  setInterval(() => getFlags().phishing !== false && loadLists(), 12 * 3600e3).unref(); // Arco ouvert longtemps
}

module.exports = { init, preRequest, cleanUrl, parseList, dangerOf, configureDns, loadLists, _reset: () => (domains.clear(), prefixes.clear()) };
