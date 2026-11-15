// Arco — logique pure (partagée entre le renderer, le main process et les tests)
(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.Core = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';
  // traduction (src/i18n.js) : globale dans l'interface, require ailleurs
  const T = typeof HeonI18n !== 'undefined' ? HeonI18n.T : require('./i18n.js').T;

  const PALETTE = [
    { name: T('Lavande'), hex: '#B9A9F0' },
    { name: T('Ciel'), hex: '#9CC8F2' },
    { name: T('Menthe'), hex: '#9EDCC2' },
    { name: T('Citron'), hex: '#F2DE8A' },
    { name: T('Pêche'), hex: '#F7BE9A' },
    { name: T('Rose'), hex: '#F3A9C6' },
    { name: T('Corail'), hex: '#EE8C7E' },
    { name: T('Sauge'), hex: '#B8C9A3' },
    { name: T('Sable'), hex: '#DCCDB8' },
    { name: T('Ardoise'), hex: '#5B6478' },
    { name: T('Nuit'), hex: '#2B2D42' },
    { name: T('Forêt'), hex: '#2F5D50' },
    { name: T('Prune'), hex: '#4A2F5D' },
    { name: T('Encre'), hex: '#1E3A5F' },
  ];

  const ENGINES = {
    google: { name: 'Google', url: 'https://www.google.com/search?q=%s' },
    duckduckgo: { name: 'DuckDuckGo', url: 'https://duckduckgo.com/?q=%s' },
    bing: { name: 'Bing', url: 'https://www.bing.com/search?q=%s' },
    ecosia: { name: 'Ecosia', url: 'https://www.ecosia.org/search?q=%s' },
    brave: { name: T('Brave Search'), url: 'https://search.brave.com/search?q=%s' },
    kagi: { name: 'Kagi', url: 'https://kagi.com/search?q=%s' },
    perplexity: { name: 'Perplexity', url: 'https://www.perplexity.ai/search?q=%s' },
    chatgpt: { name: 'ChatGPT', url: 'https://chatgpt.com/?q=%s' },
  };

  const uid = (p = '') => p + Math.random().toString(36).slice(2, 9) + Date.now().toString(36).slice(-4);

  // ---------- fabrique ----------
  function createSpace(name, emoji, color) {
    return { id: uid('s_'), name: name || T('Espace'), emoji: emoji || '', color: color || PALETTE[0].hex, look: sanitizeLook(), pinned: [], today: [] };
  }

  function createTab(url, title, extra) {
    const now = Date.now();
    return Object.assign({ id: uid('t_'), url: url || 'about:blank', title: title || '', favicon: '', createdAt: now, lastActive: now }, extra || {});
  }

  function createFolder(name) {
    return { type: 'folder', id: uid('f_'), name: name || T('Nouveau dossier'), open: true, children: [] };
  }

  function defaultSettings() {
    return { searchEngine: 'google', archiveAfterHours: 12, sidebarVisible: true, sidebarWidth: 250, extensions: [], sleepAfterMinutes: 60, siteZoom: {} };
  }

  function defaultState() {
    const s = createSpace(T('Perso'), '🏠', PALETTE[0].hex);
    return {
      version: 1,
      spaces: [s],
      favorites: [],
      tabs: {},
      activeSpaceId: s.id,
      activeTabBySpace: {},
      archive: [],
      split: null,
      settings: defaultSettings(),
      onboarded: false,
    };
  }

  // Nettoie un état chargé depuis le disque (références cassées, champs manquants)
  function migrate(state) {
    if (!state || typeof state !== 'object' || !Array.isArray(state.spaces) || !state.spaces.length) return defaultState();
    state.settings = Object.assign(defaultSettings(), state.settings || {});
    const z = state.settings.siteZoom;
    state.settings.siteZoom = {};
    if (z && typeof z === 'object')
      for (const [h, v] of Object.entries(z)) if (typeof v === 'number' && isFinite(v) && v !== 0) state.settings.siteZoom[h] = Math.max(-3, Math.min(4.5, v));
    state.tabs = state.tabs && typeof state.tabs === 'object' ? state.tabs : {};
    state.favorites = Array.isArray(state.favorites) ? state.favorites : [];
    state.archive = Array.isArray(state.archive) ? state.archive : [];
    state.activeTabBySpace = state.activeTabBySpace || {};
    const exists = (id) => !!state.tabs[id];
    const seen = new Set();
    const once = (id) => (seen.has(id) ? false : (seen.add(id), true));
    state.favorites = state.favorites.filter((id) => exists(id) && once(id));
    const prune = (nodes) =>
      (Array.isArray(nodes) ? nodes : [])
        .filter((n) => n && (n.type === 'folder' || (n.type === 'tab' && exists(n.id) && once(n.id))))
        .map((n) => (n.type === 'folder' ? Object.assign(n, { children: prune(n.children) }) : n));
    for (const sp of state.spaces) {
      sp.pinned = prune(sp.pinned);
      sp.today = (Array.isArray(sp.today) ? sp.today : []).filter((id) => exists(id) && once(id));
      if (!sp.id) sp.id = uid('s_');
      sp.look = sanitizeLook(sp.look);
    }
    if (!state.spaces.find((s) => s.id === state.activeSpaceId)) state.activeSpaceId = state.spaces[0].id;
    const referenced = new Set(allTabIds(state));
    for (const id of Object.keys(state.tabs)) if (!referenced.has(id)) delete state.tabs[id];
    for (const k of Object.keys(state.activeTabBySpace)) if (!referenced.has(state.activeTabBySpace[k])) state.activeTabBySpace[k] = null;
    if (state.split && !(referenced.has(state.split.a) && referenced.has(state.split.b))) state.split = null;
    return state;
  }

  // ---------- URLs ----------
  const SCHEME_RE = /^(https?|file|about|chrome|data|view-source|ftp|blob|mailto):/i;
  const LOCAL_RE = /^(localhost|127\.0\.0\.1|\[::1\]|(\d{1,3}\.){3}\d{1,3})(:\d+)?([/?#].*)?$/i;
  const DOMAIN_RE = /^[^\s/?#]+\.[a-z][a-z0-9-]{1,62}\.?(:\d+)?([/?#].*)?$/i;

  function toUrl(input, engineKey) {
    const q = (input || '').trim();
    if (!q) return null;
    if (SCHEME_RE.test(q)) return { url: q, search: false };
    if (LOCAL_RE.test(q)) return { url: 'http://' + q, search: false };
    if (!/\s/.test(q) && DOMAIN_RE.test(q)) return { url: 'https://' + q, search: false };
    const eng = ENGINES[engineKey] || ENGINES.google;
    return { url: eng.url.replace('%s', encodeURIComponent(q)), search: true };
  }

  function hostOf(url) {
    try {
      const u = new URL(url);
      return u.hostname.replace(/^www\./, '');
    } catch (_) {
      return '';
    }
  }

  function faviconFor(url) {
    const h = hostOf(url);
    return h ? `https://www.google.com/s2/favicons?domain=${encodeURIComponent(h)}&sz=64` : '';
  }

  // Deux URLs « équivalentes » pour un onglet épinglé (on ignore hash et slash final)
  function sameishUrl(a, b) {
    const norm = (u) => {
      try {
        const x = new URL(u);
        return (x.hostname.replace(/^www\./, '') + x.pathname.replace(/\/+$/, '') + x.search).toLowerCase();
      } catch (_) {
        return String(u || '').toLowerCase();
      }
    };
    return norm(a) === norm(b);
  }

  // ---------- arbre ----------
  function getSpace(state, id) {
    return state.spaces.find((s) => s.id === id) || null;
  }

  function walk(nodes, fn, parent) {
    for (let i = 0; i < nodes.length; i++) {
      const n = nodes[i];
      if (fn(n, nodes, i, parent || null) === false) return false;
      if (n.type === 'folder' && walk(n.children, fn, n) === false) return false;
    }
    return true;
  }

  function allTabIds(state) {
    const out = [...state.favorites];
    for (const sp of state.spaces) {
      walk(sp.pinned, (n) => {
        if (n.type === 'tab') out.push(n.id);
      });
      out.push(...sp.today);
    }
    return out;
  }

  function locate(state, tabId) {
    let i = state.favorites.indexOf(tabId);
    if (i >= 0) return { zone: 'fav', arr: state.favorites, index: i, spaceId: null, folderId: null };
    for (const sp of state.spaces) {
      i = sp.today.indexOf(tabId);
      if (i >= 0) return { zone: 'today', arr: sp.today, index: i, spaceId: sp.id, folderId: null };
      let found = null;
      walk(sp.pinned, (n, arr, idx, parent) => {
        if (n.type === 'tab' && n.id === tabId) {
          found = { zone: 'pinned', arr, index: idx, spaceId: sp.id, folderId: parent ? parent.id : null };
          return false;
        }
      });
      if (found) return found;
    }
    return null;
  }

  function findFolder(state, folderId) {
    for (const sp of state.spaces) {
      let found = null;
      walk(sp.pinned, (n, arr, idx, parent) => {
        if (n.type === 'folder' && n.id === folderId) {
          found = { node: n, arr, index: idx, spaceId: sp.id, parentId: parent ? parent.id : null };
          return false;
        }
      });
      if (found) return found;
    }
    return null;
  }

  function folderChain(state, folderId) {
    const chain = [];
    let f = findFolder(state, folderId);
    while (f) {
      chain.push(f.node);
      f = f.parentId ? findFolder(state, f.parentId) : null;
    }
    return chain;
  }

  function isInside(folderNode, folderId) {
    let hit = false;
    walk(folderNode.children, (n) => {
      if (n.type === 'folder' && n.id === folderId) {
        hit = true;
        return false;
      }
    });
    return hit;
  }

  function containerFor(state, target) {
    if (target.zone === 'fav') return state.favorites;
    const sp = getSpace(state, target.spaceId);
    if (!sp) return null;
    if (target.zone === 'today') return sp.today;
    if (target.folderId) {
      const f = findFolder(state, target.folderId);
      return f ? f.node.children : sp.pinned;
    }
    return sp.pinned;
  }

  // target = { zone: 'fav'|'pinned'|'today', spaceId, folderId?, index? }
  // index est exprimé par rapport au tableau AVANT le retrait de l'élément déplacé.
  function moveTab(state, tabId, target) {
    const tab = state.tabs[tabId];
    if (!tab) return false;
    const arr = containerFor(state, target);
    if (!arr) return false;
    const from = locate(state, tabId);
    if (from) from.arr.splice(from.index, 1);
    let index = target.index == null ? arr.length : target.index;
    if (from && from.arr === arr && from.index < index) index--;
    index = Math.max(0, Math.min(index, arr.length));
    if (target.zone === 'pinned') arr.splice(index, 0, { type: 'tab', id: tabId });
    else arr.splice(index, 0, tabId);
    if (target.zone === 'today') delete tab.pinnedUrl;
    else if (!tab.pinnedUrl) tab.pinnedUrl = tab.url;
    return true;
  }

  function moveFolder(state, folderId, target) {
    if (target.zone !== 'pinned') return false;
    const f = findFolder(state, folderId);
    if (!f) return false;
    if (target.folderId && (target.folderId === folderId || isInside(f.node, target.folderId))) return false;
    const arr = containerFor(state, target);
    if (!arr) return false;
    f.arr.splice(f.index, 1);
    let index = target.index == null ? arr.length : target.index;
    if (f.arr === arr && f.index < index) index--;
    index = Math.max(0, Math.min(index, arr.length));
    arr.splice(index, 0, f.node);
    return true;
  }

  // Ordre visuel dans la sidebar (favoris, épinglés visibles, onglets du jour)
  function visibleOrder(state) {
    const sp = getSpace(state, state.activeSpaceId);
    const out = [...state.favorites];
    const rec = (nodes) => {
      for (const n of nodes) {
        if (n.type === 'tab') out.push(n.id);
        else if (n.open) rec(n.children);
      }
    };
    if (sp) {
      rec(sp.pinned);
      out.push(...sp.today);
    }
    return out;
  }

  function spaceTabIds(state, spaceId) {
    const sp = getSpace(state, spaceId);
    if (!sp) return [];
    const out = [];
    walk(sp.pinned, (n) => {
      if (n.type === 'tab') out.push(n.id);
    });
    return out.concat(sp.today);
  }

  // ---------- recherche floue ----------
  function score(query, text) {
    if (!text || !query) return 0;
    const t = String(text).toLowerCase();
    const words = String(query).toLowerCase().split(/\s+/).filter(Boolean);
    if (!words.length) return 0;
    let total = 0;
    for (const w of words) {
      const i = t.indexOf(w);
      if (i < 0) return 0;
      const boundary = i === 0 ? 8 : /[\s/.\-_:|·—]/.test(t[i - 1]) ? 5 : 0;
      total += 10 + boundary + Math.max(0, 5 - i / 8) + Math.min(w.length, 6) * 0.3;
    }
    return total;
  }

  // ---------- import Arc (StorableSidebar.json) ----------
  function toHex(r, g, b) {
    const c = (v) => {
      let n = Number(v);
      if (!isFinite(n)) n = 0;
      if (n <= 1.0001) n = n * 255;
      n = Math.round(Math.max(0, Math.min(255, n)));
      return n.toString(16).padStart(2, '0');
    };
    return ('#' + c(r) + c(g) + c(b)).toUpperCase();
  }

  function findRgb(obj, depth) {
    if (!obj || typeof obj !== 'object' || depth > 14) return null;
    if (typeof obj.red === 'number' && typeof obj.green === 'number' && typeof obj.blue === 'number') return obj;
    const keys = Object.keys(obj);
    // on privilégie la palette principale si elle existe
    keys.sort((a, b) => (/primary|midtone|background/i.test(b) ? 1 : 0) - (/primary|midtone|background/i.test(a) ? 1 : 0));
    for (const k of keys) {
      const r = findRgb(obj[k], depth + 1);
      if (r) return r;
    }
    return null;
  }

  function arcEmoji(sp) {
    const it = sp && sp.customInfo && sp.customInfo.iconType;
    if (!it || typeof it !== 'object') return '';
    for (const k of ['emoji_v2', 'emoji']) {
      const v = it[k];
      if (typeof v === 'string' && v) return v;
      if (typeof v === 'number') {
        try {
          return String.fromCodePoint(v);
        } catch (_) {
          /* ignore */
        }
      }
    }
    return '';
  }

  function arcColor(sp) {
    const theme = sp && sp.customInfo && sp.customInfo.windowTheme;
    const rgb = findRgb(theme, 0);
    return rgb ? toHex(rgb.red, rgb.green, rgb.blue) : null;
  }

  function parseArcSidebar(json) {
    const containers = (json && json.sidebar && json.sidebar.containers) || [];
    const main = containers.find((c) => c && Array.isArray(c.spaces) && Array.isArray(c.items));
    if (!main) throw new Error(T('Format de StorableSidebar.json non reconnu'));

    const items = new Map();
    for (const it of main.items) if (it && typeof it === 'object' && it.id) items.set(it.id, it);
    const byParent = new Map();
    for (const it of items.values()) {
      if (!it.parentID) continue;
      if (!byParent.has(it.parentID)) byParent.set(it.parentID, []);
      byParent.get(it.parentID).push(it);
    }

    const childrenOf = (parentId) => {
      const parent = items.get(parentId);
      if (parent && Array.isArray(parent.childrenIds) && parent.childrenIds.length) {
        return parent.childrenIds.map((id) => items.get(id)).filter(Boolean);
      }
      return byParent.get(parentId) || [];
    };

    const convert = (item, depth) => {
      if (depth > 25) return [];
      const data = item.data || {};
      if (data.tab) {
        const url = data.tab.savedURL || '';
        if (!url) return [];
        return [{ type: 'tab', url, title: item.title || data.tab.savedTitle || url }];
      }
      if (data.easel) return [];
      const kids = childrenOf(item.id).flatMap((c) => convert(c, depth + 1));
      if (data.list) return [{ type: 'folder', name: item.title || T('Dossier'), children: kids }];
      return kids; // splitView, itemContainer, inconnu : on aplatit
    };

    const flattenTabs = (nodes) => nodes.flatMap((n) => (n.type === 'folder' ? flattenTabs(n.children) : [n]));

    const containerIds = (space) => {
      const list = space.newContainerIDs || space.containerIDs || [];
      const res = { pinned: [], unpinned: [] };
      for (let i = 0; i < list.length - 1; i++) {
        const k = list[i];
        const v = list[i + 1];
        if (typeof v !== 'string') continue;
        const key = typeof k === 'string' ? k : k && typeof k === 'object' ? Object.keys(k)[0] : null;
        if (key === 'pinned') res.pinned.push(v);
        else if (key === 'unpinned') res.unpinned.push(v);
      }
      return res;
    };

    const spacesRaw = main.spaces.filter((s) => s && typeof s === 'object' && s.id);
    const spaces = spacesRaw.map((sp, idx) => {
      const ids = containerIds(sp);
      const pinned = ids.pinned.flatMap((cid) => childrenOf(cid).flatMap((c) => convert(c, 0)));
      const today = flattenTabs(ids.unpinned.flatMap((cid) => childrenOf(cid).flatMap((c) => convert(c, 0))));
      return { name: sp.title || T`Espace ${idx + 1}`, emoji: arcEmoji(sp), color: arcColor(sp), pinned, today };
    });

    const favIds = [];
    for (const v of main.topAppsContainerIDs || []) if (typeof v === 'string' && !favIds.includes(v)) favIds.push(v);
    for (const it of items.values()) {
      const ct = it.data && it.data.itemContainer && it.data.itemContainer.containerType;
      if (ct && typeof ct === 'object' && ct.topApps !== undefined && !favIds.includes(it.id)) favIds.push(it.id);
    }
    const seen = new Set();
    const favorites = [];
    for (const cid of favIds) {
      for (const t of flattenTabs(childrenOf(cid).flatMap((c) => convert(c, 0)))) {
        if (seen.has(t.url)) continue;
        seen.add(t.url);
        favorites.push(t);
      }
    }
    return { spaces, favorites };
  }

  function countTabs(nodes) {
    let n = 0;
    walk(nodes, (x) => {
      if (x.type === 'tab') n++;
    });
    return n;
  }

  // Fusionne un import Arc dans l'état. Si l'état est vierge, on remplace l'espace par défaut.
  function applyArcImport(state, data) {
    const pristine = state.spaces.length === 1 && allTabIds(state).length === 0;
    const created = [];
    let count = 0;
    const mkTab = (t, pinned) => {
      const tab = createTab(t.url, t.title, pinned ? { pinnedUrl: t.url } : {});
      tab.lastActive = Date.now();
      state.tabs[tab.id] = tab;
      count++;
      return tab.id;
    };
    const mkNodes = (nodes) =>
      nodes.map((n) =>
        n.type === 'folder'
          ? { type: 'folder', id: uid('f_'), name: n.name, open: false, children: mkNodes(n.children || []) }
          : { type: 'tab', id: mkTab(n, true) }
      );
    (data.spaces || []).forEach((s, i) => {
      const sp = createSpace(s.name, s.emoji || '', s.color || PALETTE[i % PALETTE.length].hex);
      sp.pinned = mkNodes(s.pinned || []);
      sp.today = (s.today || []).map((t) => mkTab(t, false));
      created.push(sp);
    });
    const favUrls = new Set(state.favorites.map((id) => state.tabs[id] && state.tabs[id].url));
    for (const f of data.favorites || []) {
      if (favUrls.has(f.url)) continue;
      favUrls.add(f.url);
      state.favorites.push(mkTab(f, true));
    }
    if (pristine && created.length) {
      state.spaces = created;
      state.activeSpaceId = created[0].id;
      state.activeTabBySpace = {};
    } else {
      state.spaces.push(...created);
    }
    return { spaces: created.length, tabs: count };
  }

  // Favoris d'un autre navigateur → un dossier épinglé de l'espace (onglets non chargés)
  function applyBookmarksImport(state, spaceId, name, tree) {
    const sp = getSpace(state, spaceId) || state.spaces[0];
    let count = 0;
    const mk = (nodes) =>
      (nodes || [])
        .map((n) => {
          if (n.type === 'folder') {
            const children = mk(n.children);
            return children.length ? { type: 'folder', id: uid('f_'), name: n.name || T('Dossier'), open: false, children } : null;
          }
          if (!n.url) return null;
          const tab = createTab(n.url, n.title || '', { pinnedUrl: n.url });
          state.tabs[tab.id] = tab;
          count++;
          return { type: 'tab', id: tab.id };
        })
        .filter(Boolean);
    const children = mk(tree);
    if (children.length) sp.pinned.push({ type: 'folder', id: uid('f_'), name, open: true, children });
    return { tabs: count };
  }

  // Ce qui part sur le disque : jamais les espaces privés ni leurs onglets
  function persistable(state) {
    const priv = state.spaces.filter((s) => s.private);
    if (!priv.length) return state;
    const drop = new Set();
    for (const sp of priv) {
      sp.today.forEach((id) => drop.add(id));
      walk(sp.pinned, (n) => {
        if (n.type === 'tab') drop.add(n.id);
      });
    }
    const spaces = state.spaces.filter((s) => !s.private);
    const tabs = {};
    for (const [id, t] of Object.entries(state.tabs)) if (!drop.has(id)) tabs[id] = t;
    const activeTabBySpace = {};
    for (const [k, v] of Object.entries(state.activeTabBySpace)) if (spaces.some((s) => s.id === k)) activeTabBySpace[k] = v;
    const split = state.split && (drop.has(state.split.a) || drop.has(state.split.b)) ? null : state.split;
    const activeSpaceId = spaces.some((s) => s.id === state.activeSpaceId) ? state.activeSpaceId : spaces[0] && spaces[0].id;
    return Object.assign({}, state, { spaces, tabs, activeTabBySpace, split, activeSpaceId });
  }

  // ---------- couleurs ----------
  function hexToRgb(hex) {
    const m = /^#?([0-9a-f]{6})$/i.exec(hex || '');
    const n = m ? parseInt(m[1], 16) : 0xb9a9f0;
    return { r: (n >> 16) & 255, g: (n >> 8) & 255, b: n & 255 };
  }

  // Apparence d'un espace : dégradé, intensité de la teinte, fond (image, GIF ou vidéo), texte clair / sombre.
  // Toujours repassée par ici (état chargé du disque, réglages) : valeurs bornées, nom de fichier vérifié.
  const BG_FILE_RE = /^[a-f0-9]{16}\.(png|jpe?g|gif|webp|avif|mp4|webm|mov|m4v)$/;
  function sanitizeLook(l) {
    const o = l && typeof l === 'object' ? l : {};
    const hex = (v) => (typeof v === 'string' && /^#[0-9a-f]{6}$/i.test(v) ? v.toUpperCase() : '');
    const num = (v, a, b, d) => (typeof v === 'number' && isFinite(v) ? Math.min(b, Math.max(a, v)) : d);
    const bg = o.bg && typeof o.bg === 'object' && BG_FILE_RE.test(o.bg.file || '')
      ? { file: o.bg.file, kind: o.bg.kind === 'video' ? 'video' : 'image', blur: num(o.bg.blur, 0, 40, 0), dim: num(o.bg.dim, 0, 0.8, 0.15) }
      : null;
    return { grad: hex(o.grad), anim: !!o.anim && !!hex(o.grad), tint: num(o.tint, 0.3, 1, 0.74), theme: ['light', 'dark'].includes(o.theme) ? o.theme : 'auto', bg };
  }
  // Texte clair sur fond sombre ? « auto » : d'après la couleur, ou d'après l'assombrissement du fond
  function lookDark(color, look) {
    const l = sanitizeLook(look);
    if (l.theme !== 'auto') return l.theme === 'dark';
    if (l.bg) return l.bg.dim >= 0.35 || isDark(color);
    return isDark(color) && (!l.grad || isDark(l.grad));
  }

  function isDark(hex) {
    const { r, g, b } = hexToRgb(hex);
    return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 < 0.55;
  }

  // Autocomplétion dans la barre (comme Chrome) : « you » → « youtube.com ».
  // Seulement vers un site déjà visité au moins 2 fois. Renvoie { display, url, rest } ou null.
  function autocomplete(q, history) {
    const typed = String(q || '');
    const ql = typed.toLowerCase();
    if (ql.length < 1 || /\s/.test(ql) || /^[a-z]+:/.test(ql)) return null;
    const hasPath = ql.includes('/');
    const sites = new Map(); // display -> { visits, url }
    for (const e of history || []) {
      let u;
      try {
        u = new URL(e.url);
      } catch (_) {
        continue;
      }
      if (u.protocol !== 'https:' && u.protocol !== 'http:') continue;
      const host = u.hostname.replace(/^www\./, '');
      const v = e.visits || 1;
      // le site (racine), cumulé sur toutes ses pages
      const site = sites.get(host) || { visits: 0, url: `${u.protocol}//${u.host}/` };
      site.visits += v;
      sites.set(host, site);
      if (hasPath && u.pathname.length > 1 && !u.search) {
        const d = host + u.pathname.replace(/\/$/, '');
        const page = sites.get(d) || { visits: 0, url: e.url };
        page.visits += v;
        sites.set(d, page);
      }
    }
    let best = null;
    for (const [display, x] of sites) {
      if (x.visits < 2) continue;
      const stripped = ql.replace(/^www\./, '');
      const dl = display.toLowerCase();
      if (!dl.startsWith(stripped) || dl === stripped) continue;
      // plus visité d'abord, puis le plus court (la racine avant les pages)
      if (!best || x.visits > best.visits || (x.visits === best.visits && display.length < best.display.length)) best = { display, ...x };
    }
    if (!best) return null;
    const prefix = ql.startsWith('www.') ? 'www.' : '';
    const full = prefix + best.display;
    return { display: full, url: best.url, rest: full.slice(typed.length) };
  }

  // Mot de passe fort façon Safari : 3 groupes de 6, une majuscule, un chiffre (~71 bits).
  // rnd(n) doit renvoyer un entier aléatoire sans biais dans [0, n).
  function strongPassword(rnd) {
    const L = 'abcdefghijkmnopqrstuvwxyz';
    const D = '23456789';
    const c = Array.from({ length: 18 }, () => L[rnd(L.length)]);
    const dig = rnd(18);
    let up;
    do up = rnd(18);
    while (up === dig);
    c[dig] = D[rnd(D.length)];
    c[up] = c[up].toUpperCase();
    return [c.slice(0, 6), c.slice(6, 12), c.slice(12)].map((g) => g.join('')).join('-');
  }

  // Adresse autorisée dans le mode lecture : http(s) seulement (et images data: raster pour <img>)
  function readerUrl(raw, base, isImg) {
    const v = String(raw == null ? '' : raw).trim();
    if (!v) return null;
    if (isImg && /^data:image\/(png|jpe?g|gif|webp|avif);base64,[a-z0-9+/=\s]+$/i.test(v)) return v.length < 2e6 ? v : null;
    try {
      const u = new URL(v, base);
      if (u.protocol !== 'https:' && u.protocol !== 'http:') return null;
      return u.href.length <= 4096 ? u.href : null;
    } catch (_) {
      return null;
    }
  }

  return {
    PALETTE,
    ENGINES,
    uid,
    createSpace,
    createTab,
    createFolder,
    defaultState,
    migrate,
    toUrl,
    hostOf,
    faviconFor,
    sameishUrl,
    getSpace,
    walk,
    allTabIds,
    locate,
    findFolder,
    folderChain,
    containerFor,
    moveTab,
    moveFolder,
    visibleOrder,
    spaceTabIds,
    score,
    parseArcSidebar,
    applyArcImport,
    applyBookmarksImport,
    persistable,
    countTabs,
    hexToRgb,
    isDark,
    sanitizeLook,
    lookDark,
    BG_FILE_RE,
    toHex,
    strongPassword,
    readerUrl,
    autocomplete,
  };
});
