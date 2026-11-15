// Héon — interface (renderer)
'use strict';

const A = window.arco;
const C = window.Core;
const $ = (s, el = document) => el.querySelector(s);
const $$ = (s, el = document) => [...el.querySelectorAll(s)];
const isMac = A.platform === 'darwin';
const cls = (...a) => a.filter(Boolean).join(' ');

function h(tag, props, ...kids) {
  const el = document.createElement(tag);
  if (props) {
    for (const [k, v] of Object.entries(props)) {
      if (v == null || v === false) continue;
      if (k === 'class') el.className = v;
      else if (k === 'style' && typeof v === 'object') Object.assign(el.style, v);
      else if (k === 'dataset') Object.assign(el.dataset, v);
      else el.setAttribute(k, v === true ? '' : v);
    }
  }
  for (const kid of kids.flat()) if (kid != null && kid !== false) el.append(kid.nodeType ? kid : document.createTextNode(String(kid)));
  return el;
}

// ---------------------------------------------------------------------------
// état
// ---------------------------------------------------------------------------
let state = null;
let history = [];
const histIndex = new Map();
const views = new Map(); // tabId -> { pane, wv, progress, ready, err }
const runtime = new Map(); // tabId -> { loading, playing, muted, zoom }
const closedStack = [];
const ui = { overlay: null, cmd: null, find: null, renaming: false, peek: false, slide: 0, drag: null, dropTarget: null, queued: false, sel: new Set(), selAnchor: null };

const space = () => C.getSpace(state, state.activeSpaceId) || state.spaces[0];
const activeId = () => {
  const id = state.activeTabBySpace[state.activeSpaceId];
  return id && state.tabs[id] ? id : null;
};
const rt = (id) => {
  let r = runtime.get(id);
  if (!r) runtime.set(id, (r = { loading: false, playing: false, muted: false, zoom: 0 }));
  return r;
};
const displayTitle = (t) => (t && (t.customTitle || t.title || C.hostOf(t.url) || t.url)) || T('Nouvel onglet');
const safe = (fn, fb) => {
  try {
    return fn();
  } catch (_) {
    return fb;
  }
};

// Fenêtre de navigation privée (⇧⌘N) : rien n'est lu ni écrit, tout est effacé à la fermeture
const QS = new URLSearchParams(location.search);
const PRIVATE_WIN = QS.get('w') === 'private' && /^[\w-]+$/.test(QS.get('p') || '');
const PRIVATE_ID = PRIVATE_WIN ? QS.get('p') : null;

let saveT;
function save() {
  if (PRIVATE_WIN) return;
  clearTimeout(saveT);
  saveT = setTimeout(() => A.save(C.persistable(state)), 300);
}
function commit() {
  save();
  render();
}

// ---------------------------------------------------------------------------
// démarrage
// ---------------------------------------------------------------------------
// Textes fixes de index.html (bulles d'aide, zone de split view) : traduits au démarrage
function translateStatic() {
  for (const el of document.querySelectorAll('[title]')) el.title = T(el.title);
  for (const el of document.querySelectorAll('#split-zone span')) el.textContent = T(el.textContent);
}

async function init() {
  translateStatic();
  document.body.classList.toggle('mac', isMac);
  if (PRIVATE_WIN) {
    state = C.defaultState();
    const sp = state.spaces[0];
    Object.assign(sp, { id: PRIVATE_ID, name: T('Navigation privée'), emoji: '🕶️', color: '#26262E', private: true });
    state.activeSpaceId = sp.id;
    state.onboarded = true;
    history = [];
    document.body.classList.add('private-window');
    document.title = T('Navigation privée — Héon');
  } else {
    const loaded = await A.load().catch(() => null);
    state = C.migrate(loaded && loaded.state);
    history = Array.isArray(loaded && loaded.history) ? loaded.history.filter((e) => e && e.url) : [];
  }
  for (const e of history) histIndex.set(e.url, e);
  // fenêtre supplémentaire (⌘N) : mêmes espaces et onglets, mais aucune page ouverte au départ
  const extraWindow = new URLSearchParams(location.search).get('w') === 'new';
  if (extraWindow) state.activeTabBySpace = {};
  setupChrome();
  applySidebar();
  render();
  setTimeout(warmFrequentSites, 1500);
  setTimeout(bgCleanup, 15e3);
  document.addEventListener('visibilitychange', () => syncBgVideo());
  matchMedia('(prefers-reduced-motion: reduce)').addEventListener('change', () => syncBgVideo());
  autoArchive();
  setInterval(autoArchive, 60e3);
  setInterval(sleepIdle, 3 * 60e3);
  if (PRIVATE_WIN) {
    openCmd('new');
    toast(T('Navigation privée : ni historique, ni cookies, ni mots de passe gardés. Tout est effacé en fermant la fenêtre.'), { ms: 6000 });
  } else if (!state.onboarded && !extraWindow) showWelcome();
  else if (extraWindow) openCmd('new');
  else focusActive();
}

// ---------------------------------------------------------------------------
// plusieurs fenêtres : l'état (espaces, onglets, archive, réglages) est partagé ;
// ce qui est propre à chaque fenêtre (espace affiché, onglet actif, split, sidebar) reste local.
// ---------------------------------------------------------------------------
function applyRemoteState(remote) {
  if (PRIVATE_WIN || !remote || !Array.isArray(remote.spaces) || !remote.spaces.length) return;
  const local = state;
  // les espaces privés n'existent que dans leur fenêtre (jamais partagés ni écrits)
  const priv = local.spaces.filter((s) => s.private);
  const privTabs = {};
  for (const sp of priv) for (const id of C.spaceTabIds(state, sp.id)) if (local.tabs[id]) privTabs[id] = local.tabs[id];
  const next = C.migrate(remote);
  next.spaces.push(...priv);
  Object.assign(next.tabs, privTabs);
  const valid = (id) => !!(id && next.tabs[id]);
  next.activeSpaceId = next.spaces.some((s) => s.id === local.activeSpaceId) ? local.activeSpaceId : next.spaces[0].id;
  next.activeTabBySpace = {};
  for (const [k, v] of Object.entries(local.activeTabBySpace)) if (next.spaces.some((s) => s.id === k) && valid(v)) next.activeTabBySpace[k] = v;
  next.split = local.split && valid(local.split.a) && valid(local.split.b) ? local.split : null;
  next.settings.sidebarVisible = local.settings.sidebarVisible;
  next.settings.sidebarWidth = local.settings.sidebarWidth;
  next.onboarded = local.onboarded || next.onboarded;
  state = next;
  for (const id of [...views.keys()]) if (!state.tabs[id]) destroyView(id);
  renderSoon();
}
function applyRemoteHistory(remote) {
  if (PRIVATE_WIN || !Array.isArray(remote)) return;
  for (const e of remote) {
    if (!e || !e.url) continue;
    const ex = histIndex.get(e.url);
    if (ex) {
      ex.visits = Math.max(ex.visits || 0, e.visits || 0);
      ex.last = Math.max(ex.last || 0, e.last || 0);
      if (!ex.title && e.title) ex.title = e.title;
    } else {
      const ne = { ...e };
      history.push(ne);
      histIndex.set(ne.url, ne);
    }
  }
  history.sort((a, b) => (b.last || 0) - (a.last || 0));
}

function setupChrome() {
  const bind = (sel, ic, fn) => {
    const el = $(sel);
    if (ic) el.append(icon(ic));
    el.addEventListener('click', fn);
  };
  bind('#btn-sidebar', 'sidebar', toggleSidebar);
  bind('#btn-back', 'back', () => nav('back'));
  bind('#btn-fwd', 'fwd', () => nav('forward'));
  bind('#btn-reload', 'reload', () => nav('reload'));
  bind('#btn-archive', 'archive', () => openArchive());
  bind('#btn-downloads', 'download', () => openDownloads());
  bind('#btn-ext', 'puzzle', (e) => extensionsMenu(e.currentTarget));
  bind('#btn-add-space', 'plus', () => newSpace());
  bind('#urlbar', null, () => openCmd('edit'));

  // largeur de la sidebar
  $('#sb-resizer').addEventListener('mousedown', (e) => {
    e.preventDefault();
    dragTrack((ev) => {
      const w = Math.round(Math.max(190, Math.min(440, ev.clientX)));
      state.settings.sidebarWidth = w;
      document.documentElement.style.setProperty('--sbw', w + 'px');
    }, save);
  });

  // séparateur du split view
  $('#splitter').addEventListener('mousedown', (e) => {
    e.preventDefault();
    const card = $('#card').getBoundingClientRect();
    dragTrack((ev) => {
      if (!state.split) return;
      state.split.ratio = Math.max(0.2, Math.min(0.8, (ev.clientX - card.left) / card.width));
      layoutViews();
    }, save);
  });

  // sidebar masquée : apparition au bord gauche
  $('#hotzone').addEventListener('mouseenter', () => {
    if (state.settings.sidebarVisible) return;
    ui.peek = true;
    applySidebar();
  });
  const sb = $('#sidebar');
  sb.addEventListener('mouseenter', () => clearTimeout(ui.peekT));
  sb.addEventListener('mouseleave', () => {
    if (state.settings.sidebarVisible || !ui.peek || ui.overlay || ui.drag || ui.renaming) return;
    clearTimeout(ui.peekT);
    ui.peekT = setTimeout(() => {
      ui.peek = false;
      applySidebar();
    }, 280);
  });

  // swipe horizontal sur la sidebar = changer d'espace
  let acc = 0;
  let lock = 0;
  sb.addEventListener(
    'wheel',
    (e) => {
      if (Math.abs(e.deltaX) <= Math.abs(e.deltaY) * 1.3) return;
      e.preventDefault();
      if (Date.now() < lock) return;
      acc += e.deltaX;
      clearTimeout(ui.swipeT);
      ui.swipeT = setTimeout(() => (acc = 0), 160);
      if (Math.abs(acc) > 80) {
        cycleSpace(acc > 0 ? 1 : -1);
        acc = 0;
        lock = Date.now() + 500;
      }
    },
    { passive: false }
  );

  // glisser-déposer
  sb.addEventListener('dragover', onDragOver);
  sb.addEventListener('dragleave', (e) => {
    if (!sb.contains(e.relatedTarget)) clearDrop();
  });
  sb.addEventListener('drop', onDrop);
  const sd = $('#split-drop');
  const zone = $('#split-zone');
  sd.addEventListener('dragover', (e) => {
    if (!ui.drag || ui.drag.kind !== 'tab' || !activeId()) return;
    const over = !!e.target.closest('#split-zone');
    zone.classList.toggle('over', over);
    if (over) {
      e.preventDefault();
      e.dataTransfer.dropEffect = 'move';
    }
  });
  sd.addEventListener('dragleave', () => zone.classList.remove('over'));
  sd.addEventListener('drop', (e) => {
    e.preventDefault();
    zone.classList.remove('over');
    if (ui.drag && ui.drag.kind === 'tab') splitWith(ui.drag.id);
  });

  // clic droit sur le fond de la sidebar
  $('#space-viewport').addEventListener('contextmenu', (e) => {
    if (e.target.closest('.row, .space-title')) return;
    e.preventDefault();
    backgroundMenu();
  });

  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      if (ui.overlay) {
        e.preventDefault();
        closeOverlay();
      } else if (ui.find) closeFind(true);
      else if (ui.peekView) closePeek();
      else if (readers.has(activeId()) && e.target.closest && e.target.closest('.reader')) closeReader(activeId());
      else clearSelection();
    }
    if (e.key === 'Enter' && (e.metaKey || e.ctrlKey) && ui.peekView && !ui.overlay) ui.peekView.open();
  });

  A.on('command', handleCommand);
  A.on('switcher', (dir) => switcherStep(dir < 0 ? -1 : 1));
  A.on('switcher:release', () => switcherCommit());
  A.on('switcher:cancel', () => switcherCancel());
  A.on('tab:open', (d) => {
    if (!d || !d.url) return;
    // lien venu d'une autre app avec une règle « ce site → cet espace », ou depuis Little Héon
    if (d.spaceId && C.getSpace(state, d.spaceId)) setSpace(d.spaceId);
    openUrl(d.url, { background: !!d.background, target: d.split ? 'split' : undefined });
  });
  // site dangereux bloqué par Héon : avertissement à la place de la page
  A.on('security:blocked', (d) => {
    if (!d) return;
    for (const [id, v] of views) if (safe(() => v.wv.getWebContentsId(), -1) === d.wcId) return showSecurityPane(id, d);
    if (ui.peekView && safe(() => ui.peekView.wv.getWebContentsId(), -1) === d.wcId) {
      const t = activeId();
      closePeek(true);
      toast(T`${d.host} est signalé comme dangereux : Héon ne l’a pas ouvert.`, { ms: 6000 });
      return t;
    }
  });
  // extension installée depuis le bouton « Ajouter à Héon » du Chrome Web Store
  A.on('ext:installed', (r) => {
    if (!r || !r.path) return;
    if (!state.settings.extensions.includes(r.path)) state.settings.extensions.push(r.path);
    save();
    toast(T`Extension « ${r.name} » ajoutée — bouton 🧩 en haut de la sidebar`, { ms: 5000, action: { label: T('Ouvrir'), run: () => extensionsMenu($('#btn-ext')) } });
  });
  // balayage à deux doigts : flèche qui suit le geste (comme Safari), puis page précédente / suivante
  A.on('engine:status', (st) => {
    if (!st || st.level === 'ok') return;
    toast(st.level === 'unsupported' ? T('Moteur de Héon plus maintenu : mets Electron à jour') : T('Correctif de sécurité Electron disponible'), { ms: 12000, action: { label: T('Détails'), run: () => showEngine(st) } });
  });
  A.on('swipe', (d) => {
    if (!d) return;
    let pane = null;
    for (const [, v] of views) if (safe(() => v.wv.getWebContentsId(), -1) === d.wcId) pane = v.pane;
    if (!pane) return;
    let el = pane.querySelector('.swipe-arrow');
    if (!el) {
      el = h('div', { class: 'swipe-arrow' }, icon('arrowLeft'));
      pane.append(el);
    }
    el.classList.toggle('right', d.dir > 0);
    el.replaceChildren(icon(d.dir > 0 ? 'arrowRight' : 'arrowLeft'));
    el.style.setProperty('--p', d.p);
    el.classList.toggle('show', d.p > 0.02);
    el.classList.toggle('ready', d.p >= 1);
    clearTimeout(el._t);
    if (d.done || d.p === 0) el._t = setTimeout(() => el.classList.remove('show', 'ready'), d.done ? 260 : 0);
  });
  // Handoff : en revenant sur cette fenêtre, son onglet redevient l'activité proposée à l'iPhone
  window.addEventListener('focus', () => A.handoff(ui.handoffUrl || null));
  A.accentColor()
    .then((c) => c && document.documentElement.style.setProperty('--accent', '#' + String(c).slice(0, 6)))
    .catch(() => {});
  A.on('state:sync', applyRemoteState);
  A.on('history:sync', applyRemoteHistory);
  A.on('update:ready', (u) =>
    toast(u && u.version ? T`Héon ${u.version} est prête.` : T('Une nouvelle version de Héon est prête.'), { key: 'update', ms: 120000, action: { label: T('Redémarrer'), run: () => A.updates.apply() } })
  );
  A.on('tab:search', (text) => openUrl(searchUrl(text)));
  A.on('peek:open', (d) => d && d.url && openPeek(d.url, d.wcId));
  A.on('pw:offer', (o) => o && passwordOffer(o));
  A.on('downloads:started', (d) => {
    toast(T`Téléchargement de ${d.name}…`, { key: 'dl-' + d.id, action: { label: T('Voir'), run: () => openDownloads() } });
    pulseDownloads();
  });
  A.on('downloads:done', (d) => {
    const key = 'dl-' + d.id;
    if (d.state === 'completed') toast(T`${d.name} téléchargé`, { key, ms: 6000, action: { label: T('Ouvrir'), run: () => A.downloads.open(d.id).then(downloadResult) } });
    else if (d.state === 'interrupted') toast(T`Téléchargement interrompu : ${d.name}`, { key, ms: 6000 });
  });
  A.on('downloads:update', (list) => {
    ui.downloads = list;
    renderDownloadsButton();
    if (ui.dlPanel) ui.dlPanel.draw();
  });
  A.downloads.list().then((l) => {
    ui.downloads = l || [];
    renderDownloadsButton();
  });

  window.addEventListener('beforeunload', () => {
    try {
      if (PRIVATE_WIN) return;
      A.saveSync(C.persistable(state));
      A.saveHistory(history);
    } catch (_) {
      /* rien */
    }
  });
}

function dragTrack(onMove, onEnd) {
  document.body.classList.add('resizing');
  const up = () => {
    document.body.classList.remove('resizing');
    window.removeEventListener('mousemove', onMove);
    window.removeEventListener('mouseup', up);
    if (onEnd) onEnd();
  };
  window.addEventListener('mousemove', onMove);
  window.addEventListener('mouseup', up);
}

// ---------------------------------------------------------------------------
// rendu
// ---------------------------------------------------------------------------
function renderSoon() {
  if (ui.queued) return;
  ui.queued = true;
  requestAnimationFrame(() => {
    ui.queued = false;
    render();
  });
}

function render() {
  applyTheme();
  if (!ui.renaming && !ui.drag) {
    renderFavorites();
    renderSpace();
  }
  renderSpaceDots();
  renderUrlbar();
  renderPlayer();
  layoutViews();
  updateNav();
  const t = state.tabs[activeId()];
  document.title = t ? T`${displayTitle(t)} — Héon` : PRIVATE_WIN ? T('Navigation privée — Héon') : T('Héon');
  // Handoff : l'onglet affiché est proposé sur l'iPhone / l'iPad (jamais en navigation privée)
  const handoff = t && !PRIVATE_WIN && !isPrivateTab(t.id) && /^https?:/i.test(t.url) ? t.url : null;
  if (handoff !== ui.handoffUrl) {
    ui.handoffUrl = handoff;
    if (document.hasFocus()) A.handoff(handoff);
  }
}

function applyTheme() {
  paintLook(space().color, space().look);
}

// ---------------------------------------------------------------------------
// Lecteur de la barre latérale : la musique / vidéo d'un autre onglet, pilotée sans y aller.
// Commandes du site (Media Session, voir addons/page.js module 12), sinon les <video>/<audio>.
// ---------------------------------------------------------------------------
const MEDIA_JS = (action) => `(async () => {
  const h = window.__heonMS || {};
  const media = [...document.querySelectorAll('video, audio')].filter((m) => m.readyState > 0);
  const live = media.find((m) => !m.paused) || media.find((m) => m.currentTime > 0) || media[0];
  const call = (a) => (h[a] ? (h[a]({ action: a }), true) : false);
  switch (${JSON.stringify(action)}) {
    case 'toggle':
      if (media.some((m) => !m.paused)) return call('pause') || (media.forEach((m) => m.pause()), true);
      return call('play') || (live ? (await live.play().catch(() => {}), true) : false);
    case 'next':
      if (call('nexttrack')) return true;
      { const b = document.querySelector('.ytp-next-button'); if (b) return b.click(), true; }
      if (live && isFinite(live.duration)) return (live.currentTime = Math.min(live.duration, live.currentTime + 10)), true;
      return false;
    case 'prev':
      if (call('previoustrack')) return true;
      if (live) return (live.currentTime = Math.max(0, live.currentTime - 10)), true;
      return false;
    case 'info': {
      const m = navigator.mediaSession && navigator.mediaSession.metadata;
      const art = m && m.artwork && m.artwork.length ? m.artwork[m.artwork.length - 1].src : '';
      return { title: (m && m.title) || '', artist: (m && m.artist) || '', art, next: !!h.nexttrack || !!document.querySelector('.ytp-next-button'), prev: !!h.previoustrack };
    }
  }
})()`;

function playerTarget() {
  const vis = new Set(visibleIds());
  if (ui.player && vis.has(ui.player.id)) ui.player = null; // on est allé sur l'onglet : le lecteur repart de zéro
  const cand = [...views.keys()].filter((id) => state.tabs[id] && !vis.has(id) && (rt(id).playing || (ui.player && ui.player.id === id && ui.player.paused)));
  if (ui.player && cand.includes(ui.player.id)) return ui.player.id;
  return cand.find((id) => rt(id).playing) || null;
}

function mediaRun(id, action) {
  const v = views.get(id);
  if (!v || !v.ready) return Promise.resolve(null);
  return Promise.resolve(safe(() => v.wv.executeJavaScript(MEDIA_JS(action)), null)).catch(() => null);
}

function renderPlayer() {
  const box = $('#player');
  if (!box) return;
  const id = playerTarget();
  if (!id) {
    box.hidden = true;
    if (ui.player && !views.has(ui.player.id)) ui.player = null;
    return;
  }
  if (!ui.player || ui.player.id !== id) ui.player = { id, info: null, paused: false };
  const p = ui.player;
  const t = state.tabs[id];
  const playing = !!rt(id).playing;
  p.paused = !playing;
  box.hidden = false;
  const info = p.info || {};
  const art = info.art && /^https?:/i.test(info.art) ? h('img', { class: 'pl-art', src: info.art, alt: '' }) : h('span', { class: 'pl-art pl-fav' }, faviconEl(t));
  const btn = (ic, title, action, show = true) => {
    if (!show) return null;
    const b = h('button', { class: 'pl-btn', title, 'aria-label': title }, icon(ic));
    b.addEventListener('click', async (e) => {
      e.stopPropagation();
      await mediaRun(id, action);
      if (action === 'toggle') p.paused = playing; // garde le lecteur affiché même en pause
      setTimeout(() => refreshPlayerInfo(id), 600);
    });
    return b;
  };
  const text = h('div', { class: 'pl-text', title: T('Aller à l’onglet') }, h('div', { class: 'pl-title' }, info.title || displayTitle(t)), h('div', { class: 'pl-sub' }, info.artist || C.hostOf(t.url) || ''));
  text.addEventListener('click', () => activate(id));
  art.addEventListener('click', () => activate(id));
  box.replaceChildren(art, text, h('div', { class: 'pl-ctrl' }, btn('prev', T('Précédent'), 'prev', info.prev !== false), btn(playing ? 'pause' : 'play', playing ? T('Pause') : T('Lecture'), 'toggle'), btn('next', T('Suivant'), 'next', info.next !== false)));
  if (!p.info && !p.loading) refreshPlayerInfo(id);
}

function refreshPlayerInfo(id) {
  const p = ui.player;
  if (!p || p.id !== id) return;
  p.loading = true;
  mediaRun(id, 'info').then((info) => {
    if (ui.player !== p) return;
    p.loading = false;
    p.info = info && typeof info === 'object' ? { title: String(info.title || '').slice(0, 200), artist: String(info.artist || '').slice(0, 200), art: String(info.art || ''), next: !!info.next, prev: !!info.prev } : {};
    renderPlayer();
  });
}

// ---------------------------------------------------------------------------
// Apparence de l'espace : couleur ou dégradé (animé ou non), intensité de la teinte,
// fond image / GIF / vidéo (#backdrop, derrière toute l'interface), texte clair ou sombre.
// ---------------------------------------------------------------------------
const bgUrls = new Map(); // fichier → Promise<URL blob:>
const reduceMotion = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
function bgUrl(file) {
  if (!bgUrls.has(file))
    bgUrls.set(
      file,
      A.bg
        .read(file)
        .then((r) => (r && r.data ? URL.createObjectURL(new Blob([r.data], { type: r.mime })) : null))
        .catch(() => null)
    );
  return bgUrls.get(file);
}

function paintLook(color, look) {
  const l = C.sanitizeLook(look);
  const root = document.documentElement.style;
  const a = C.hexToRgb(color);
  const b = C.hexToRgb(l.grad || color);
  root.setProperty('--space-rgb', `${a.r}, ${a.g}, ${a.b}`);
  root.setProperty('--space2-rgb', `${b.r}, ${b.g}, ${b.b}`);
  root.setProperty('--tint', String(l.tint));
  document.body.classList.toggle('dark', C.lookDark(color, l));
  document.body.classList.toggle('has-bg', !!l.bg);
  document.body.classList.toggle('flow', l.anim);
  const bd = $('#backdrop');
  bd.style.setProperty('--blur', (l.bg ? l.bg.blur : 0) + 'px');
  bd.style.setProperty('--dim', String(l.bg ? l.bg.dim : 0));
  const key = l.bg ? l.bg.file : '';
  if (bd.dataset.file === key) return;
  bd.dataset.file = key;
  const media = bd.querySelector('.bd-media');
  if (!l.bg) return media.replaceChildren();
  bgUrl(l.bg.file).then((url) => {
    if (bd.dataset.file !== key) return;
    if (!url) return media.replaceChildren();
    let el;
    if (l.bg.kind === 'video') {
      el = document.createElement('video');
      Object.assign(el, { muted: true, defaultMuted: true, loop: true, playsInline: true, src: url });
      el.addEventListener('loadeddata', () => syncBgVideo(el), { once: true });
    } else el = h('img', { src: url, alt: '' });
    media.replaceChildren(el);
  });
}

// vidéo de fond : tourne seulement quand la fenêtre est visible (batterie), jamais avec « réduire les animations »
function syncBgVideo(v = $('#backdrop video')) {
  if (!v) return;
  if (!document.hidden && !reduceMotion()) v.play().catch(() => {});
  else v.pause();
}

// fichiers de fond encore utilisés : le reste est supprimé (fond remplacé, espace supprimé)
function bgCleanup() {
  if (PRIVATE_WIN) return;
  A.bg.gc(state.spaces.map((sp) => sp.look && sp.look.bg && sp.look.bg.file).filter(Boolean));
}

function applySidebar() {
  const vis = state.settings.sidebarVisible;
  document.body.classList.toggle('sb-hidden', !vis);
  document.body.classList.toggle('sb-peek', !vis && ui.peek);
  document.documentElement.style.setProperty('--sbw', (state.settings.sidebarWidth || 250) + 'px');
  A.setTrafficLights(vis || ui.peek);
  $('#btn-sidebar').title = vis ? T('Masquer la sidebar (⌘S)') : T('Épingler la sidebar (⌘S)');
  updateContentCenter();
}

function letterEl(t) {
  const s = ((t && displayTitle(t)) || '?').trim().replace(/^www\./, '')[0] || '?';
  return h('span', { class: 'letter' }, s.toUpperCase());
}

function favImg(url, favicon, title) {
  const src = favicon || C.faviconFor(url);
  const fake = { title: title || C.hostOf(url) || url, url };
  if (!src) return letterEl(fake);
  const img = h('img', { src, draggable: 'false', alt: '' });
  img.addEventListener('error', () => {
    const fb = C.faviconFor(url);
    if (img.dataset.fb !== '1' && fb && img.src !== fb) {
      img.dataset.fb = '1';
      img.src = fb;
    } else img.replaceWith(letterEl(fake));
  });
  return img;
}

function faviconEl(t) {
  const r = runtime.get(t.id);
  if (r && r.loading && !r.warm) return h('span', { class: 'spinner' }); // préchargé au survol : chargement invisible
  const img = favImg(t.url, t.favicon, displayTitle(t));
  if (img.tagName === 'IMG') img.className = 'fi';
  return img;
}

function renderFavorites() {
  const box = $('#favorites');
  box.replaceChildren();
  box.classList.toggle('many', state.favorites.length > 8);
  const act = activeId();
  state.favorites.forEach((id, i) => {
    const t = state.tabs[id];
    if (!t) return;
    const r = runtime.get(id) || {};
    const el = h(
      'div',
      { class: cls('fav', id === act && 'active', views.has(id) && !r.warm && 'loaded'), title: displayTitle(t), draggable: 'true', dataset: { id, kind: 'tab', zone: 'fav', index: i } },
      faviconEl(t)
    );
    if (r.playing || r.muted) el.append(icon(r.muted ? 'muted' : 'speaker', 'play'));
    if (!views.has(id)) warmOnHover(el, id);
    el.addEventListener('click', () => activate(id));
    el.addEventListener('auxclick', (e) => e.button === 1 && closeTab(id));
    el.addEventListener('contextmenu', (e) => {
      e.preventDefault();
      tabMenu(id);
    });
    el.addEventListener('dragstart', (e) => dragStart(e, 'tab', id));
    el.addEventListener('dragend', dragEnd);
    box.append(el);
  });
}

function renderSpace() {
  const sp = space();
  const list = $('#space-list');
  list.replaceChildren();
  list.classList.remove('slide-r', 'slide-l');
  if (ui.slide) {
    void list.offsetWidth;
    list.classList.add(ui.slide > 0 ? 'slide-r' : 'slide-l');
    ui.slide = 0;
  }

  const title = h('div', { class: 'space-title', title: T('Double-clic pour modifier l’espace') }, sp.emoji ? h('span', { class: 'emoji' }, sp.emoji) : null, h('span', null, sp.name));
  title.addEventListener('click', (e) => e.detail === 2 && editSpace(sp.id));
  title.addEventListener('contextmenu', (e) => {
    e.preventDefault();
    spaceMenu(sp.id);
  });

  const pinned = h('div', { class: 'zone pinned', dataset: { zone: 'pinned' } });
  renderNodes(sp.pinned, pinned, 0, null);
  if (!sp.pinned.length) pinned.append(h('div', { class: 'hint' }, T('Glisse un onglet ici pour l’épingler')));

  const clear = sp.today.length ? h('button', { class: 'clear', title: T('Archiver les onglets du jour') }, T('↓ Effacer')) : null;
  if (clear) clear.addEventListener('click', clearToday);
  const divider = h('div', { class: 'divider' }, h('span', { class: 'line' }), clear);

  const newTab = h('div', { class: 'row newtab' }, icon('plus'), h('span', { class: 'title' }, T('Nouvel onglet')));
  newTab.addEventListener('click', () => openCmd('new'));

  const today = h('div', { class: 'zone today', dataset: { zone: 'today' } });
  sp.today.forEach((id, i) => today.append(tabRow(id, 'today', 0, null, i)));

  list.append(title, pinned, divider, newTab, today);
}

function renderNodes(nodes, parent, depth, folderId) {
  nodes.forEach((n, i) => {
    if (n.type === 'tab') parent.append(tabRow(n.id, 'pinned', depth, folderId, i));
    else {
      parent.append(folderRow(n, depth, folderId, i));
      if (n.open) {
        const box = h('div', { class: 'children' });
        renderNodes(n.children, box, depth + 1, n.id);
        parent.append(box);
      }
    }
  });
}

function actBtn(ic, title, fn) {
  const b = h('button', { class: 'act', title }, icon(ic));
  b.addEventListener('click', (e) => {
    e.stopPropagation();
    fn();
  });
  return b;
}

function tabRow(id, zone, depth, folderId, index) {
  const t = state.tabs[id];
  if (!t) return document.createComment('');
  const r = runtime.get(id) || {};
  const loaded = views.has(id) && !r.warm; // préchargé au survol : rien ne change dans la sidebar
  const inSplit = !!state.split && (state.split.a === id || state.split.b === id);
  const row = h('div', {
    class: cls('row tab', id === activeId() && 'active', zone !== 'today' && !loaded && 'unloaded', ui.sel.has(id) && 'selected'),
    draggable: 'true',
    title: `${displayTitle(t)}\n${t.url}`,
    dataset: { id, kind: 'tab', zone, folder: folderId || '', index },
    style: { paddingLeft: 10 + depth * 16 + 'px' },
  });
  row.append(faviconEl(t), h('span', { class: 'title' }, displayTitle(t)));
  if (inSplit) row.append(icon('split', 'badge'));
  if (r.playing || r.muted) {
    const b = actBtn(r.muted ? 'muted' : 'speaker', r.muted ? T('Réactiver le son') : T('Couper le son'), () => toggleMute(id));
    b.classList.add('show');
    row.append(b);
  }
  if (zone === 'pinned' && t.pinnedUrl && loaded && !C.sameishUrl(t.url, t.pinnedUrl)) {
    const b = actBtn('reset', T('Revenir à l’URL épinglée'), () => navigate(id, t.pinnedUrl));
    b.classList.add('show');
    row.append(b);
  }
  if (zone === 'today') row.append(actBtn('x', T('Fermer (⌘W)'), () => closeTab(id)));
  else if (loaded) row.append(actBtn('minus', T('Mettre en veille'), () => closeTab(id)));

  if (!loaded && !views.has(id)) warmOnHover(row, id);
  row.addEventListener('click', (e) => {
    // ⇧ clic : plage d'onglets ; ⌘ clic : ajoute / retire un onglet de la sélection
    if (e.shiftKey || e.metaKey || e.ctrlKey) {
      e.preventDefault();
      return selectTab(id, e);
    }
    if (e.detail === 2) return renameTab(id);
    clearSelection();
    activate(id);
  });
  row.addEventListener('auxclick', (e) => {
    if (e.button === 1) {
      e.preventDefault();
      closeTab(id);
    }
  });
  row.addEventListener('contextmenu', (e) => {
    e.preventDefault();
    if (ui.sel.size > 1 && ui.sel.has(id)) return multiTabMenu(selectedIds());
    clearSelection();
    tabMenu(id);
  });
  row.addEventListener('dragstart', (e) => dragStart(e, 'tab', id));
  row.addEventListener('dragend', dragEnd);
  return row;
}

// ---------------------------------------------------------------------------
// sélection de plusieurs onglets
// ---------------------------------------------------------------------------
const sidebarOrder = () => $$('#sidebar .row.tab').map((r) => r.dataset.id);
const selectedIds = () => sidebarOrder().filter((x) => ui.sel.has(x) && state.tabs[x]);
function selectTab(id, e) {
  const order = sidebarOrder();
  if (e.shiftKey) {
    const act = activeId();
    const anchor = ui.selAnchor && order.includes(ui.selAnchor) ? ui.selAnchor : act && order.includes(act) ? act : id;
    const a = order.indexOf(anchor);
    const b = order.indexOf(id);
    if (!(e.metaKey || e.ctrlKey)) ui.sel.clear();
    for (const x of order.slice(Math.min(a, b), Math.max(a, b) + 1)) ui.sel.add(x);
    ui.selAnchor = anchor;
  } else {
    if (!ui.sel.size && activeId() && order.includes(activeId())) ui.sel.add(activeId());
    if (ui.sel.has(id)) ui.sel.delete(id);
    else ui.sel.add(id);
    ui.selAnchor = id;
  }
  renderSoon();
  if (ui.sel.size > 1) toast(T`${ui.sel.size} onglets sélectionnés — clic droit pour les actions, ⌘W pour fermer`, { key: 'sel', ms: 2200 });
}
function clearSelection() {
  if (!ui.sel.size) return;
  ui.sel.clear();
  ui.selAnchor = null;
  renderSoon();
}
// onglets entraînés par un glisser : toute la sélection si l'onglet en fait partie
const dragGroup = (id) => (ui.sel.size > 1 && ui.sel.has(id) ? selectedIds() : [id]);

function closeMany(ids) {
  const act = activeId();
  const wasActive = ids.includes(act);
  for (const id of ids) {
    const t = state.tabs[id];
    const loc = t && C.locate(state, id);
    if (!t || !loc) continue;
    if (loc.zone === 'today') {
      if (!isPrivateTab(id)) closedStack.push({ url: t.url, title: t.title, favicon: t.favicon, spaceId: loc.spaceId, index: loc.index });
      forgetTab(id);
      removeTab(id);
    } else {
      // épinglé / favori : mis en veille, comme ⌘W
      destroyView(id);
      if (t.pinnedUrl) t.url = t.pinnedUrl;
    }
  }
  if (closedStack.length > 50) closedStack.splice(0, closedStack.length - 50);
  if (wasActive) state.activeTabBySpace[state.activeSpaceId] = null;
  clearSelection();
  afterRemoval(wasActive);
  toast(T`${ids.length} onglets fermés`, { ms: 2500, action: { label: T('Rouvrir'), run: () => ids.forEach(() => reopenClosed()) } });
}

// Place une liste d'onglets à un endroit, dans leur ordre (le premier à `target.index`, les autres à la suite)
function moveTabsTo(ids, target) {
  let next = target.index;
  for (const id of ids) {
    C.moveTab(state, id, { ...target, index: next });
    const loc = C.locate(state, id);
    next = loc && next != null ? loc.index + 1 : null;
  }
}

async function multiTabMenu(ids) {
  if (!ids.length) return;
  const locs = ids.map((id) => C.locate(state, id)).filter(Boolean);
  const anyToday = locs.some((l) => l.zone === 'today');
  const anyPinned = locs.some((l) => l.zone === 'pinned');
  const others = state.spaces.filter((s) => s.id !== state.activeSpaceId && !s.private);
  const n = ids.length;
  const items = [
    n === 2 ? { id: 'split', label: T('Ouvrir côte à côte (split view)') } : null,
    n === 2 ? { type: 'separator' } : null,
    anyToday ? { id: 'pin', label: T`Épingler les ${n} onglets` } : null,
    anyPinned ? { id: 'unpin', label: T`Désépingler les ${n} onglets` } : null,
    { id: 'folder', label: T('Nouveau dossier avec ces onglets') },
    { id: 'fav', label: T('Ajouter aux favoris') },
    others.length ? { label: T('Déplacer vers'), submenu: others.map((s) => ({ id: 'move:' + s.id, label: (s.emoji ? s.emoji + '  ' : '') + s.name })) } : null,
    { type: 'separator' },
    { id: 'copy', label: T`Copier les ${n} liens` },
    { type: 'separator' },
    { id: 'close', label: T`Fermer les ${n} onglets` },
  ].filter(Boolean);
  const c = await A.menu(items);
  if (!c) return;
  const sp = space();
  if (c === 'close') return closeMany(ids);
  if (c === 'copy') {
    A.copy(ids.map((id) => state.tabs[id].url).join('\n'));
    return toast(T`${n} liens copiés`, { ms: 1500, key: 'copy' });
  }
  if (c === 'split') {
    activate(ids[0]);
    clearSelection();
    return splitWith(ids[1]);
  }
  if (c === 'pin') moveTabsTo(ids, { zone: 'pinned', spaceId: sp.id, index: null });
  else if (c === 'unpin') moveTabsTo(ids, { zone: 'today', spaceId: sp.id, index: 0 });
  else if (c === 'fav') moveTabsTo(ids, { zone: 'fav', index: null });
  else if (c === 'folder') {
    const f = C.createFolder(T('Nouveau dossier'));
    sp.pinned.unshift(f);
    moveTabsTo(ids, { zone: 'pinned', spaceId: sp.id, folderId: f.id, index: null });
    clearSelection();
    commit();
    return renameFolder(f.id);
  } else if (c.startsWith('move:')) {
    const to = c.slice(5);
    const wasActive = ids.includes(activeId());
    for (const id of ids) {
      const loc = C.locate(state, id);
      if (!loc || loc.zone === 'fav') continue;
      C.moveTab(state, id, { zone: loc.zone === 'today' ? 'today' : 'pinned', spaceId: to, index: null });
    }
    if (wasActive) state.activeTabBySpace[state.activeSpaceId] = null;
    toast(T`${n} onglets déplacés vers ${C.getSpace(state, to).name}`, { ms: 2000 });
    clearSelection();
    return afterRemoval(wasActive);
  }
  clearSelection();
  commit();
}

function folderRow(f, depth, parentId, index) {
  const count = C.countTabs(f.children);
  const row = h(
    'div',
    {
      class: cls('row folder', f.open && 'open'),
      draggable: 'true',
      dataset: { kind: 'folder', fid: f.id, zone: 'pinned', folder: parentId || '', index },
      style: { paddingLeft: 10 + depth * 16 + 'px' },
    },
    icon(f.open ? 'folderOpen' : 'folder', 'fold'),
    h('span', { class: 'title' }, f.name),
    !f.open && count ? h('span', { class: 'count' }, count) : null,
    icon('chevron', 'chev')
  );
  row.addEventListener('click', (e) => {
    f.open = !f.open;
    if (e.detail === 2) {
      save();
      return renameFolder(f.id);
    }
    commit();
  });
  row.addEventListener('contextmenu', (e) => {
    e.preventDefault();
    folderMenu(f.id);
  });
  row.addEventListener('dragstart', (e) => dragStart(e, 'folder', f.id));
  row.addEventListener('dragend', dragEnd);
  return row;
}

function renderSpaceDots() {
  const box = $('#space-dots');
  box.replaceChildren();
  state.spaces.forEach((sp, i) => {
    const d = h(
      'button',
      { class: cls('space-dot', sp.id === state.activeSpaceId && 'active'), title: sp.name + (i < 9 && isMac ? `  ⌃${i + 1}` : ''), dataset: { space: sp.id } },
      sp.emoji ? sp.emoji : h('span', { class: 'dot', style: { color: sp.color } })
    );
    d.addEventListener('click', (e) => (e.detail === 2 ? editSpace(sp.id) : switchSpace(sp.id)));
    d.addEventListener('contextmenu', (e) => {
      e.preventDefault();
      spaceMenu(sp.id);
    });
    box.append(d);
  });
}

function renderUrlbar() {
  const bar = $('#urlbar');
  const t = state.tabs[activeId()];
  bar.replaceChildren();
  if (!t) {
    bar.append(icon('search'), h('span', null, T('Rechercher ou saisir une URL')));
    return;
  }
  const host = C.hostOf(t.url);
  if (!host) {
    bar.append(h('span', { class: 'host' }, t.url));
    return;
  }
  let path = '';
  try {
    const u = new URL(t.url);
    path = (u.pathname === '/' ? '' : decodeURI(u.pathname)) + (u.search || '');
  } catch (_) {
    /* rien */
  }
  bar.append(h('span', { class: 'host' }, host));
  if (path) bar.append(h('span', { class: 'path' }, path));
  // petit bouton « copier le lien » au bout de l'adresse (ne déclenche pas l'édition de l'adresse)
  const copy = h('button', { class: 'url-copy', title: T`Copier le lien (${isMac ? '⇧⌘C' : 'Ctrl+Maj+C'})`, 'aria-label': T('Copier le lien') }, icon('link'));
  copy.addEventListener('click', (e) => {
    e.stopPropagation();
    copyUrl();
    copy.replaceChildren(icon('check'));
    copy.classList.add('done');
    setTimeout(() => {
      copy.replaceChildren(icon('link'));
      copy.classList.remove('done');
    }, 1200);
  });
  bar.append(copy);
}

// ---------------------------------------------------------------------------
// vues web
// ---------------------------------------------------------------------------
function shownSplit() {
  const s = state.split;
  const act = activeId();
  if (!s || !act || (s.a !== act && s.b !== act)) return null;
  if (!state.tabs[s.a] || !state.tabs[s.b]) return null;
  return s;
}
const visibleIds = () => {
  const s = shownSplit();
  if (s) return [s.a, s.b];
  const a = activeId();
  return a ? [a] : [];
};

function layoutViews() {
  const act = activeId();
  const sp = shownSplit();
  const visible = visibleIds();
  // Un onglet passé dans un espace d'un autre profil doit être rechargé dans la bonne session
  [...views.keys()].forEach((id) => {
    if (state.tabs[id] && views.get(id).partition !== partitionFor(id)) destroyView(id);
  });
  visible.forEach((id) => ensureView(state.tabs[id]));
  autoPip(visible);
  views.forEach((v, id) => {
    const idx = visible.indexOf(id);
    v.pane.classList.toggle('hidden', idx < 0);
    v.pane.classList.toggle('focused', !!sp && id === act);
    if (idx < 0) return;
    if (!sp) {
      v.pane.style.left = '0';
      v.pane.style.width = '100%';
    } else {
      const r = sp.ratio || 0.5;
      if (idx === 0) {
        v.pane.style.left = '0';
        v.pane.style.width = T`calc(${r * 100}% - 4px)`;
      } else {
        v.pane.style.left = T`calc(${r * 100}% + 4px)`;
        v.pane.style.width = T`calc(${(1 - r) * 100}% - 4px)`;
      }
    }
  });
  const splitter = $('#splitter');
  splitter.classList.toggle('show', !!sp);
  if (sp) splitter.style.left = (sp.ratio || 0.5) * 100 + '%';

  const empty = $('#empty');
  const show = visible.length === 0;
  empty.classList.toggle('show', show);
  if (show) {
    const s = space();
    empty.replaceChildren(
      s.emoji ? h('div', { class: 'big' }, s.emoji) : arcoMark(),
      h('div', { class: 'name' }, s.name),
      h('div', null, h('kbd', null, isMac ? '⌘ T' : T('Ctrl T')), T('  pour ouvrir quelque chose'))
    );
  }
}

// Centre de la zone des pages (à droite de la barre latérale) : le fond d'écran et la barre ⌘T
// s'y alignent, comme le texte de l'espace vide. Recalculé dès que la zone change de taille
// (fenêtre, barre latérale affichée / masquée / élargie).
function updateContentCenter() {
  const views = $('#views');
  if (!views) return;
  const r = views.getBoundingClientRect();
  if (!r.width) return;
  const c = r.left + r.width / 2;
  const root = document.documentElement.style;
  root.setProperty('--content-x', Math.round(c) + 'px');
  root.setProperty('--content-shift', Math.round(c - window.innerWidth / 2) + 'px');
}
new ResizeObserver(updateContentCenter).observe(document.getElementById('views'));
window.addEventListener('resize', updateContentCenter);

// Profil (cookies, comptes, cache) d'un onglet : celui de son espace s'il est séparé,
// sinon le profil commun. Les favoris, partagés entre espaces, restent sur le profil commun.
function partitionFor(id) {
  if (PRIVATE_WIN) return `private-${PRIVATE_ID}`; // tout, favoris compris, reste dans la session privée
  const loc = C.locate(state, id);
  return spacePartition(loc && loc.spaceId ? C.getSpace(state, loc.spaceId) : null);
}
// espace privé : session en mémoire (rien sur le disque) ; profil séparé : session persistante à part
function spacePartition(sp) {
  if (!sp) return '';
  if (sp.private) return `private-${sp.id}`;
  return sp.isolated ? `persist:space-${sp.id}` : '';
}
const isPrivateTab = (id) => {
  const loc = C.locate(state, id);
  const sp = loc && loc.spaceId ? C.getSpace(state, loc.spaceId) : null;
  return !!(sp && sp.private);
};

// Image dans l'image auto (addon « autoPip », vérifié côté process principal) : la vidéo d'un onglet
// qui quitte l'écran passe en petite fenêtre, et revient quand on retourne sur l'onglet.
function autoPip(visible) {
  // onglet ouvert en arrière-plan puis affiché : ses vidéos peuvent démarrer
  for (const id of visible) {
    const r = rt(id);
    if (!r.hold) continue;
    r.hold = false;
    const v = views.get(id);
    if (v) holdMedia(v.wv, false);
  }
  // onglet réveillé au survol puis affiché : on lui rend le son
  for (const id of visible) {
    const r = rt(id);
    if (!r.warm) continue;
    r.warm = false;
    const v = views.get(id);
    if (v && v.ready) safe(() => v.wv.setAudioMuted(!!r.muted));
  }
  const before = ui.shown || [];
  ui.shown = visible.slice();
  const wcId = (id) => {
    const v = views.get(id);
    return v && v.ready ? safe(() => v.wv.getWebContentsId(), null) : null;
  };
  for (const id of before) {
    if (visible.includes(id) || !rt(id).playing) continue;
    const wc = wcId(id);
    if (wc != null) A.addons.pip(wc, true).then((ok) => ok && (rt(id).pip = true)).catch(() => {});
  }
  for (const id of visible) {
    if (!rt(id).pip) continue;
    rt(id).pip = false;
    const wc = wcId(id);
    if (wc != null) A.addons.pip(wc, false).catch(() => {});
  }
}

// Médias d'un onglet en attente (voir src/addons/page.js, module 10) ; sans effet avant l'attache
function holdMedia(wv, on) {
  const wc = safe(() => wv.getWebContentsId(), null);
  if (wc != null) A.addons.mediaHold(wc, on);
}

// Logo de Héon (les trois arcs de l'icône), dans la couleur de l'espace : affiché quand l'espace n'a pas d'emoji
function arcoMark() {
  const el = h('div', { class: 'big arco-mark' });
  el.innerHTML =
    '<svg viewBox="0 0 120 70" width="76" height="44" fill="none" stroke="currentColor" stroke-linecap="round" aria-hidden="true">' +
    '<path d="M12 62 A48 48 0 0 1 108 62" stroke-width="14"/>' +
    '<path d="M31 62 A29 29 0 0 1 89 62" stroke-width="11" opacity=".7"/>' +
    '<path d="M47 62 A13 13 0 0 1 73 62" stroke-width="8" opacity=".45"/></svg>';
  return el;
}

function ensureView(t) {
  if (!t) return null;
  let v = views.get(t.id);
  if (v) return v;
  const partition = partitionFor(t.id);
  const adopted = prerenderAdopt(t, partition);
  if (adopted) return adopted;
  const wv = document.createElement('webview');
  wv.setAttribute('allowpopups', '');
  wv.setAttribute('plugins', ''); // lecteur PDF
  if (partition) wv.setAttribute('partition', partition); // avant src : non modifiable ensuite
  wv.setAttribute('src', t.url || 'about:blank');
  const progress = h('div', { class: 'progress' });
  const pane = h('div', { class: 'pane hidden', dataset: { id: t.id } }, progress, wv);
  $('#views').append(pane);
  v = { pane, wv, progress, ready: false, err: null, partition };
  views.set(t.id, v);
  bindView(t.id, v);
  return v;
}

function bindView(id, v) {
  const { wv } = v;
  const tab = () => state.tabs[id];
  wv.addEventListener('did-attach', () => rt(id).hold && holdMedia(wv, true));
  wv.addEventListener('dom-ready', () => {
    const first = !v.ready;
    v.ready = true;
    const r = rt(id);
    if (first && r.muted) safe(() => wv.setAudioMuted(true));
    applySiteZoom(id); // à chaque page : le zoom du site (il peut changer en suivant un lien)
    updateNav();
  });
  wv.addEventListener('did-start-loading', () => {
    rt(id).loading = true;
    v.progress.classList.remove('on');
    void v.progress.offsetWidth;
    v.progress.classList.add('on');
    renderSoon();
  });
  wv.addEventListener('did-stop-loading', () => {
    rt(id).loading = false;
    setTimeout(() => visibleIds().includes(id) && snapThumb(id), 700);
    v.progress.classList.remove('on');
    renderSoon();
  });
  wv.addEventListener('did-start-navigation', (e) => {
    if (e.isMainFrame && !e.isInPlace) clearPaneError(v);
  });
  wv.addEventListener('page-title-updated', (e) => {
    const t = tab();
    if (!t) return;
    t.title = e.title;
    if (!isPrivateTab(id)) recordHistory(t.url, e.title, false, t.favicon);
    save();
    renderSoon();
  });
  wv.addEventListener('page-favicon-updated', (e) => {
    const t = tab();
    if (!t || !e.favicons || !e.favicons.length) return;
    t.favicon = e.favicons[0];
    const he = histIndex.get(t.url);
    if (he) he.favicon = t.favicon;
    save();
    renderSoon();
  });
  const onNav = (e) => {
    if (e.isMainFrame === false) return;
    const t = tab();
    if (!t) return;
    if (C.hostOf(e.url) !== C.hostOf(t.url)) t.favicon = '';
    t.url = e.url;
    if (!isPrivateTab(id)) recordHistory(e.url, '', true, t.favicon);
    save();
    renderSoon();
  };
  wv.addEventListener('did-navigate', onNav);
  wv.addEventListener('did-navigate-in-page', onNav);
  wv.addEventListener('media-started-playing', () => {
    rt(id).playing = true;
    if (ui.player && ui.player.id === id) ui.player.info = null; // morceau suivant : titre à relire
    renderSoon();
  });
  wv.addEventListener('media-paused', () => {
    rt(id).playing = false;
    renderSoon();
  });
  wv.addEventListener('found-in-page', (e) => {
    if (ui.find && ui.find.id === id) {
      const r = e.result || {};
      ui.find.count.textContent = r.matches ? `${r.activeMatchOrdinal}/${r.matches}` : T('Aucun');
    }
  });
  wv.addEventListener('enter-html-full-screen', () => document.body.classList.add('fullscreen'));
  wv.addEventListener('leave-html-full-screen', () => document.body.classList.remove('fullscreen'));
  wv.addEventListener('focus', () => {
    const s = shownSplit();
    if (s && activeId() !== id && (s.a === id || s.b === id)) {
      state.activeTabBySpace[state.activeSpaceId] = id;
      commit();
    }
  });
  wv.addEventListener('did-fail-load', async (e) => {
    if (!e.isMainFrame || e.errorCode === -3) return;
    // échec dû à la sécurité de Héon ? (site dangereux bloqué, ou site sans HTTPS)
    const why = await A.security.why(safe(() => wv.getWebContentsId(), -1), e.validatedURL).catch(() => null);
    if (why && why.kind !== 'https' && e.errorCode === -20) return showSecurityPane(id, why);
    if (why && why.kind === 'https') return showSecurityPane(id, why);
    showPaneError(id, T`Impossible d’atteindre ${C.hostOf(e.validatedURL) || e.validatedURL}`, `${e.errorDescription || T('Erreur')} (${e.errorCode})`);
  });
  wv.addEventListener('render-process-gone', () => showPaneError(id, T('Cette page a planté'), T('Le processus de rendu s’est arrêté.')));
}

function showPaneError(id, msg, sub) {
  const v = views.get(id);
  if (!v) return;
  clearPaneError(v);
  const btn = h('button', { class: 'btn' }, T('Réessayer'));
  btn.addEventListener('click', () => {
    clearPaneError(v);
    safe(() => v.wv.reload());
  });
  v.err = h('div', { class: 'pane-error' }, h('div', { class: 'big' }, '🛰️'), h('div', { class: 'msg' }, msg), h('div', { class: 'sub' }, sub), btn);
  v.pane.append(v.err);
}
// Page bloquée par Héon : site d'hameçonnage / malware, ou site qui ne répond pas en HTTPS
function showSecurityPane(id, why) {
  const v = views.get(id);
  if (!v) return;
  clearPaneError(v);
  const danger = why.kind !== 'https';
  const back = h('button', { class: 'btn primary' }, danger ? T('Revenir en sécurité') : T('Retour'));
  const go = h('button', { class: 'btn' + (danger ? ' danger' : '') }, danger ? T('Continuer quand même (déconseillé)') : T`Continuer en HTTP (non chiffré)`);
  back.addEventListener('click', () => {
    clearPaneError(v);
    safe(() => (v.wv.canGoBack() ? v.wv.goBack() : v.wv.loadURL('about:blank')));
  });
  go.addEventListener('click', async () => {
    await A.security.allow(why.kind, why.host);
    clearPaneError(v);
    safe(() => v.wv.loadURL(why.url));
  });
  v.err = h(
    'div',
    { class: cls('pane-error', danger && 'danger') },
    h('div', { class: 'big' }, danger ? '⛔️' : '🔓'),
    h('div', { class: 'msg' }, danger ? T`${why.host} est signalé comme ${why.kind === 'phishing' ? T('un site d’hameçonnage') : T('un site qui distribue des logiciels malveillants')}` : T`${why.host} ne propose pas de connexion sécurisée`),
    h(
      'div',
      { class: 'sub' },
      danger
        ? T('Il peut essayer de voler tes mots de passe ou tes données bancaires, ou d’installer un programme malveillant. Héon a bloqué la page.')
        : T('Héon a essayé la version chiffrée (HTTPS) sans succès. En HTTP, ce que tu envoies ou lis sur ce site peut être vu ou modifié sur le réseau.')
    ),
    h('div', { class: 'row-btns' }, go, back)
  );
  v.pane.append(v.err);
}

function clearPaneError(v) {
  if (v && v.err) {
    v.err.remove();
    v.err = null;
  }
}

function destroyView(id) {
  const v = views.get(id);
  if (!v) return;
  if (ui.find && ui.find.id === id) closeFind();
  thumbs.delete(id);
  v.pane.remove();
  views.delete(id);
  readers.delete(id);
  const r = runtime.get(id);
  if (r) {
    r.loading = false;
    r.playing = false;
  }
}

function focusActive() {
  requestAnimationFrame(() => {
    if (ui.overlay || ui.find) return;
    const v = views.get(activeId());
    if (v) v.wv.focus();
  });
}

function updateNav() {
  const id = activeId();
  const v = id && views.get(id);
  const ok = !!(v && v.ready);
  $('#btn-back').disabled = !(ok && safe(() => v.wv.canGoBack(), false));
  $('#btn-fwd').disabled = !(ok && safe(() => v.wv.canGoForward(), false));
  const loading = !!(id && runtime.get(id) && runtime.get(id).loading);
  const btn = $('#btn-reload');
  if (btn.dataset.state !== String(loading)) {
    btn.dataset.state = String(loading);
    btn.replaceChildren(icon(loading ? 'stop' : 'reload'));
    btn.title = loading ? T('Arrêter') : T('Recharger (⌘R)');
  }
}

// ---------------------------------------------------------------------------
// actions sur les onglets
// ---------------------------------------------------------------------------
function setSpace(id) {
  if (id === state.activeSpaceId || !C.getSpace(state, id)) return false;
  const from = state.spaces.findIndex((s) => s.id === state.activeSpaceId);
  const to = state.spaces.findIndex((s) => s.id === id);
  const prev = activeId();
  if (prev) state.tabs[prev].lastActive = Date.now();
  ui.slide = to > from ? 1 : -1;
  state.activeSpaceId = id;
  closeFind();
  return true;
}

function switchSpace(id) {
  if (!setSpace(id)) return;
  ui.sel.clear();
  commit();
  focusActive();
}

function cycleSpace(dir) {
  const i = state.spaces.findIndex((s) => s.id === state.activeSpaceId);
  const j = i + dir;
  if (j >= 0 && j < state.spaces.length) switchSpace(state.spaces[j].id);
}

function activate(id, opts = {}) {
  const t = state.tabs[id];
  if (!t) return;
  const loc = C.locate(state, id);
  if (loc && loc.spaceId && loc.spaceId !== state.activeSpaceId) setSpace(loc.spaceId);
  if (loc && loc.folderId) for (const f of C.folderChain(state, loc.folderId)) f.open = true;
  const prev = activeId();
  if (prev && prev !== id) state.tabs[prev].lastActive = Date.now();
  if (prev && prev !== id && views.has(prev)) snapThumb(prev);
  if (prev !== id) closeFind();
  state.activeTabBySpace[state.activeSpaceId] = id;
  t.lastActive = Date.now();
  ensureView(t);
  commit();
  requestAnimationFrame(() => {
    const el = $('.row.active');
    if (el) el.scrollIntoView({ block: 'nearest' });
  });
  if (!opts.noFocus) focusActive();
}

function openUrl(url, opts = {}) {
  const t = C.createTab(url, '');
  state.tabs[t.id] = t;
  space().today.unshift(t.id);
  if (opts.target === 'split') {
    splitWith(t.id);
    return t.id;
  }
  if (opts.background) {
    rt(t.id).hold = true; // vidéos en pause tant qu'on n'est pas allé sur l'onglet
    ensureView(t);
    commit();
    return t.id;
  }
  activate(t.id);
  return t.id;
}

function navigate(id, url) {
  const t = state.tabs[id];
  if (!t) return openUrl(url);
  t.url = url;
  const v = views.get(id);
  if (v) {
    clearPaneError(v);
    if (v.ready) Promise.resolve(safe(() => v.wv.loadURL(url))).catch(() => {});
    else v.wv.setAttribute('src', url);
  }
  activate(id);
}

function searchUrl(text) {
  const eng = C.ENGINES[state.settings.searchEngine] || C.ENGINES.google;
  return eng.url.replace('%s', encodeURIComponent(text));
}

function nav(action) {
  const id = activeId();
  const v = id && views.get(id);
  if (!v || !v.ready) {
    if (id && action === 'reload') activate(id);
    return;
  }
  const wv = v.wv;
  safe(() => {
    if (action === 'back' && wv.canGoBack()) wv.goBack();
    else if (action === 'forward' && wv.canGoForward()) wv.goForward();
    else if (action === 'reload') rt(id).loading ? wv.stop() : wv.reload();
    else if (action === 'hard-reload') wv.reloadIgnoringCache();
  });
}

function neighbour(excludeId) {
  const pool = C.spaceTabIds(state, state.activeSpaceId)
    .concat(state.favorites)
    .filter((x) => x !== excludeId && state.tabs[x] && views.has(x));
  pool.sort((a, b) => (state.tabs[b].lastActive || 0) - (state.tabs[a].lastActive || 0));
  return pool[0] || null;
}

function forgetTab(id) {
  if (state.split && (state.split.a === id || state.split.b === id)) state.split = null;
  for (const k of Object.keys(state.activeTabBySpace)) if (state.activeTabBySpace[k] === id) state.activeTabBySpace[k] = null;
}

// Supprime l'onglet de la sidebar
function removeTab(id) {
  const loc = C.locate(state, id);
  if (loc) loc.arr.splice(loc.index, 1);
  destroyView(id);
  delete state.tabs[id];
  runtime.delete(id);
}

function afterRemoval(wasActive, fallback) {
  if (wasActive) {
    const next = fallback && state.tabs[fallback] ? fallback : neighbour(null);
    if (next) return activate(next);
  }
  commit();
}

// ⌘W : ferme un onglet du jour, met en veille un épinglé/favori
function closeTab(id) {
  const t = state.tabs[id];
  if (!t) return;
  const loc = C.locate(state, id);
  const wasActive = visibleIds().includes(id) && activeId() === id;
  const s = state.split;
  const partner = s && (s.a === id ? s.b : s.b === id ? s.a : null);
  if (!loc || loc.zone === 'today') {
    if (!isPrivateTab(id)) closedStack.push({ url: t.url, title: t.title, favicon: t.favicon, spaceId: loc && loc.spaceId, index: loc ? loc.index : 0 });
    if (closedStack.length > 50) closedStack.shift();
    forgetTab(id);
    removeTab(id);
  } else {
    destroyView(id);
    if (t.pinnedUrl) t.url = t.pinnedUrl;
    forgetTab(id);
  }
  afterRemoval(wasActive, partner);
}

function deleteTab(id) {
  const wasActive = activeId() === id;
  forgetTab(id);
  removeTab(id);
  afterRemoval(wasActive);
}

function reopenClosed() {
  const c = closedStack.pop();
  if (!c) return toast(T('Aucun onglet récemment fermé'));
  const t = C.createTab(c.url, c.title, { favicon: c.favicon || '' });
  state.tabs[t.id] = t;
  const sp = C.getSpace(state, c.spaceId) || space();
  sp.today.splice(Math.min(c.index || 0, sp.today.length), 0, t.id);
  activate(t.id);
}

function archiveTab(id) {
  const t = state.tabs[id];
  const loc = t && C.locate(state, id);
  if (!loc || loc.zone !== 'today') return false;
  if (isPrivateTab(id)) {
    // espace privé : on ferme sans rien garder
    forgetTab(id);
    removeTab(id);
    return true;
  }
  state.archive.unshift({
    url: t.url,
    title: displayTitle(t),
    favicon: t.favicon || '',
    archivedAt: Date.now(),
    space: (C.getSpace(state, loc.spaceId) || {}).name || '',
  });
  if (state.archive.length > 500) state.archive.length = 500;
  forgetTab(id);
  removeTab(id);
  return true;
}

function clearToday() {
  const sp = space();
  const ids = [...sp.today];
  if (!ids.length) return;
  const wasActive = ids.includes(activeId());
  ids.forEach(archiveTab);
  const n = ids.length;
  toast(T`${n} onglet${n > 1 ? 's' : ''} archivé${n > 1 ? 's' : ''}`, {
    ms: 5000,
    action: {
      label: T('Annuler'),
      run: () => {
        const items = state.archive.splice(0, n).reverse();
        for (const a of items) {
          const t = C.createTab(a.url, a.title, { favicon: a.favicon });
          state.tabs[t.id] = t;
          sp.today.push(t.id);
        }
        commit();
      },
    },
  });
  afterRemoval(wasActive);
}

function restoreArchived(entry) {
  const i = state.archive.indexOf(entry);
  if (i >= 0) state.archive.splice(i, 1);
  const t = C.createTab(entry.url, entry.title, { favicon: entry.favicon || '' });
  state.tabs[t.id] = t;
  space().today.unshift(t.id);
  activate(t.id);
}

function autoArchive() {
  const hrs = state.settings.archiveAfterHours;
  if (!hrs) return;
  const limit = Date.now() - hrs * 3600e3;
  const vis = new Set(visibleIds());
  let n = 0;
  for (const sp of state.spaces) {
    for (const id of [...sp.today]) {
      const t = state.tabs[id];
      if (!t || vis.has(id) || id === state.activeTabBySpace[sp.id] || (runtime.get(id) || {}).playing) continue;
      if ((t.lastActive || 0) < limit && archiveTab(id)) n++;
    }
  }
  if (n) commit();
}

function sleepIdle() {
  const mins = state.settings.sleepAfterMinutes;
  if (!mins) return;
  const limit = Date.now() - mins * 60e3;
  const vis = new Set(visibleIds());
  let n = 0;
  for (const id of [...views.keys()]) {
    const t = state.tabs[id];
    if (!t) {
      destroyView(id);
      continue;
    }
    if (vis.has(id) || (runtime.get(id) || {}).playing) continue;
    if ((t.lastActive || 0) < limit) {
      destroyView(id);
      n++;
    }
  }
  if (n) renderSoon();
}

function togglePin(id) {
  const loc = C.locate(state, id);
  if (!loc) return;
  if (loc.zone === 'today') {
    C.moveTab(state, id, { zone: 'pinned', spaceId: loc.spaceId });
    toast(T('Onglet épinglé'), { ms: 1600, key: 'pin' });
  } else {
    C.moveTab(state, id, { zone: 'today', spaceId: loc.spaceId || state.activeSpaceId, index: 0 });
    toast(T('Onglet désépinglé'), { ms: 1600, key: 'pin' });
  }
  commit();
}

function toggleFav(id) {
  const loc = C.locate(state, id);
  if (!loc) return;
  if (loc.zone === 'fav') C.moveTab(state, id, { zone: 'pinned', spaceId: state.activeSpaceId, index: 0 });
  else C.moveTab(state, id, { zone: 'fav' });
  commit();
}

function duplicateTab(id) {
  const t = state.tabs[id];
  if (!t) return;
  const d = C.createTab(t.url, t.title, { favicon: t.favicon });
  state.tabs[d.id] = d;
  space().today.unshift(d.id);
  activate(d.id);
}

function toggleMute(id) {
  const r = rt(id);
  r.muted = !r.muted;
  const v = views.get(id);
  if (v && v.ready) safe(() => v.wv.setAudioMuted(r.muted));
  renderSoon();
}

function copyUrl() {
  const t = state.tabs[activeId()];
  if (!t) return;
  A.copy(t.url);
  toast(T('Lien copié'), { ms: 1500, key: 'copy' });
}

// Zoom mémorisé par site (comme Chrome) : tous les onglets du site le suivent, et il est gardé
// d'une session à l'autre. Navigation privée : seulement pour l'onglet, rien n'est enregistré.
const zoomHost = (url) => C.hostOf(url || '') || '';
function siteZoomFor(id) {
  const t = state.tabs[id];
  if (!t) return 0;
  if (PRIVATE_WIN || isPrivateTab(id)) return rt(id).zoom || 0;
  return state.settings.siteZoom[zoomHost(t.url)] || 0;
}
function applySiteZoom(id) {
  const v = views.get(id);
  if (!v || !v.ready) return;
  const z = siteZoomFor(id);
  rt(id).zoom = z;
  if (safe(() => v.wv.getZoomLevel(), 0) !== z) safe(() => v.wv.setZoomLevel(z));
}

function zoom(delta) {
  const id = activeId();
  const v = views.get(id);
  if (!v || !v.ready) return;
  const r = rt(id);
  r.zoom = delta === 0 ? 0 : Math.max(-3, Math.min(4.5, safe(() => v.wv.getZoomLevel(), 0) + delta));
  safe(() => v.wv.setZoomLevel(r.zoom));
  const host = zoomHost(state.tabs[id].url);
  if (host && !PRIVATE_WIN && !isPrivateTab(id)) {
    if (r.zoom) state.settings.siteZoom[host] = r.zoom;
    else delete state.settings.siteZoom[host];
    save();
    // les autres onglets ouverts sur ce site suivent
    for (const other of views.keys()) if (other !== id && !isPrivateTab(other) && zoomHost((state.tabs[other] || {}).url) === host) applySiteZoom(other);
  }
  toast(T`Zoom ${Math.round(Math.pow(1.2, r.zoom) * 100)} %${host && r.zoom && !isPrivateTab(id) ? T` · gardé pour ${host}` : ''}`, { ms: 1400, key: 'zoom' });
}

function cycleTab(dir) {
  const order = C.visibleOrder(state);
  if (!order.length) return;
  const i = order.indexOf(activeId());
  const j = i < 0 ? 0 : (i + dir + order.length) % order.length;
  activate(order[j]);
}

// ---------------------------------------------------------------------------
// Ctrl+Tab : sélecteur d'onglets avec aperçus. Tant que Ctrl reste enfoncé, Tab avance
// (Maj+Tab recule) parmi les onglets actifs, du plus récent au plus ancien ; relâcher Ctrl
// va sur l'onglet choisi. Un Ctrl+Tab rapide revient donc à l'onglet précédent.
// Les touches arrivent du process principal (main.js, bindTabSwitcher), même si une page a le focus.
// ---------------------------------------------------------------------------
const thumbs = new Map(); // id d'onglet → aperçu (data: PNG)

function switcherIds() {
  const act = activeId();
  const ids = [...views.keys()].filter((id) => state.tabs[id] && C.locate(state, id));
  ids.sort((a, b) => (a === act ? -1 : b === act ? 1 : (state.tabs[b].lastActive || 0) - (state.tabs[a].lastActive || 0)));
  return ids.slice(0, 12);
}

function snapThumb(id) {
  const v = views.get(id);
  const wc = v && v.ready ? safe(() => v.wv.getWebContentsId(), null) : null;
  if (wc == null) return Promise.resolve(thumbs.get(id) || null);
  return A.thumb(wc)
    .then((url) => {
      if (url) thumbs.set(id, url);
      return url || thumbs.get(id) || null;
    })
    .catch(() => thumbs.get(id) || null);
}

// Une page cachée ne peut pas être photographiée : on garde l'aperçu des onglets visibles
// (après chargement, régulièrement tant que la fenêtre est au premier plan, et juste avant d'en partir).
function snapVisible() {
  if (document.hidden || !document.hasFocus()) return;
  for (const id of visibleIds()) if (views.has(id)) snapThumb(id);
}
setInterval(snapVisible, 6000);

function switcherStep(dir) {
  if (ui.overlay && !ui.switcher) return; // une fenêtre de Héon (réglages, ⌘T…) est déjà ouverte
  let sw = ui.switcher;
  if (!sw) {
    const ids = switcherIds();
    if (ids.length < 2) return;
    sw = ui.switcher = { ids, sel: dir > 0 ? 1 : ids.length - 1, el: null, timer: 0 };
    // un Ctrl+Tab bref ne fait pas clignoter le sélecteur : il n'apparaît qu'après 120 ms
    sw.timer = setTimeout(() => ui.switcher === sw && switcherShow(sw), 120);
    window.addEventListener('blur', switcherCancel, { once: true });
  } else {
    const n = sw.ids.length;
    sw.sel = (sw.sel + dir + n) % n;
    if (!sw.el) {
      clearTimeout(sw.timer);
      switcherShow(sw);
    }
  }
  switcherPaint(sw);
}

function switcherShow(sw) {
  const cards = sw.ids.map((id, i) => {
    const t = state.tabs[id];
    const img = h('div', { class: 'sw-thumb' });
    const paint = (url) => {
      if (url) {
        img.style.backgroundImage = T`url("${url}")`;
        img.style.backgroundColor = '#fff'; // fond par défaut d'une page web
        img.replaceChildren();
      }
      else img.replaceChildren(h('div', { class: 'sw-big' }, faviconEl(t)));
    };
    paint(thumbs.get(id));
    snapThumb(id).then((url) => ui.switcher === sw && paint(url));
    const card = h(
      'button',
      { class: 'sw-card', dataset: { i: String(i) } },
      img,
      h('div', { class: 'sw-title' }, faviconEl(t), h('span', null, displayTitle(t) || C.hostOf(t.url) || T('Nouvel onglet')))
    );
    card.addEventListener('mouseenter', () => {
      sw.sel = i;
      switcherPaint(sw);
    });
    card.addEventListener('click', () => {
      sw.sel = i;
      switcherCommit();
    });
    return card;
  });
  // Le focus ne bouge pas : relâcher Ctrl doit arriver là où Ctrl a été enfoncé.
  // Échap (annuler) et Entrée (valider) sont lus par le process principal.
  sw.el = h('div', { class: 'switcher' }, h('div', { class: 'sw-grid' }, ...cards));
  sw.el.addEventListener('mousedown', (e) => e.target === sw.el && switcherCancel());
  document.body.append(sw.el);
  switcherPaint(sw);
}

function switcherPaint(sw) {
  if (!sw.el) return;
  $$('.sw-card', sw.el).forEach((c, i) => {
    c.classList.toggle('sel', i === sw.sel);
    if (i === sw.sel) c.scrollIntoView({ block: 'nearest' });
  });
}

function switcherClose() {
  const sw = ui.switcher;
  if (!sw) return null;
  clearTimeout(sw.timer);
  window.removeEventListener('blur', switcherCancel);
  if (sw.el) sw.el.remove();
  ui.switcher = null;
  return sw;
}

function switcherCancel() {
  if (switcherClose()) focusActive();
}

function switcherCommit() {
  const sw = switcherClose();
  if (!sw) return;
  const id = sw.ids[sw.sel];
  if (id && state.tabs[id]) {
    activate(id); // (activate garde l'aperçu de l'onglet qu'on quitte)
  } else focusActive();
}

function splitWith(otherId) {
  const act = activeId();
  if (!state.tabs[otherId]) return;
  if (!act || act === otherId) return activate(otherId);
  state.split = { a: act, b: otherId, ratio: 0.5 };
  activate(otherId);
}

function toggleSplit() {
  if (shownSplit()) {
    state.split = null;
    commit();
    focusActive();
    return;
  }
  if (!activeId()) return openCmd('new');
  openCmd('split');
}

function toggleSidebar() {
  state.settings.sidebarVisible = !state.settings.sidebarVisible;
  ui.peek = false;
  applySidebar();
  save();
}

// ---------------------------------------------------------------------------
// dossiers, espaces
// ---------------------------------------------------------------------------
function inlineRename(row, current, done) {
  const span = row && row.querySelector('.title');
  if (!span) return done(null);
  ui.renaming = true;
  row.draggable = false;
  const input = h('input', { class: 'rename', value: current, spellcheck: 'false' });
  span.replaceWith(input);
  input.focus();
  input.select();
  let finished = false;
  const finish = (ok) => {
    if (finished) return;
    finished = true;
    ui.renaming = false;
    done(ok ? input.value.trim() : null);
  };
  input.addEventListener('keydown', (e) => {
    e.stopPropagation();
    if (e.key === 'Enter') {
      e.preventDefault();
      finish(true);
    } else if (e.key === 'Escape') {
      e.preventDefault();
      finish(false);
    }
  });
  input.addEventListener('blur', () => finish(true));
  for (const ev of ['click', 'mousedown', 'dblclick', 'dragstart']) input.addEventListener(ev, (e) => e.stopPropagation());
}

async function renameTab(id) {
  const t = state.tabs[id];
  if (!t) return;
  const row = $(`.row.tab[data-id="${CSS.escape(id)}"]`);
  const apply = (val) => {
    if (val !== null) t.customTitle = val && val !== t.title ? val : '';
    commit();
  };
  if (row) inlineRename(row, displayTitle(t), apply);
  else apply(await askText(T('Renommer l’onglet'), displayTitle(t)));
}

function renameFolder(fid) {
  const f = C.findFolder(state, fid);
  if (!f) return;
  render();
  const row = $(`.row.folder[data-fid="${CSS.escape(fid)}"]`);
  inlineRename(row, f.node.name, (val) => {
    if (val) f.node.name = val;
    commit();
  });
}

function newFolder(parent) {
  const f = C.createFolder(T('Nouveau dossier'));
  if (parent) {
    parent.children.push(f);
    parent.open = true;
  } else space().pinned.push(f);
  commit();
  renameFolder(f.id);
}

function newSpace() {
  if (PRIVATE_WIN) return toast(T('Pas d’espaces en navigation privée : ouvre une fenêtre normale (⌘N).'));
  editSpace(null);
}

function deleteSpace(id) {
  const sp = C.getSpace(state, id);
  if (!sp || state.spaces.length < 2) return;
  const ids = C.spaceTabIds(state, id);
  const ask = sp.private
    ? askConfirm(T('Fermer l’espace privé ?'), T('Ses onglets, cookies et données de navigation seront effacés.'), T('Fermer'))
    : askConfirm(T`Supprimer « ${sp.name} » ?`, ids.length ? T`${ids.length} onglet${ids.length > 1 ? 's' : ''} de cet espace seront supprimés.` : T('L’espace est vide.'), T('Supprimer'));
  ask.then(
    (ok) => {
      if (!ok) return;
      for (const t of ids) {
        forgetTab(t);
        destroyView(t);
        delete state.tabs[t];
      }
      if (sp.isolated || sp.private) A.clearPartition(spacePartition(sp));
      const i = state.spaces.indexOf(sp);
      state.spaces.splice(i, 1);
      delete state.activeTabBySpace[id];
      if (state.activeSpaceId === id) state.activeSpaceId = state.spaces[Math.max(0, i - 1)].id;
      commit();
    }
  );
}

function editSpace(id) {
  const existing = id ? C.getSpace(state, id) : null;
  const draft = existing
    ? { name: existing.name, emoji: existing.emoji, color: existing.color, isolated: !!existing.isolated, look: C.sanitizeLook(existing.look) }
    : { name: '', emoji: '', color: C.PALETTE[state.spaces.length % C.PALETTE.length].hex, isolated: false, look: C.sanitizeLook() };

  const preview = () => {
    paintLook(draft.color, draft.look);
    syncLook();
  };
  const name = h('input', { type: 'text', value: draft.name, placeholder: T('Travail, Perso, École…'), maxlength: '40' });
  const emoji = h('input', { type: 'text', class: 'emoji', value: draft.emoji, placeholder: '🙂', maxlength: '8' });
  const emojiBtn = h('button', { class: 'btn', title: T('Sélecteur d’emoji') }, '😀');
  emojiBtn.addEventListener('click', () => {
    emoji.focus();
    emoji.select();
    A.emojiPanel();
  });
  const sw = h('div', { class: 'swatches' });
  const pick = (c) => {
    draft.color = c;
    $$('.swatch', sw).forEach((s) => s.classList.toggle('sel', (s.dataset.c || '').toLowerCase() === c.toLowerCase()));
    preview();
  };
  for (const p of C.PALETTE) {
    const s = h('button', { class: 'swatch', title: p.name, style: { background: p.hex }, dataset: { c: p.hex } });
    s.addEventListener('click', () => pick(p.hex));
    sw.append(s);
  }
  const custom = h('input', { type: 'color', value: draft.color });
  custom.addEventListener('input', () => pick(custom.value.toUpperCase()));
  sw.append(h('label', { class: 'swatch custom', title: T('Couleur personnalisée') }, custom));

  // --- apparence : dégradé, intensité, fond, texte ---
  const L = draft.look;
  const range = (min, max, step, val, on) => {
    const r = h('input', { type: 'range', min, max, step, value: String(val) });
    r.addEventListener('input', () => {
      on(Number(r.value));
      preview();
    });
    return r;
  };
  const segOf = (opts, get, set) => {
    const el = h('div', { class: 'seg look-seg' });
    for (const [v, label] of opts) {
      const b = h('button', { dataset: { v } }, label);
      b.addEventListener('click', () => {
        set(v);
        preview();
      });
      el.append(b);
    }
    el.sync = () => $$('button', el).forEach((b) => b.classList.toggle('on', b.dataset.v === get()));
    return el;
  };
  const grad2 = h('input', { type: 'color', value: L.grad || '#F3A9C6' });
  grad2.addEventListener('input', () => {
    L.grad = grad2.value.toUpperCase();
    preview();
  });
  const fill = segOf(
    [['plain', T('Uni')], ['grad', T('Dégradé')], ['flow', T('Dégradé animé')]],
    () => (!L.grad ? 'plain' : L.anim ? 'flow' : 'grad'),
    (v) => {
      L.grad = v === 'plain' ? '' : L.grad || grad2.value.toUpperCase();
      L.anim = v === 'flow';
    }
  );
  const gradPick = h('label', { class: 'swatch custom look-grad', title: T('Seconde couleur du dégradé') }, grad2);
  const tint = range(30, 100, 1, Math.round(L.tint * 100), (v) => (L.tint = v / 100));
  const bgName = h('span', { class: 'muted look-bg-name' });
  const bgPick = h('button', { class: 'btn' }, T('Choisir une image ou une vidéo…'));
  const bgDel = h('button', { class: 'btn' }, T('Retirer'));
  bgPick.addEventListener('click', async () => {
    const r = await A.bg.pick();
    if (!r) return;
    if (r.error) return toast(r.error, { ms: 3000 });
    L.bg = { file: r.file, kind: r.kind, blur: L.bg ? L.bg.blur : 0, dim: L.bg ? L.bg.dim : 0.15 };
    preview();
  });
  bgDel.addEventListener('click', () => {
    L.bg = null;
    preview();
  });
  const blur = range(0, 40, 1, L.bg ? L.bg.blur : 0, (v) => L.bg && (L.bg.blur = v));
  const dim = range(0, 80, 1, Math.round((L.bg ? L.bg.dim : 0.15) * 100), (v) => L.bg && (L.bg.dim = v / 100));
  const bgOpts = h('div', { class: 'look-bg-opts' }, h('label', null, T('Flou'), blur), h('label', null, T('Assombrir'), dim));
  const text = segOf(
    [['auto', T('Auto')], ['light', T('Clair')], ['dark', T('Sombre')]],
    () => L.theme,
    (v) => (L.theme = v)
  );
  function syncLook() {
    fill.sync();
    text.sync();
    gradPick.style.display = L.grad ? '' : 'none';
    bgDel.style.display = L.bg ? '' : 'none';
    bgOpts.style.display = L.bg ? '' : 'none';
    bgName.textContent = L.bg ? (L.bg.kind === 'video' ? T('Vidéo') : /\.gif$/.test(L.bg.file) ? T('GIF animé') : T('Image')) : T('Aucun');
    if (L.bg) {
      blur.value = String(L.bg.blur);
      dim.value = String(Math.round(L.bg.dim * 100));
    }
  }

  const iso = addonRow(
    '🔒',
    T('Profil séparé'),
    T('Cookies, comptes et cache propres à cet espace : tu peux y être connecté à d’autres comptes. Les onglets de l’espace se rechargent au changement.'),
    draft.isolated,
    (v) => (draft.isolated = v)
  );

  const ok = h('button', { class: 'btn primary' }, existing ? T('Enregistrer') : T('Créer l’espace'));
  const cancel = h('button', { class: 'btn' }, T('Annuler'));
  const del = existing && state.spaces.length > 1 ? h('button', { class: 'btn danger left' }, T('Supprimer')) : null;
  const submit = () => {
    const n = name.value.trim() || (existing ? existing.name : T`Espace ${state.spaces.length + 1}`);
    const e = emoji.value.trim();
    if (existing) {
      const wasIsolated = !!existing.isolated;
      Object.assign(existing, { name: n, emoji: e, color: draft.color, isolated: draft.isolated, look: C.sanitizeLook(draft.look) });
      // retour au profil commun : on efface les données du profil séparé
      if (wasIsolated && !draft.isolated) A.clearPartition(`persist:space-${existing.id}`);
      if (wasIsolated !== draft.isolated) toast(draft.isolated ? T('Profil séparé activé : reconnecte-toi aux sites de cet espace.') : T('Retour au profil commun.'), { ms: 4500 });
    } else {
      const sp = C.createSpace(n, e, draft.color);
      sp.look = C.sanitizeLook(draft.look);
      if (draft.isolated) sp.isolated = true;
      state.spaces.push(sp);
      setSpace(sp.id);
    }
    closeOverlay();
    commit();
  };
  ok.addEventListener('click', submit);
  cancel.addEventListener('click', () => closeOverlay());
  if (del) del.addEventListener('click', () => {
    closeOverlay(true);
    deleteSpace(existing.id);
  });
  name.addEventListener('keydown', (e) => e.key === 'Enter' && submit());
  emoji.addEventListener('keydown', (e) => e.key === 'Enter' && submit());

  showOverlay(
    h(
      'div',
      { class: 'sheet modal' },
      h('h2', null, existing ? T('Modifier l’espace') : T('Nouvel espace')),
      h('p', { class: 'lead' }, T('Chaque espace a ses onglets épinglés, ses onglets du jour et sa couleur.')),
      field(T('Nom'), name),
      field(T('Icône'), h('div', { class: 'inline' }, emoji, emojiBtn)),
      field(T('Couleur'), sw),
      field(T('Remplissage'), h('div', { class: 'inline look-fill' }, fill, gradPick)),
      field(T('Intensité'), h('div', { class: 'look-range' }, tint)),
      field(T('Fond'), h('div', { class: 'look-bg' }, h('div', { class: 'inline' }, bgPick, bgDel, bgName), bgOpts)),
      field(T('Texte'), text),
      existing && existing.private ? h('p', { class: 'lead' }, T('🕶️ Espace privé : rien n’est gardé (historique, cookies, onglets). Tout disparaît à sa fermeture ou en quittant Héon.')) : h('div', { class: 'addon-list' }, iso),
      h('div', { class: 'actions' }, del, cancel, ok)
    ),
    { onClose: () => (applyTheme(), bgCleanup()) }
  );
  pick(draft.color);
  name.focus();
}

function field(label, el) {
  return h('div', { class: 'field' }, h('label', null, label), el);
}

// ---------------------------------------------------------------------------
// menus contextuels (natifs)
// ---------------------------------------------------------------------------
async function tabMenu(id) {
  const t = state.tabs[id];
  const loc = C.locate(state, id);
  if (!t || !loc) return;
  const loaded = views.has(id);
  const r = runtime.get(id) || {};
  const here = loc.spaceId || state.activeSpaceId;
  const others = state.spaces.filter((s) => s.id !== here);
  const act = activeId();
  const items = [
    { id: 'split', label: T('Ouvrir en split view'), enabled: !!act && act !== id },
    { type: 'separator' },
    { id: 'pin', label: loc.zone === 'today' ? T('Épingler') : T('Désépingler') },
    { id: 'fav', label: loc.zone === 'fav' ? T('Retirer des favoris') : T('Ajouter aux favoris') },
    t.pinnedUrl && !C.sameishUrl(t.url, t.pinnedUrl) ? { id: 'setpin', label: T('Garder cette page comme URL épinglée') } : null,
    others.length && loc.zone !== 'fav'
      ? { label: T('Déplacer vers'), submenu: others.map((s) => ({ id: 'move:' + s.id, label: (s.emoji ? s.emoji + '  ' : '') + s.name })) }
      : null,
    { type: 'separator' },
    { id: 'rename', label: T('Renommer…') },
    { id: 'dup', label: T('Dupliquer') },
    { id: 'copy', label: T('Copier le lien') },
    loaded ? { id: 'mute', label: r.muted ? T('Réactiver le son') : T('Couper le son') } : null,
    loaded ? { id: 'sleep', label: T('Mettre en veille') } : null,
    { type: 'separator' },
    loc.zone === 'today' ? { id: 'archive', label: T('Archiver') } : null,
    { id: 'close', label: loc.zone === 'today' ? T('Fermer') : T('Supprimer') },
  ].filter(Boolean);
  const c = await A.menu(items);
  if (!c) return;
  if (c.startsWith('move:')) {
    const to = c.slice(5);
    const zone = loc.zone === 'today' ? 'today' : 'pinned';
    const wasActive = act === id;
    C.moveTab(state, id, { zone, spaceId: to, index: zone === 'today' ? 0 : null });
    if (wasActive) {
      state.activeTabBySpace[here] = null;
      state.activeTabBySpace[to] = id;
    }
    toast(T`Déplacé vers ${C.getSpace(state, to).name}`, { ms: 1800 });
    return afterRemoval(wasActive);
  }
  switch (c) {
    case 'split':
      return splitWith(id);
    case 'pin':
      return togglePin(id);
    case 'fav':
      return toggleFav(id);
    case 'setpin':
      t.pinnedUrl = t.url;
      return commit();
    case 'rename':
      return renameTab(id);
    case 'dup':
      return duplicateTab(id);
    case 'copy':
      A.copy(t.url);
      return toast(T('Lien copié'), { ms: 1500, key: 'copy' });
    case 'mute':
      return toggleMute(id);
    case 'sleep': {
      const wasActive = act === id;
      destroyView(id);
      if (wasActive) state.activeTabBySpace[state.activeSpaceId] = null;
      return afterRemoval(wasActive);
    }
    case 'archive': {
      const wasActive = act === id;
      archiveTab(id);
      return afterRemoval(wasActive);
    }
    case 'close':
      return loc.zone === 'today' ? closeTab(id) : deleteTab(id);
  }
}

async function folderMenu(fid) {
  const f = C.findFolder(state, fid);
  if (!f) return;
  const ids = [];
  C.walk(f.node.children, (n) => {
    if (n.type === 'tab') ids.push(n.id);
  });
  const c = await A.menu([
    { id: 'rename', label: T('Renommer…') },
    { id: 'sub', label: T('Nouveau sous-dossier') },
    { id: 'openall', label: T`Charger les ${ids.length} onglets`, enabled: ids.length > 0 },
    { type: 'separator' },
    { id: 'ungroup', label: T('Dégrouper') },
    { id: 'del', label: T('Supprimer le dossier…') },
  ]);
  if (c === 'rename') renameFolder(fid);
  else if (c === 'sub') newFolder(f.node);
  else if (c === 'openall') {
    ids.forEach((id) => ensureView(state.tabs[id]));
    f.node.open = true;
    commit();
  } else if (c === 'ungroup') {
    f.arr.splice(f.index, 1, ...f.node.children);
    commit();
  } else if (c === 'del') {
    const ok = !ids.length || (await askConfirm(T`Supprimer « ${f.node.name} » ?`, T`Le dossier et ses ${ids.length} onglet${ids.length > 1 ? 's' : ''} seront supprimés.`, T('Supprimer')));
    if (!ok) return;
    const wasActive = ids.includes(activeId());
    for (const id of ids) {
      forgetTab(id);
      destroyView(id);
      delete state.tabs[id];
    }
    const again = C.findFolder(state, fid);
    if (again) again.arr.splice(again.index, 1);
    afterRemoval(wasActive);
  }
}

async function spaceMenu(id) {
  const i = state.spaces.findIndex((s) => s.id === id);
  const c = await A.menu([
    { id: 'edit', label: T('Modifier l’espace…') },
    { id: 'new', label: T('Nouvel espace…') },
    { id: 'folder', label: T('Nouveau dossier'), enabled: id === state.activeSpaceId },
    { type: 'separator' },
    { id: 'left', label: T('Déplacer à gauche'), enabled: i > 0 },
    { id: 'right', label: T('Déplacer à droite'), enabled: i < state.spaces.length - 1 },
    { type: 'separator' },
    { id: 'del', label: T('Supprimer l’espace…'), enabled: state.spaces.length > 1 },
  ]);
  if (c === 'edit') editSpace(id);
  else if (c === 'new') newSpace();
  else if (c === 'folder') newFolder();
  else if (c === 'left' || c === 'right') {
    const j = c === 'left' ? i - 1 : i + 1;
    const [sp] = state.spaces.splice(i, 1);
    state.spaces.splice(j, 0, sp);
    commit();
  } else if (c === 'del') deleteSpace(id);
}

async function backgroundMenu() {
  const c = await A.menu([
    { id: 'tab', label: T('Nouvel onglet') },
    { id: 'folder', label: T('Nouveau dossier') },
    { type: 'separator' },
    { id: 'edit', label: T('Modifier l’espace…') },
  ]);
  if (c === 'tab') openCmd('new');
  else if (c === 'folder') newFolder();
  else if (c === 'edit') editSpace(state.activeSpaceId);
}

// ---------------------------------------------------------------------------
// glisser-déposer
// ---------------------------------------------------------------------------
function dragStart(e, kind, id) {
  ui.drag = { kind, id };
  e.dataTransfer.effectAllowed = 'copyMove';
  e.dataTransfer.setData('text/x-arco', JSON.stringify({ kind, id }));
  if (kind === 'tab' && state.tabs[id]) {
    e.dataTransfer.setData('text/uri-list', state.tabs[id].url);
    e.dataTransfer.setData('text/plain', state.tabs[id].url);
  }
  const el = e.currentTarget;
  setTimeout(() => {
    el.classList.add('dragging');
    document.body.classList.add('dragging');
    if (kind === 'tab') document.body.classList.add('dragging-tab');
  });
}

function dragEnd() {
  ui.drag = null;
  document.body.classList.remove('dragging', 'dragging-tab');
  clearDrop();
  render();
}

function clearDrop() {
  ui.dropTarget = null;
  const line = $('#drop-line');
  line.style.display = 'none';
  $$('.drop-into, .space-dot.drop').forEach((el) => el.classList.remove('drop-into', 'drop'));
}

function hasUrl(e) {
  const types = [...((e.dataTransfer && e.dataTransfer.types) || [])];
  return types.includes('text/uri-list') || types.includes('text/plain');
}

function lastRowLine(zoneEl) {
  const rows = $$(T(':scope > .row, :scope > .children > .row'), zoneEl);
  const last = rows[rows.length - 1];
  return last ? { el: last, after: true } : null;
}

function computeDrop(e) {
  const drag = ui.drag;
  if (!drag && !hasUrl(e)) return null;
  const isFolder = !!drag && drag.kind === 'folder';
  const sp = space();
  const target = e.target instanceof Element ? e.target : e.target.parentElement;
  if (!target) return null;

  const dot = target.closest('.space-dot');
  if (dot) return drag && dot.dataset.space !== state.activeSpaceId ? { type: 'space', spaceId: dot.dataset.space, el: dot } : null;

  const fav = target.closest('.fav');
  if (fav) {
    if (isFolder) return null;
    const r = fav.getBoundingClientRect();
    const after = e.clientX > r.left + r.width / 2;
    return { type: 'pos', zone: 'fav', index: +fav.dataset.index + (after ? 1 : 0), line: { el: fav, vertical: true, after } };
  }
  if (target.closest('#favorites')) return isFolder ? null : { type: 'pos', zone: 'fav', index: null, mark: $('#favorites') };

  const row = target.closest('.row.tab, .row.folder');
  if (row && row.dataset.zone) {
    const r = row.getBoundingClientRect();
    const f = (e.clientY - r.top) / r.height;
    const zone = row.dataset.zone;
    const index = +row.dataset.index;
    const folderId = row.dataset.folder || null;
    if (isFolder && zone !== 'pinned') return null;
    if (row.dataset.kind === 'folder') {
      const fid = row.dataset.fid;
      if (isFolder && drag.id === fid) return null;
      if (f > 0.28 && f < 0.72) return { type: 'pos', zone: 'pinned', folderId: fid, index: null, mark: row };
      if (f >= 0.72) {
        const node = C.findFolder(state, fid);
        if (node && node.node.open && node.node.children.length) return { type: 'pos', zone: 'pinned', folderId: fid, index: 0, line: { el: row, after: true } };
        return { type: 'pos', zone: 'pinned', folderId, index: index + 1, line: { el: row, after: true } };
      }
      return { type: 'pos', zone: 'pinned', folderId, index, line: { el: row, after: false } };
    }
    const after = f >= 0.5;
    return { type: 'pos', zone, folderId, index: index + (after ? 1 : 0), line: { el: row, after } };
  }
  if (target.closest('.row.newtab, .divider')) return isFolder ? null : { type: 'pos', zone: 'today', index: 0, line: { el: $('.row.newtab'), after: true } };
  if (target.closest('.space-title')) return { type: 'pos', zone: 'pinned', index: 0, line: { el: target.closest('.space-title'), after: true } };
  const zoneEl = target.closest('.zone');
  if (zoneEl) {
    const zone = zoneEl.dataset.zone;
    if (isFolder && zone !== 'pinned') return null;
    const arr = zone === 'pinned' ? sp.pinned : sp.today;
    const line = lastRowLine(zoneEl);
    return { type: 'pos', zone, index: arr.length, line, mark: line ? null : zoneEl.querySelector('.hint') || zoneEl };
  }
  if (target.closest('#space-viewport') && !isFolder) {
    const zoneEl2 = $('.zone.today');
    return { type: 'pos', zone: 'today', index: sp.today.length, line: zoneEl2 && lastRowLine(zoneEl2) };
  }
  return null;
}

function showDrop(t) {
  $$('.drop-into, .space-dot.drop').forEach((el) => el.classList.remove('drop-into', 'drop'));
  const line = $('#drop-line');
  line.style.display = 'none';
  if (t.type === 'space') return t.el.classList.add('drop');
  if (t.mark) t.mark.classList.add('drop-into');
  if (t.line && t.line.el) {
    const sb = $('#sidebar').getBoundingClientRect();
    const r = t.line.el.getBoundingClientRect();
    line.style.display = 'block';
    if (t.line.vertical) {
      line.classList.add('v');
      line.style.left = (t.line.after ? r.right + 2 : r.left - 5) - sb.left + 'px';
      line.style.right = 'auto';
      line.style.top = r.top - sb.top + 'px';
    } else {
      line.classList.remove('v');
      line.style.left = r.left - sb.left + 6 + 'px';
      line.style.right = sb.right - r.right + 6 + 'px';
      line.style.top = (t.line.after ? r.bottom : r.top) - sb.top - 1 + 'px';
    }
  }
}

function onDragOver(e) {
  const t = computeDrop(e);
  ui.dropTarget = t;
  if (!t) {
    clearDrop();
    return;
  }
  e.preventDefault();
  e.dataTransfer.dropEffect = ui.drag ? 'move' : 'copy';
  showDrop(t);
}

function onDrop(e) {
  e.preventDefault();
  const t = ui.dropTarget || computeDrop(e);
  clearDrop();
  if (!t) return;
  const drag = ui.drag;
  if (!drag) {
    // lien déposé depuis une autre app
    const raw = (e.dataTransfer.getData('text/uri-list') || e.dataTransfer.getData('text/plain') || '').split('\n').find((l) => l.trim() && !l.startsWith('#'));
    const u = raw && C.toUrl(raw.trim(), state.settings.searchEngine);
    if (!u || u.search || t.type !== 'pos') return;
    const tab = C.createTab(u.url, '');
    state.tabs[tab.id] = tab;
    space().today.push(tab.id);
    C.moveTab(state, tab.id, { zone: t.zone, spaceId: state.activeSpaceId, folderId: t.folderId || null, index: t.index });
    return activate(tab.id);
  }
  if (t.type === 'space') {
    const dest = C.getSpace(state, t.spaceId);
    if (drag.kind === 'tab') {
      const group = dragGroup(drag.id);
      const wasActive = group.includes(activeId());
      let moved = 0;
      for (const id of group) {
        const loc = C.locate(state, id);
        if (!loc || loc.zone === 'fav') continue;
        const zone = loc.zone === 'today' ? 'today' : 'pinned';
        C.moveTab(state, id, { zone, spaceId: t.spaceId, index: zone === 'today' ? moved : null });
        moved++;
      }
      if (!moved) return;
      if (wasActive) state.activeTabBySpace[state.activeSpaceId] = null;
      clearSelection();
      toast(moved > 1 ? T`${moved} onglets déplacés vers ${dest.name}` : T`Déplacé vers ${dest.name}`, { ms: 1800 });
      return afterRemoval(wasActive);
    }
    C.moveFolder(state, drag.id, { zone: 'pinned', spaceId: t.spaceId });
    toast(T`Dossier déplacé vers ${dest.name}`, { ms: 1800 });
    return commit();
  }
  const target = { zone: t.zone, spaceId: state.activeSpaceId, folderId: t.folderId || null, index: t.index };
  if (drag.kind === 'tab') {
    const group = dragGroup(drag.id);
    if (group.length > 1) {
      moveTabsTo(group, target);
      clearSelection();
    } else C.moveTab(state, drag.id, target);
  } else C.moveFolder(state, drag.id, target);
  if (t.folderId) {
    const f = C.findFolder(state, t.folderId);
    if (f) f.node.open = true;
  }
  save();
}

// ---------------------------------------------------------------------------
// overlay, barre de commande, modales
// ---------------------------------------------------------------------------
function showOverlay(content, opts = {}) {
  closeOverlay(true);
  const ov = $('#overlay');
  ov.replaceChildren(content);
  ov.classList.add('show');
  document.body.classList.add('overlay-open');
  ui.overlay = { el: content, onClose: opts.onClose };
  ov.onmousedown = (e) => {
    if (e.target === ov) closeOverlay();
  };
}

function closeOverlay(silent) {
  if (!ui.overlay) return;
  const o = ui.overlay;
  ui.overlay = null;
  ui.cmd = null;
  const ov = $('#overlay');
  ov.classList.remove('show');
  ov.replaceChildren();
  document.body.classList.remove('overlay-open');
  if (o.onClose) o.onClose();
  if (!silent) focusActive();
}

function askText(title, value) {
  return new Promise((resolve) => {
    let result = null;
    const input = h('input', { type: 'text', value: value || '' });
    const ok = h('button', { class: 'btn primary' }, T('OK'));
    const cancel = h('button', { class: 'btn' }, T('Annuler'));
    const done = (v) => {
      result = v;
      closeOverlay();
    };
    ok.addEventListener('click', () => done(input.value.trim()));
    cancel.addEventListener('click', () => done(null));
    input.addEventListener('keydown', (e) => e.key === 'Enter' && done(input.value.trim()));
    showOverlay(h('div', { class: 'sheet modal' }, h('h2', null, title), h('div', { style: { height: '12px' } }), input, h('div', { class: 'actions' }, cancel, ok)), {
      onClose: () => resolve(result),
    });
    input.focus();
    input.select();
  });
}

function askConfirm(title, text, okLabel) {
  return new Promise((resolve) => {
    let result = false;
    const ok = h('button', { class: 'btn primary' }, okLabel || T('OK'));
    const cancel = h('button', { class: 'btn' }, T('Annuler'));
    ok.addEventListener('click', () => {
      result = true;
      closeOverlay();
    });
    cancel.addEventListener('click', () => closeOverlay());
    showOverlay(h('div', { class: 'sheet modal' }, h('h2', null, title), h('p', { class: 'lead' }, text), h('div', { class: 'actions' }, cancel, ok)), {
      onClose: () => resolve(result),
    });
    ok.focus();
  });
}

function openCmd(mode, prefill) {
  const t = state.tabs[activeId()];
  if (mode === 'edit' && !t) mode = 'new';
  const input = h('input', {
    type: 'text',
    spellcheck: 'false',
    placeholder: mode === 'split' ? T('Onglet ou URL à ouvrir à côté…') : mode === 'edit' ? T('Aller à…') : T('Rechercher ou saisir une URL…'),
  });
  const list = h('div', { class: 'cmd-list' });
  const badge = mode === 'edit' ? h('span', { class: 'mode' }, T('Onglet actuel')) : mode === 'split' ? h('span', { class: 'mode' }, T('Split view')) : null;
  const box = h('div', { class: 'sheet cmd' }, h('div', { class: 'cmd-input' }, icon('search'), input, badge), list);
  // pas utilisé dans la seconde qui suit la fermeture : le pré-rendu est abandonné
  showOverlay(box, { onClose: () => setTimeout(() => !ui.cmd && prerenderCancel(), 1500) });
  ui.cmd = { mode, input, list, items: [], sel: 0 };
  if (mode === 'edit') input.value = t.url;
  else if (prefill) input.value = prefill;
  input.addEventListener('input', (e) => {
    const c = ui.cmd;
    c.sel = 0;
    c.auto = null;
    const typed = input.value;
    // complète en ligne vers un site souvent visité (la partie ajoutée reste sélectionnée : il suffit de continuer à taper)
    if (c.mode !== 'edit' && e.inputType && e.inputType.startsWith('insert') && input.selectionStart === typed.length) {
      const ac = C.autocomplete(typed, history);
      if (ac && ac.rest) {
        c.auto = ac;
        input.value = typed + ac.rest;
        input.setSelectionRange(typed.length, input.value.length);
      }
    }
    c.typed = typed;
    refreshCmd();
  });
  input.addEventListener('keydown', cmdKeys);
  refreshCmd();
  input.focus();
  input.select();
}

function refreshCmd() {
  const c = ui.cmd;
  if (!c) return;
  c.items = buildResults((c.typed != null ? c.typed : c.input.value).trim(), c.mode, c.auto);
  c.sel = Math.min(c.sel, Math.max(0, c.items.length - 1));
  c.list.replaceChildren();
  let section = null;
  c.items.forEach((it, i) => {
    if (it.section && it.section !== section) {
      c.list.append(h('div', { class: 'cmd-section' }, it.section));
      section = it.section;
    }
    const el = h(
      'div',
      { class: cls('cmd-item', i === c.sel && 'sel') },
      it.iconEl || icon(it.icon || 'tab'),
      h('div', { class: 'lbl' }, h('span', { class: 'main' }, it.label), it.sub ? h('span', { class: 'sub' }, it.sub) : null),
      it.kind ? h('span', { class: 'kind' }, it.kind) : null
    );
    el.addEventListener('mousemove', () => {
      if (c.sel !== i) {
        c.sel = i;
        updateSel();
      }
    });
    el.addEventListener('mousedown', (e) => e.preventDefault());
    el.addEventListener('click', () => runCmdItem(it));
    c.list.append(el);
  });
  speculate();
}

// ---------------------------------------------------------------------------
// vitesse : pré-connexion et pré-rendu de la suggestion choisie (comme la barre d'adresse de Chrome)
// - pré-connexion (DNS + TLS) vers la suggestion sélectionnée et la 1re, dès qu'on tape ;
// - pré-rendu : un site que tu visites souvent est chargé en coulisse (onglet caché, son coupé) ;
//   Entrée l'affiche alors tout de suite. Abandonné s'il n'est pas utilisé.
// ---------------------------------------------------------------------------
const pre = { url: null, partition: null, pane: null, wv: null, progress: null, ready: false, title: '', favicon: '', loading: false, timer: 0 };
let specT = 0;
const newTabPartition = () => (PRIVATE_WIN ? `private-${PRIVATE_ID}` : spacePartition(space()));

function speculate() {
  clearTimeout(specT);
  const c = ui.cmd;
  if (!c) return;
  const sel = c.items[c.sel];
  const urls = [sel, c.items[0]].filter((it) => it && it.url && /^https?:/i.test(it.url)).map((it) => it.url);
  if (!urls.length) return;
  const partition = newTabPartition();
  A.preconnect([...new Set(urls)], partition);
  if (c.mode === 'edit' || !sel || !sel.url || sel.search) return;
  specT = setTimeout(() => ui.cmd && prerenderStart(sel.url, partition, !!sel.auto), 220);
}

// Pré-rendu seulement pour une adresse https déjà visitée plusieurs fois (ou un favori / onglet épinglé connu)
function worthPrerender(url, auto) {
  if (!/^https:/i.test(url)) return false;
  if (auto) return true; // complétion : site déjà visité au moins 2 fois
  const he = histIndex.get(url) || histIndex.get(url + '/') || histIndex.get(url.replace(/\/$/, ''));
  return !!(he && (he.visits || 0) >= 2);
}

// Onglet en veille survolé dans la sidebar : on commence à le charger (son coupé) avant le clic
let warmBudget = { n: 0, t: 0 };
function warmOnHover(el, id) {
  let timer = 0;
  el.addEventListener('mouseenter', () => {
    clearTimeout(timer);
    timer = setTimeout(() => {
      const t = state.tabs[id];
      if (!t || views.has(id) || !/^https?:/i.test(t.url || '')) return;
      const now = Date.now();
      if (now - warmBudget.t > 5000) warmBudget = { n: 0, t: now };
      if (++warmBudget.n > 3) return; // pas plus de 3 réveils par 5 s (survol rapide de la liste)
      rt(id).warm = true;
      rt(id).hold = true;
      const v = ensureView(t);
      if (v) v.wv.addEventListener('dom-ready', () => rt(id).warm && safe(() => v.wv.setAudioMuted(true)), { once: true });
    }, 110);
  });
  el.addEventListener('mouseleave', () => clearTimeout(timer));
}

// Au démarrage : connexions ouvertes vers les 6 sites les plus visités (ils s'ouvrent ensuite sans attente réseau)
function warmFrequentSites() {
  if (PRIVATE_WIN) return;
  const byOrigin = new Map();
  for (const e of history) {
    if (!/^https:/i.test(e.url || '')) continue;
    let o;
    try {
      o = new URL(e.url).origin;
    } catch (_) {
      continue;
    }
    byOrigin.set(o, (byOrigin.get(o) || 0) + (e.visits || 1));
  }
  const top = [...byOrigin].filter(([, n]) => n >= 3).sort((a, b) => b[1] - a[1]).slice(0, 6).map(([o]) => o);
  if (top.length) A.preconnect(top.slice(0, 3), newTabPartition());
  if (top.length > 3) A.preconnect(top.slice(3), newTabPartition());
}

function prerenderStart(url, partition, auto) {
  if (pre.wv && pre.url === url && pre.partition === partition) return;
  if (!worthPrerender(url, auto)) return;
  prerenderCancel();
  const wv = document.createElement('webview');
  wv.setAttribute('allowpopups', '');
  wv.setAttribute('plugins', '');
  if (partition) wv.setAttribute('partition', partition);
  wv.setAttribute('src', url);
  const progress = h('div', { class: 'progress' });
  const pane = h('div', { class: 'pane hidden prerender' }, progress, wv);
  Object.assign(pre, { url, partition, pane, wv, progress, ready: false, title: '', favicon: '', loading: true });
  const mine = () => pre.wv === wv;
  wv.addEventListener('did-attach', () => {
    if (!mine()) return;
    safe(() => wv.setAudioMuted(true));
    holdMedia(wv, true);
  });
  wv.addEventListener('dom-ready', () => {
    if (!mine()) return;
    pre.ready = true;
    safe(() => wv.setAudioMuted(true));
  });
  wv.addEventListener('page-title-updated', (e) => mine() && (pre.title = e.title));
  wv.addEventListener('page-favicon-updated', (e) => mine() && e.favicons && e.favicons[0] && (pre.favicon = e.favicons[0]));
  wv.addEventListener('did-stop-loading', () => mine() && (pre.loading = false));
  wv.addEventListener('did-fail-load', (e) => mine() && e.isMainFrame && e.errorCode !== -3 && prerenderCancel());
  $('#views').append(pane);
  pre.timer = setTimeout(prerenderCancel, 30e3); // pas utilisé en 30 s : on libère
}

function prerenderCancel() {
  clearTimeout(pre.timer);
  if (pre.pane) pre.pane.remove();
  Object.assign(pre, { url: null, partition: null, pane: null, wv: null, progress: null, ready: false, title: '', favicon: '', loading: false });
}

// Appelé par ensureView : si l'onglet demandé est celui qui a été pré-rendu, on le reprend tel quel
function prerenderAdopt(t, partition) {
  if (!pre.wv || pre.url !== t.url || pre.partition !== partition) return null;
  clearTimeout(pre.timer);
  const { pane, wv, progress } = pre;
  pane.classList.remove('prerender');
  pane.dataset.id = t.id;
  const v = { pane, wv, progress, ready: pre.ready, err: null, partition };
  const cur = pre.ready ? safe(() => wv.getURL(), '') : '';
  if (cur && /^https?:/i.test(cur)) t.url = cur;
  if (pre.title) t.title = pre.title;
  if (pre.favicon) t.favicon = pre.favicon;
  const loading = pre.loading;
  Object.assign(pre, { url: null, partition: null, pane: null, wv: null, progress: null, ready: false, title: '', favicon: '', loading: false });
  views.set(t.id, v);
  bindView(t.id, v);
  rt(t.id).hold = true; // ses médias attendaient : libérés dès qu'il s'affiche (autoPip)
  if (v.ready) safe(() => wv.setAudioMuted(!!rt(t.id).muted));
  else wv.addEventListener('dom-ready', () => safe(() => wv.setAudioMuted(!!rt(t.id).muted)), { once: true });
  rt(t.id).loading = loading;
  if (loading) progress.classList.add('on');
  if (!isPrivateTab(t.id)) recordHistory(t.url, t.title, true, t.favicon);
  save();
  return v;
}

function updateSel() {
  const c = ui.cmd;
  $$('.cmd-item', c.list).forEach((el, i) => {
    el.classList.toggle('sel', i === c.sel);
    if (i === c.sel) el.scrollIntoView({ block: 'nearest' });
  });
  speculate();
}

function cmdKeys(e) {
  const c = ui.cmd;
  if (!c) return;
  const n = Math.max(1, c.items.length);
  if (e.key === 'ArrowDown' || (e.ctrlKey && e.key === 'n')) {
    e.preventDefault();
    c.sel = (c.sel + 1) % n;
    updateSel();
  } else if (e.key === 'ArrowUp' || (e.ctrlKey && e.key === 'p')) {
    e.preventDefault();
    c.sel = (c.sel - 1 + n) % n;
    updateSel();
  } else if (e.key === 'Enter') {
    e.preventDefault();
    const it = c.items[c.sel];
    if (it) runCmdItem(it);
  } else if (e.key === 'Escape') {
    e.preventDefault();
    closeOverlay();
  }
}

function runCmdItem(it) {
  const mode = ui.cmd ? ui.cmd.mode : 'new';
  closeOverlay(true);
  it.run(mode);
  if (!ui.overlay) focusActive();
}

function kindOf(id) {
  const loc = C.locate(state, id);
  if (!loc) return T('Onglet');
  const base = loc.zone === 'fav' ? T('Favori') : loc.zone === 'pinned' ? T('Épinglé') : T('Onglet');
  if (loc.spaceId && loc.spaceId !== state.activeSpaceId) {
    const sp = C.getSpace(state, loc.spaceId);
    return `${base} · ${sp.emoji || ''}${sp.emoji ? ' ' : ''}${sp.name}`;
  }
  return base;
}

function actionList() {
  const id = activeId();
  const t = state.tabs[id];
  const loc = id && C.locate(state, id);
  const k = (mac, other) => (isMac ? mac : other);
  const list = [
    { label: T('Nouvel espace'), icon: 'space', hint: k('⌃⌘N', ''), featured: true, run: newSpace },
    { label: shownSplit() ? T('Quitter le split view') : T('Split view'), icon: 'split', hint: '⌃⇧=', featured: !!t, run: toggleSplit },
    { label: T('Archive et historique'), icon: 'archive', hint: k('⌘Y', 'Ctrl+Y'), featured: true, run: () => openArchive() },
    { label: T('Importer depuis Arc'), icon: 'download', featured: !state.importedArc, run: importArc },
    { label: T('Nouveau dossier'), icon: 'folder', hint: k('⌥⌘N', ''), run: () => newFolder() },
    { label: T('Afficher/masquer la sidebar'), icon: 'sidebar', hint: k('⌘S', 'Ctrl+S'), run: toggleSidebar },
    { label: T('Modifier l’espace'), icon: 'space', run: () => editSpace(state.activeSpaceId) },
    { label: T('Apparence : couleurs et fond d’écran de l’espace'), icon: 'space', run: () => editSpace(state.activeSpaceId) },
    { label: T('Réglages'), icon: 'settings', hint: k('⌘,', 'Ctrl+,'), run: openSettings },
    { label: T('Mode sombre pour ce site'), icon: 'moon', hint: k('⌥⌘D', 'Ctrl+Alt+D'), run: toggleDarkSite },
    { label: T('Mode sombre pour tous les sites'), icon: 'moon', run: () => toggleDarkAll() },
    { label: T('Capture d’écran'), icon: 'camera', hint: k('⇧⌘2', 'Ctrl+Maj+2'), run: startScreenshot },
    { label: T('Raccourcis clavier'), icon: 'keyboard', run: openShortcuts },
    { label: T('Effacer les données de navigation'), icon: 'clock', hint: k('⇧⌘⌫', 'Ctrl+Maj+Suppr'), run: openClearData },
    { label: T('Addons'), icon: 'bolt', hint: k('⇧⌘A', 'Ctrl+Maj+A'), run: openAddons },
    { label: T('Nouvel espace privé'), icon: 'space', hint: k('⇧⌘P', 'Ctrl+Maj+P'), run: newPrivateSpace },
    { label: T('Mots de passe'), icon: 'key', hint: k('⌥⌘P', 'Ctrl+Alt+P'), run: openPasswords },
    { label: T('Générer un mot de passe fort (copié)'), icon: 'key', run: copyStrongPassword },
    { label: T('État du moteur (Electron / Chromium)'), icon: 'shield', run: () => showEngine(null, true) },
    { label: T('Importer depuis un autre navigateur (Chrome, Safari…)'), icon: 'download', run: importBrowser },
    { label: T('Téléchargements'), icon: 'download', hint: k('⌥⌘L', 'Ctrl+Alt+L'), run: openDownloads },
    { label: T('Nouvelle fenêtre'), icon: 'window', hint: k('⌘N', 'Ctrl+N'), run: () => A.newWindow() },
    { label: T('Nouvelle fenêtre de navigation privée'), icon: 'shield', hint: k('⇧⌘N', 'Ctrl+Maj+N'), run: () => A.privateWindow() },
    { label: T('Extensions'), icon: 'puzzle', run: openExtensions },
    { label: T('Ajouter une extension du Chrome Web Store'), icon: 'puzzle', run: addExtensionFromStore },
    { label: T('Liens des autres apps (Little Héon, règles)'), icon: 'link', run: openLinkSettings },
    { label: T('Rouvrir l’onglet fermé'), icon: 'reset', hint: k('⇧⌘T', 'Ctrl+Maj+T'), run: reopenClosed },
    { label: T('Effacer les onglets du jour'), icon: 'archive', run: clearToday },
    { label: T('Définir comme navigateur par défaut'), icon: 'globe', run: setDefaultBrowser },
    { label: T('Charger une extension (dossier décompressé)'), icon: 'sparkle', run: loadExtension },
  ];
  if (t) {
    list.push(
      { label: T('Copier le lien'), icon: 'link', hint: k('⇧⌘C', 'Ctrl+Maj+C'), run: copyUrl },
      { label: loc && loc.zone === 'today' ? T('Épingler l’onglet') : T('Désépingler l’onglet'), icon: 'pin', hint: k('⌘D', 'Ctrl+D'), run: () => togglePin(id) },
      { label: loc && loc.zone === 'fav' ? T('Retirer des favoris') : T('Ajouter aux favoris'), icon: 'star', run: () => toggleFav(id) },
      { label: T('Dupliquer l’onglet'), icon: 'tab', run: () => duplicateTab(id) },
      { label: T('Renommer l’onglet'), icon: 'tab', run: () => renameTab(id) },
      { label: T('Rechercher dans la page'), icon: 'search', hint: k('⌘F', 'Ctrl+F'), run: openFind },
      { label: T('Imprimer'), icon: 'file', hint: k('⌘P', 'Ctrl+P'), run: printActive },
      ...(isMac && /^https?:/i.test(t.url) ? [{ label: T('Partager… (AirDrop, Messages, Mail…)'), icon: 'share', run: () => A.share(t.url) }] : []),
      ...(/^https?:/i.test(t.url) ? [{ label: readers.has(t.id) ? T('Quitter le mode lecture') : T('Mode lecture'), icon: 'book', hint: k('⌥⌘R', 'Ctrl+Alt+R'), run: toggleReader }] : []),
      ...(/^https?:/i.test(t.url) ? [{ label: T('Traduire la page'), icon: 'translate', hint: k('⌥⌘T', 'Ctrl+Alt+T'), run: translateActive }] : []),
      ...(/^https?:/i.test(t.url) ? [{ label: T`Booster ${C.hostOf(t.url)} (CSS / JS perso)`, icon: 'sparkle', run: () => openBoost() }] : []),
      ...(/^https?:/i.test(t.url) ? [{ label: T('Ouvrir dans Peek'), icon: 'tab', run: () => openPeek(t.url) }] : []),
      { label: T('Outils de développement'), icon: 'settings', hint: k('⌥⌘I', 'Ctrl+Maj+I'), run: () => handleCommand('devtools') },
      { label: T('Ouvrir dans le navigateur système'), icon: 'globe', run: () => A.openExternal(t.url) }
    );
  }
  for (const sp of state.spaces) if (sp.id !== state.activeSpaceId) list.push({ label: T`Aller à l’espace ${sp.name}`, icon: 'space', run: () => switchSpace(sp.id) });
  return list;
}

function tabResult(id, run, section) {
  const t = state.tabs[id];
  return { label: displayTitle(t), sub: C.hostOf(t.url), iconEl: faviconEl(t), kind: kindOf(id), section, run };
}

function buildResults(q, mode, auto) {
  const items = buildResultsBase(q, mode);
  if (!auto || mode === 'edit') return items;
  // la complétion devient le 1er choix (Entrée y va)
  const run = (m) => (m === 'split' ? openUrl(auto.url, { target: 'split' }) : openUrl(auto.url));
  const first = { label: auto.display, sub: '', icon: 'globe', kind: T('Ouvrir'), url: auto.url, auto: true, run };
  return [first, ...items.filter((it) => it.url !== auto.url)];
}

function buildResultsBase(q, mode) {
  const engKey = state.settings.searchEngine;
  const eng = C.ENGINES[engKey] || C.ENGINES.google;
  const act = activeId();
  const openWith = (url) => (m) => {
    if (m === 'edit' && act) navigate(act, url);
    else if (m === 'split') openUrl(url, { target: 'split' });
    else openUrl(url);
  };
  const switchTo = (id) => (m) => (m === 'split' ? splitWith(id) : activate(id));
  const action = (a) => ({ label: a.label, sub: a.hint, icon: a.icon || 'bolt', kind: T('Action'), run: () => a.run() });

  if (q.startsWith('>')) {
    const qq = q.slice(1).trim();
    return actionList()
      .map((a) => ({ a, s: qq ? C.score(qq, a.label) : 1 }))
      .filter((x) => x.s > 0)
      .sort((x, y) => y.s - x.s)
      .slice(0, 14)
      .map((x) => action(x.a));
  }

  if (!q) {
    const out = [];
    const recent = C.allTabIds(state)
      .filter((id) => id !== act && state.tabs[id])
      .sort((a, b) => (state.tabs[b].lastActive || 0) - (state.tabs[a].lastActive || 0))
      .slice(0, 6);
    for (const id of recent) out.push(tabResult(id, switchTo(id), T('Récents')));
    if (mode === 'new') for (const a of actionList().filter((x) => x.featured)) out.push(Object.assign(action(a), { section: T('Actions') }));
    return out;
  }

  const u = C.toUrl(q, engKey);
  const top = {
    label: u.search ? q : u.url,
    sub: u.search ? `— ${eng.name}` : '',
    icon: u.search ? 'search' : 'globe',
    kind: mode === 'edit' ? T('Aller') : u.search ? T('Rechercher') : T('Ouvrir'),
    url: u.url,
    search: !!u.search,
    run: openWith(u.url),
  };

  const cands = [];
  const openUrls = new Set();
  for (const id of C.allTabIds(state)) {
    const t = state.tabs[id];
    if (!t) continue;
    openUrls.add(t.url);
    if (id === act) continue;
    const s = Math.max(C.score(q, displayTitle(t)), C.score(q, t.url) * 0.85);
    if (s > 0) cands.push({ s: s + 6, item: tabResult(id, switchTo(id)) });
  }
  for (const e of history) {
    if (openUrls.has(e.url)) continue;
    const s = Math.max(C.score(q, e.title), C.score(q, e.url) * 0.9);
    if (s > 0) cands.push({ s: s + Math.min(5, Math.log2(1 + (e.visits || 1))), item: { label: e.title || e.url, sub: C.hostOf(e.url), iconEl: favImg(e.url, e.favicon, e.title), kind: T('Historique'), url: e.url, run: openWith(e.url) } });
  }
  for (const a of state.archive) {
    if (openUrls.has(a.url)) continue;
    const s = Math.max(C.score(q, a.title), C.score(q, a.url) * 0.85);
    if (s > 0) cands.push({ s: s - 1, item: { label: a.title || a.url, sub: C.hostOf(a.url), iconEl: favImg(a.url, a.favicon, a.title), kind: T('Archive'), url: a.url, run: () => (mode === 'new' ? restoreArchived(a) : openWith(a.url)(mode)) } });
  }
  if (mode === 'new') {
    for (const a of actionList()) {
      const s = C.score(q, a.label);
      if (s > 0) cands.push({ s: s + 2, item: action(a) });
    }
  }
  cands.sort((a, b) => b.s - a.s);
  const seen = new Set();
  const picked = [];
  for (const c of cands) {
    const key = c.item.kind + '|' + c.item.label + '|' + (c.item.sub || '');
    if (seen.has(key)) continue;
    seen.add(key);
    picked.push(c);
    if (picked.length >= 9) break;
  }
  const out = [];
  if (u.search && picked[0] && picked[0].s >= 27 && picked[0].item.kind !== T('Historique')) out.push(picked.shift().item);
  out.push(top, ...picked.map((c) => c.item));
  return out;
}

// ---------------------------------------------------------------------------
// recherche dans la page
// ---------------------------------------------------------------------------
function openFind() {
  const id = activeId();
  const v = views.get(id);
  if (!v || !v.ready) return;
  if (ui.find && ui.find.id === id) {
    ui.find.input.focus();
    ui.find.input.select();
    return;
  }
  closeFind();
  const input = h('input', { type: 'text', placeholder: T('Rechercher dans la page'), spellcheck: 'false' });
  const count = h('span', { class: 'count' });
  const prev = h('button', { class: 'ibtn', title: T('Précédent (⇧⏎)') }, icon('up'));
  const next = h('button', { class: 'ibtn', title: T('Suivant (⏎)') }, icon('down'));
  const close = h('button', { class: 'ibtn', title: T('Fermer (Échap)') }, icon('x'));
  const bar = h('div', { class: 'sheet findbar' }, input, count, prev, next, close);
  v.pane.append(bar);
  ui.find = { id, bar, input, count };
  const go = (forward, fresh) => {
    const text = input.value;
    if (!text) {
      safe(() => v.wv.stopFindInPage('clearSelection'));
      count.textContent = '';
      return;
    }
    safe(() => v.wv.findInPage(text, { forward, findNext: fresh }));
  };
  input.addEventListener('input', () => go(true, true));
  input.addEventListener('keydown', (e) => {
    e.stopPropagation();
    if (e.key === 'Enter') {
      e.preventDefault();
      go(!e.shiftKey, false);
    } else if (e.key === 'Escape') {
      e.preventDefault();
      closeFind(true);
    }
  });
  prev.addEventListener('click', () => go(false, false));
  next.addEventListener('click', () => go(true, false));
  close.addEventListener('click', () => closeFind(true));
  input.focus();
}

function closeFind(refocus) {
  const f = ui.find;
  if (!f) return;
  ui.find = null;
  const v = views.get(f.id);
  if (v && v.ready) safe(() => v.wv.stopFindInPage('clearSelection'));
  f.bar.remove();
  if (refocus) focusActive();
}

// ---------------------------------------------------------------------------
// archive, réglages, accueil, import
// ---------------------------------------------------------------------------
function ago(ts) {
  if (!ts) return '';
  const d = (Date.now() - ts) / 1000;
  if (d < 60) return T('à l’instant');
  if (d < 3600) return `${Math.floor(d / 60)} min`;
  if (d < 86400) return `${Math.floor(d / 3600)} h`;
  if (d < 172800) return 'hier';
  if (d < 7 * 86400) return `${Math.floor(d / 86400)} j`;
  return new Date(ts).toLocaleDateString(HeonI18n.locale(), { day: 'numeric', month: 'short' });
}

function openArchive(tab) {
  let cur = tab || 'archive';
  const bA = h('button', null, T('Archive'));
  const bH = h('button', null, T('Historique'));
  const seg = h('div', { class: 'seg' }, bA, bH);
  const search = h('input', { type: 'text', placeholder: T('Filtrer…') });
  const list = h('div', { class: 'list' });
  const info = h('div', { class: 'muted' });
  const draw = () => {
    bA.classList.toggle('on', cur === 'archive');
    bH.classList.toggle('on', cur === 'history');
    const hrs = state.settings.archiveAfterHours;
    info.textContent =
      cur === 'archive'
        ? hrs
          ? T`Les onglets du jour inactifs depuis ${hrs >= 24 ? hrs / 24 + T(' j') : hrs + ' h'} arrivent ici. Clic pour restaurer.`
          : T('Archivage automatique désactivé (Réglages).')
        : T`${history.length} pages visitées.`;
    const q = search.value.trim();
    const src =
      cur === 'archive'
        ? state.archive.map((a) => ({ ref: a, url: a.url, title: a.title, favicon: a.favicon, when: a.archivedAt }))
        : history.map((e) => ({ url: e.url, title: e.title, favicon: e.favicon, when: e.last }));
    const rows = (q ? src.filter((x) => C.score(q, x.title) || C.score(q, x.url)) : src).slice(0, 400);
    if (!rows.length) return list.replaceChildren(h('div', { class: 'empty-list' }, cur === 'archive' ? T('L’archive est vide.') : T('Aucun historique.')));
    list.replaceChildren(
      ...rows.map((x) => {
        const el = h('div', { class: 'li', title: x.url }, favImg(x.url, x.favicon, x.title), h('span', { class: 't' }, x.title || x.url), h('span', { class: 'u' }, C.hostOf(x.url)), h('span', { class: 'd' }, ago(x.when)));
        el.addEventListener('click', () => {
          closeOverlay(true);
          if (x.ref) restoreArchived(x.ref);
          else openUrl(x.url);
        });
        return el;
      })
    );
  };
  bA.addEventListener('click', () => {
    cur = 'archive';
    draw();
  });
  bH.addEventListener('click', () => {
    cur = 'history';
    draw();
  });
  search.addEventListener('input', draw);
  search.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') {
      const first = $('.li', list);
      if (first) first.click();
    }
  });
  showOverlay(h('div', { class: 'sheet modal wide' }, h('h2', null, T('Archive et historique')), seg, search, h('div', { style: { height: '8px' } }), info, list));
  draw();
  search.focus();
}

function openSettings() {
  const s = state.settings;
  const sel = (opts, value, onChange) => {
    const el = h('select', null, ...opts.map(([v, l]) => h('option', { value: String(v), selected: String(v) === String(value) ? '' : null }, l)));
    el.addEventListener('change', () => {
      onChange(el.value);
      save();
    });
    return el;
  };
  const engine = sel(
    Object.entries(C.ENGINES).map(([k, v]) => [k, v.name]),
    s.searchEngine,
    (v) => (s.searchEngine = v)
  );
  const arch = sel(
    [
      [0, T('Jamais')],
      [6, T('6 heures')],
      [12, T('12 heures (comme Arc)')],
      [24, T('24 heures')],
      [168, T('7 jours')],
      [720, T('30 jours')],
    ],
    s.archiveAfterHours,
    (v) => (s.archiveAfterHours = +v)
  );
  const sleep = sel(
    [
      [0, T('Jamais')],
      [15, T('15 minutes')],
      [30, T('30 minutes')],
      [60, T('1 heure')],
      [240, T('4 heures')],
    ],
    s.sleepAfterMinutes,
    (v) => (s.sleepAfterMinutes = +v)
  );
  // Langue : automatique (celle du Mac), français ou anglais. Héon se recharge dans la nouvelle langue.
  const langSel = h(
    'select',
    null,
    h('option', { value: 'auto' }, T('Automatique (langue du Mac)')),
    h('option', { value: 'fr' }, 'Français'),
    h('option', { value: 'en' }, 'English')
  );
  A.langPref().then((v) => (langSel.value = v || 'auto'));
  langSel.addEventListener('change', async () => {
    toast(T('Héon va se recharger dans la nouvelle langue.'), { ms: 1500 });
    A.saveSync(C.persistable(state)); // rien n'est perdu : l'interface se recharge juste après
    await A.setLang(langSel.value);
  });
  const b = (ic, label, fn) => {
    const el = h('button', { class: 'btn' }, icon(ic), label);
    el.addEventListener('click', fn);
    return el;
  };
  const exts = s.extensions.length ? h('div', { class: 'muted' }, T('Extensions : ') + s.extensions.map((p) => p.split(/[\\/]/).pop()).join(', ')) : null;
  const close = h('button', { class: 'btn primary' }, T('Fermer'));
  close.addEventListener('click', () => closeOverlay());
  showOverlay(
    h(
      'div',
      { class: 'sheet modal' },
      h('h2', null, T('Réglages')),
      h('div', { style: { height: '12px' } }),
      field(T('Moteur de recherche'), engine),
      field(T('Langue'), langSel),
      field(T('Archiver les onglets du jour inactifs après'), arch),
      field(T('Mettre en veille les onglets inactifs après'), sleep),
      field(
        T('Outils'),
        h(
          'div',
          { class: 'stack' },
          b('download', T('Importer depuis Arc'), () => {
            closeOverlay(true);
            importArc();
          }),
          b('bolt', T('Addons (bloqueur, vitesse vidéo, YouTube, Voiranime)'), () => {
            closeOverlay(true);
            openAddons();
          }),
          b('settings', T('Mots de passe'), () => {
            closeOverlay(true);
            openPasswords();
          }),
          b('link', T('Liens des autres apps (Little Héon, règles par site)'), () => {
            closeOverlay(true);
            openLinkSettings();
          }),
          b('puzzle', T('Extensions'), () => {
            closeOverlay(true);
            openExtensions();
          }),
          b('download', T('Importer depuis Chrome, Brave, Edge, Safari…'), () => {
            closeOverlay(true);
            importBrowser();
          }),
          b('globe', T('Définir comme navigateur par défaut'), setDefaultBrowser),
          b('sparkle', T('Charger une extension (dossier décompressé)'), loadExtension),
          b('keyboard', T('Raccourcis clavier…'), () => {
            closeOverlay(true);
            openShortcuts();
          }),
          b('clock', T('Effacer les données de navigation…'), () => {
            closeOverlay(true);
            openClearData();
          })
        )
      ),
      exts,
      h('div', { class: 'actions' }, close)
    )
  );
}

// ---------------------------------------------------------------------------
// Mode sombre des sites (⌥⌘D) : réglage par site, ou pour tous les sites (voir addons/page.js, module 11)
// ---------------------------------------------------------------------------
async function toggleDarkSite() {
  const t = state.tabs[activeId()];
  const host = zoomHost(t && t.url);
  if (!host || !/^https?:/i.test(t.url)) return toast(T('Le mode sombre s’applique aux pages web'), { ms: 1800 });
  const cur = await A.addons.darkGet(host);
  if (!cur) return;
  const on = await A.addons.darkSet(host, !cur.on);
  toast(on ? T`Mode sombre pour ${host}` : T`Mode sombre retiré pour ${host}`, {
    ms: 2200,
    key: 'dark',
    action: cur.all ? null : { label: T('Tous les sites'), run: () => toggleDarkAll(true) },
  });
}
async function toggleDarkAll(force) {
  const cur = await A.addons.darkGet('');
  const on = await A.addons.darkAll(typeof force === 'boolean' ? force : !(cur && cur.all));
  toast(on ? T('Mode sombre pour tous les sites (⌥⌘D pour l’enlever sur un site)') : T('Mode sombre retiré pour tous les sites'), { ms: 2600, key: 'dark' });
}

// ---------------------------------------------------------------------------
// Capture d'écran (⇧⌘2) : glisser pour une zone, ou « Page visible » / « Page entière »
// ---------------------------------------------------------------------------
function startScreenshot() {
  if (ui.shot) return;
  const id = activeId();
  const v = views.get(id);
  const wcId = v && v.ready ? safe(() => v.wv.getWebContentsId(), null) : null;
  if (wcId == null) return toast(T('Ouvre une page pour la capturer'), { ms: 1800 });
  const box = v.wv.getBoundingClientRect();
  const sel = h('div', { class: 'shot-sel' });
  const hint = h('div', { class: 'shot-hint' }, T('Glisse pour choisir une zone · Échap pour annuler'));
  const mkBtn = (ic, label, fn) => {
    const b = h('button', null, icon(ic), label);
    b.addEventListener('click', (e) => {
      e.stopPropagation();
      fn();
    });
    return b;
  };
  const close = () => {
    if (!ui.shot) return;
    ui.shot.remove();
    ui.shot = null;
    focusActive();
  };
  const shoot = async (rect, full) => {
    close();
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    const r = await A.shot.capture(wcId, rect, full).catch(() => null);
    if (!r) return toast(T('Capture impossible sur cette page'), { ms: 2200 });
    toast(T`Capture copiée · ${r.width} × ${r.height}`, { ms: 6000, key: 'shot', action: { label: T('Enregistrer'), run: () => A.shot.save() } });
  };
  const bar = h(
    'div',
    { class: 'shot-bar' },
    mkBtn('camera', T('Page visible'), () => shoot(null, false)),
    mkBtn('download', T('Page entière'), () => shoot(null, true)),
    mkBtn('x', T('Annuler'), close)
  );
  const ov = h('div', { class: 'shot', tabindex: '-1', style: { left: box.left + 'px', top: box.top + 'px', width: box.width + 'px', height: box.height + 'px' } }, sel, hint, bar);
  let start = null;
  ov.addEventListener('mousedown', (e) => {
    if (e.button !== 0 || bar.contains(e.target)) return;
    start = { x: e.offsetX, y: e.offsetY };
    ov.classList.add('dragging');
  });
  ov.addEventListener('mousemove', (e) => {
    if (!start) return;
    const r = ov.getBoundingClientRect();
    const x = Math.min(Math.max(0, e.clientX - r.left), r.width);
    const y = Math.min(Math.max(0, e.clientY - r.top), r.height);
    Object.assign(sel.style, { left: Math.min(x, start.x) + 'px', top: Math.min(y, start.y) + 'px', width: Math.abs(x - start.x) + 'px', height: Math.abs(y - start.y) + 'px', display: 'block' });
  });
  window.addEventListener(
    'mouseup',
    function up() {
      if (!ui.shot || ui.shot !== ov) return window.removeEventListener('mouseup', up);
      if (!start) return;
      start = null;
      ov.classList.remove('dragging');
      const w = parseFloat(sel.style.width) || 0;
      const hgt = parseFloat(sel.style.height) || 0;
      if (w < 6 || hgt < 6) return (sel.style.display = 'none');
      window.removeEventListener('mouseup', up);
      shoot({ x: parseFloat(sel.style.left), y: parseFloat(sel.style.top), width: w, height: hgt }, false);
    }
  );
  ov.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      e.preventDefault();
      close();
    } else if (e.key === 'Enter') shoot(null, false);
  });
  ui.shot = ov;
  document.body.append(ov);
  ov.focus();
}

// ---------------------------------------------------------------------------
// Raccourcis clavier personnalisables (Réglages › Raccourcis clavier)
// ---------------------------------------------------------------------------
function accelLabel(a) {
  if (!a) return T('Aucun');
  const map = { CmdOrCtrl: isMac ? '⌘' : 'Ctrl', Cmd: '⌘', Ctrl: isMac ? '⌃' : 'Ctrl', Alt: isMac ? '⌥' : 'Alt', Shift: isMac ? '⇧' : 'Maj', Up: '↑', Down: '↓', Left: '←', Right: '→', Backspace: '⌫', Delete: '⌦', Enter: '↩', Tab: '⇥', Space: T('Espace'), Plus: '+' };
  const parts = a.split('+');
  const order = ['Ctrl', 'Alt', 'Shift', 'Cmd', 'CmdOrCtrl'];
  const mods = parts.slice(0, -1).sort((x, y) => order.indexOf(x) - order.indexOf(y));
  return [...mods, parts[parts.length - 1]].map((p) => map[p] || p).join(isMac ? '' : '+');
}
function accelFromEvent(e) {
  const c = e.code || '';
  const named = { Minus: '-', Equal: '=', BracketLeft: '[', BracketRight: ']', Semicolon: ';', Quote: "'", Comma: ',', Period: '.', Slash: '/', Backquote: '`', Backslash: '\\', Space: 'Space', Tab: 'Tab', Backspace: 'Backspace', Delete: 'Delete', Enter: 'Enter', ArrowUp: 'Up', ArrowDown: 'Down', ArrowLeft: 'Left', ArrowRight: 'Right' };
  const key = /^Key[A-Z]$/.test(c) ? c.slice(3) : /^Digit\d$/.test(c) ? c.slice(5) : /^F\d{1,2}$/.test(c) ? c : named[c];
  if (!key) return null;
  // une touche seule (ou avec ⇧) gênerait la saisie de texte : il faut ⌘, ⌃ ou ⌥ (sauf F1…F20)
  if (!e.metaKey && !e.ctrlKey && !e.altKey && !/^F\d/.test(key)) return null;
  return [e.metaKey && 'Cmd', e.ctrlKey && 'Ctrl', e.altKey && 'Alt', e.shiftKey && 'Shift', key].filter(Boolean).join('+');
}

async function openShortcuts() {
  const list = h('div', { class: 'sc-list' });
  let recording = null;
  const stopRec = () => {
    if (!recording) return;
    window.removeEventListener('keydown', recording.onKey, true);
    A.shortcuts.recording(false);
    recording = null;
  };
  const paint = async () => {
    const items = await A.shortcuts.list();
    const groups = new Map();
    for (const x of items || []) {
      if (!groups.has(x.menu)) groups.set(x.menu, []);
      groups.get(x.menu).push(x);
    }
    list.replaceChildren();
    for (const [menu, xs] of groups) {
      list.append(h('div', { class: 'sc-group' }, menu || T('Héon')));
      for (const x of xs) {
        const kbd = h('button', { class: cls('sc-key', x.now !== x.def && 'custom', !x.now && 'none') }, accelLabel(x.now));
        const reset = x.now !== x.def ? h('button', { class: 'sc-reset', title: T`Revenir à ${accelLabel(x.def)}` }, '↺') : null;
        kbd.addEventListener('click', () => {
          stopRec();
          kbd.textContent = T('Appuie sur les touches…');
          kbd.classList.add('rec');
          A.shortcuts.recording(true);
          const onKey = async (e) => {
            e.preventDefault();
            e.stopPropagation();
            if (['Meta', 'Control', 'Alt', 'Shift'].includes(e.key)) return; // on attend la vraie touche
            if (e.key === 'Escape') return stopRec(), paint();
            const accel = e.key === 'Backspace' && !e.metaKey && !e.ctrlKey && !e.altKey ? '' : accelFromEvent(e);
            if (accel === null) return (kbd.textContent = T('Ajoute ⌘, ⌃ ou ⌥…'));
            stopRec();
            const r = await A.shortcuts.set(x.cmd, accel);
            if (r && r.error) toast(r.error, { ms: 2200 });
            else if (r && r.freed && r.freed.length) toast(T`Retiré de : ${r.freed.join(', ')}`, { ms: 3000 });
            paint();
          };
          recording = { onKey };
          window.addEventListener('keydown', onKey, true);
        });
        if (reset)
          reset.addEventListener('click', async () => {
            stopRec();
            const r = await A.shortcuts.set(x.cmd, null);
            if (r && r.freed && r.freed.length) toast(T`Retiré de : ${r.freed.join(', ')}`, { ms: 3000 });
            paint();
          });
        list.append(h('div', { class: 'sc-row' }, h('span', { class: 'sc-label' }, x.label), reset, kbd));
      }
    }
  };
  const resetAll = h('button', { class: 'btn left' }, T('Tout réinitialiser'));
  resetAll.addEventListener('click', async () => {
    stopRec();
    await A.shortcuts.reset();
    paint();
  });
  const close = h('button', { class: 'btn primary' }, T('Fermer'));
  close.addEventListener('click', () => closeOverlay());
  showOverlay(
    h(
      'div',
      { class: 'sheet modal' },
      h('h2', null, T('Raccourcis clavier')),
      h('p', { class: 'lead' }, T('Clique sur un raccourci puis appuie sur la nouvelle combinaison. ⌫ : aucun raccourci, Échap : annuler.')),
      list,
      h('div', { class: 'actions' }, resetAll, close)
    ),
    { onClose: stopRec }
  );
  await paint();
}

// ---------------------------------------------------------------------------
// Effacer les données de navigation (⇧⌘⌫) : historique, cookies et données des sites, cache
// ---------------------------------------------------------------------------
function openClearData() {
  const PERIODS = [
    [3600e3, T('Dernière heure')],
    [86400e3, T('Dernières 24 heures')],
    [7 * 86400e3, T('7 derniers jours')],
    [28 * 86400e3, T('4 dernières semaines')],
    [0, T('Depuis toujours')],
  ];
  const period = h('select', null, ...PERIODS.map(([v, l]) => h('option', { value: String(v) }, l)));
  period.value = String(3600e3);
  const opt = { history: true, cookies: false, cache: true };
  const note = h('p', { class: 'muted clear-note' });
  const syncNote = () => {
    note.textContent = +period.value
      ? T('Cookies et données : seulement ceux des sites visités pendant cette période. Le cache est toujours vidé en entier.')
      : T('Tout est effacé : tu seras déconnecté de tous les sites.');
  };
  period.addEventListener('change', syncNote);
  syncNote();
  const row = (ico, name, desc, key) => addonRow(ico, name, desc, opt[key], (v) => (opt[key] = v));
  const go = h('button', { class: 'btn primary' }, T('Effacer'));
  const cancel = h('button', { class: 'btn' }, T('Annuler'));
  cancel.addEventListener('click', () => closeOverlay());
  go.addEventListener('click', async () => {
    const span = +period.value;
    const since = span ? Date.now() - span : 0;
    go.disabled = true;
    let origins = null;
    if (span) {
      origins = new Set();
      for (const e of history) if ((e.last || 0) >= since) safe(() => origins.add(new URL(e.url).origin));
      for (const t of Object.values(state.tabs)) if ((t.lastActive || 0) >= since) safe(() => /^https?:/.test(t.url) && origins.add(new URL(t.url).origin));
      origins = [...origins];
    }
    if (opt.history) {
      history = span ? history.filter((e) => (e.last || 0) < since) : [];
      histIndex.clear();
      for (const e of history) histIndex.set(e.url, e);
      A.saveHistory(history);
    }
    if (opt.cookies || opt.cache) {
      const partitions = state.spaces.filter((sp) => sp.isolated && !sp.private).map((sp) => `persist:space-${sp.id}`);
      await A.clearData({ cookies: opt.cookies, cache: opt.cache, origins, partitions }).catch(() => {});
    }
    closeOverlay();
    const what = [opt.history && T('historique'), opt.cookies && T('cookies'), opt.cache && T('cache')].filter(Boolean);
    toast(what.length ? T`Effacé : ${what.join(', ')}` : T('Rien à effacer'), { ms: 2500 });
  });
  showOverlay(
    h(
      'div',
      { class: 'sheet modal' },
      h('h2', null, T('Effacer les données de navigation')),
      h('p', { class: 'lead' }, T('Tes onglets, favoris et mots de passe ne sont pas touchés.')),
      field(T('Période'), period),
      h(
        'div',
        { class: 'addon-list' },
        row('🕘', T('Historique'), T('Les pages visitées (barre de commande, archive).'), 'history'),
        row('🍪', T('Cookies et données des sites'), T('Connexions, préférences et stockage des sites : tu seras déconnecté.'), 'cookies'),
        row('🗂️', T('Images et fichiers en cache'), T('Libère de la place ; les sites se rechargent un peu plus lentement la première fois.'), 'cache')
      ),
      note,
      h('div', { class: 'actions' }, cancel, go)
    )
  );
}

// ---------------------------------------------------------------------------
// addons
// ---------------------------------------------------------------------------
function addonRow(ico, name, desc, on, onChange) {
  const sw = h('span', { class: cls('switch', on && 'on'), role: 'switch', 'aria-checked': String(!!on) });
  const d = h('div', { class: 'desc' });
  d.innerHTML = desc; // texte statique écrit ici (kbd)
  const row = h('div', { class: 'addon', tabindex: '0' }, h('div', { class: 'ico' }, ico), h('div', { class: 'txt' }, h('div', { class: 'name' }, name), d), sw);
  const toggle = () => {
    on = !on;
    sw.classList.toggle('on', on);
    sw.setAttribute('aria-checked', String(on));
    onChange(on);
  };
  row.addEventListener('click', toggle);
  row.addEventListener('keydown', (e) => {
    if (e.key === ' ' || e.key === 'Enter') {
      e.preventDefault();
      toggle();
    }
  });
  return row;
}

async function openAddons() {
  const snap = await A.addons.get().catch(() => null);
  if (!snap) return toast(T('Addons indisponibles'));
  const en = snap.enabled;
  const set = (key) => (v) =>
    A.addons.set(key, v).then((s) => {
      if (key === 'adblock') toast(v ? (s && s.adblockReady ? T('Bloqueur activé') : T('Bloqueur activé — téléchargement des listes…')) : T('Bloqueur désactivé — recharge les pages pour revoir les pubs'));
    });
  const k = (x) => T`<kbd>${x}</kbd>`;

  const allowBox = h('div', { class: 'allow-list' });
  const drawAllow = (list) => {
    allowBox.replaceChildren(
      ...list.map((host) => {
        const x = h('button', { title: T('Réactiver le bloqueur sur ce site') }, icon('x'));
        x.addEventListener('click', async () => {
          const s = await A.addons.allow(host, false);
          if (s) drawAllow(s.adblockAllow);
        });
        return h('span', { class: 'allow-chip' }, host, x);
      })
    );
    allowWrap.style.display = list.length ? '' : 'none';
  };
  const allowWrap = h('div', null, h('div', { class: 'addon-group' }, T('Bloqueur désactivé sur')), allowBox);

  const cur = state.tabs[activeId()];
  const curHost = cur && /^https?:/i.test(cur.url) ? C.hostOf(cur.url) : '';
  const boostNew = curHost ? h('button', { class: 'btn small' }, icon('plus'), T`Booster ${curHost}`) : null;
  if (boostNew)
    boostNew.addEventListener('click', () => {
      closeOverlay(true);
      openBoost(curHost);
    });
  const boostBox = h(
    'div',
    null,
    h('div', { class: 'addon-group' }, T('Boosts — ton CSS / JS sur un site')),
    h(
      'div',
      { class: 'allow-list' },
      ...(snap.boosts || []).map((host) => {
        const c = h('button', { class: 'allow-chip boost-chip', title: T('Modifier') }, '🚀 ' + host);
        c.addEventListener('click', () => {
          closeOverlay(true);
          openBoost(host);
        });
        return c;
      }),
      boostNew,
      !curHost && !(snap.boosts || []).length ? h('span', { class: 'muted' }, T('Ouvre un site puis « Booster » (clic droit sur la page, ou ⌘T).')) : null
    )
  );

  const close = h('button', { class: 'btn primary' }, T('Fermer'));
  close.addEventListener('click', () => closeOverlay());
  showOverlay(
    h(
      'div',
      { class: 'sheet modal' },
      h('h2', null, T('Addons et sécurité')),
      h('p', { class: 'lead' }, T('S’appliquent à tous les espaces. Les changements prennent effet tout de suite, sans recharger.')),
      h('div', { class: 'addon-group' }, T('Partout')),
      h(
        'div',
        { class: 'addon-list' },
        addonRow('🛡️', T('Bloqueur de pubs et traqueurs'), T('Listes EasyList et EasyPrivacy, mises à jour tous les 3 jours. Clic droit sur une page pour le couper sur un site.'), en.adblock, set('adblock')),
        addonRow('⏩', T('Vitesse des vidéos'), T`Pastille au survol de chaque vidéo (1× · 1,5× · 2× · 3×). Clavier : ${k('S')} plus lent, ${k('D')} plus rapide, ${k('R')} 1× ↔ dernière vitesse. Mémorisée par site.`, en.videoSpeed, set('videoSpeed')),
        addonRow('🪟', T('Image dans l’image automatique'), T('Quand tu quittes un onglet qui joue une vidéo, elle continue en petite fenêtre ; elle revient quand tu y retournes.'), en.autoPip, set('autoPip'))
      ),
      boostBox,
      h('div', { class: 'addon-group' }, T('Sécurité')),
      h(
        'div',
        { class: 'addon-list' },
        addonRow('🔒', T('HTTPS uniquement'), T('Les sites passent en connexion chiffrée. Si un site ne la propose pas, Héon te prévient avant de continuer.'), en.httpsOnly, set('httpsOnly')),
        addonRow('🎣', T('Protection contre l’hameçonnage et les malwares'), T('Bloque les sites signalés (listes publiques mises à jour tous les 2 jours) avec un avertissement.'), en.phishing, set('phishing')),
        addonRow('🧹', T('Liens nettoyés'), T('Retire les paramètres de pistage des adresses (utm_…, fbclid, gclid…).'), en.cleanLinks, set('cleanLinks')),
        addonRow('🛰️', T('DNS chiffré'), T('Les noms de sites sont résolus en DNS-over-HTTPS (Cloudflare, Quad9) : ton fournisseur d’accès ne voit plus les sites demandés.'), en.secureDns, set('secureDns'))
      ),
      h('div', { class: 'addon-group' }, 'YouTube'),
      h(
        'div',
        { class: 'addon-list' },
        addonRow('🖼️', T('Sans miniatures'), T('Masque les miniatures des vidéos, aperçus au survol et écrans de fin : juste les titres.'), en.ytNoThumbs, set('ytNoThumbs')),
        addonRow('🚫', T('Sans Shorts'), T('Retire les Shorts partout (accueil, recherche, menu, chaînes). Un lien Short s’ouvre en vidéo normale.'), en.ytNoShorts, set('ytNoShorts'))
      ),
      h('div', { class: 'addon-group' }, 'Voiranime'),
      h(
        'div',
        { class: 'addon-list' },
        addonRow('🌙', T('Voiranime+'), T`Thème sombre, en-tête compact, grand lecteur, lecteur préféré retenu d’un épisode à l’autre, ${k('⇧ ←')} ${k('⇧ →')} pour changer d’épisode.`, en.voiranime, set('voiranime'))
      ),
      allowWrap,
      h('div', { class: 'actions' }, close)
    )
  );
  drawAllow(snap.adblockAllow);
}

// ---------------------------------------------------------------------------
// Peek : un lien s'ouvre dans une fenêtre flottante, sans créer d'onglet (⇧ clic)
// ---------------------------------------------------------------------------
function openPeek(url, fromWcId) {
  closePeek(true);
  // même session que l'onglet d'origine (comptes de l'espace, espace privé…)
  let src = activeId();
  for (const [id, v] of views) if (v.ready && safe(() => v.wv.getWebContentsId(), -1) === fromWcId) src = id;
  const partition = src ? partitionFor(src) : spacePartition(space());
  const wv = document.createElement('webview');
  wv.setAttribute('allowpopups', '');
  wv.setAttribute('plugins', '');
  if (partition) wv.setAttribute('partition', partition);
  wv.setAttribute('src', url);
  const fav = h('img', { class: 'peek-fav', src: C.faviconFor(url), alt: '' });
  const title = h('span', { class: 'peek-title' }, C.hostOf(url) || url);
  const host = h('span', { class: 'peek-host' }, C.hostOf(url));
  const btn = (ic, label, tip, cls2) => h('button', { class: cls('peek-btn', cls2), title: tip }, icon(ic), label);
  const bTab = btn('tab', T('Ouvrir en onglet'), T('Ouvrir en onglet (⌘↩)'), 'primary');
  const bCopy = btn('link', null, T('Copier le lien'), 'icon');
  const bClose = btn('x', null, T('Fermer (Échap)'), 'icon');
  const progress = h('div', { class: 'progress' });
  const card = h(
    'div',
    { class: 'peek-card' },
    h('div', { class: 'peek-bar' }, fav, h('div', { class: 'peek-names' }, title, host), h('span', { class: 'flex' }), bCopy, bTab, bClose),
    h('div', { class: 'peek-body' }, progress, wv)
  );
  const el = h('div', { id: 'peek' }, card);
  const current = () => safe(() => wv.getURL(), url) || url;
  el.addEventListener('mousedown', (e) => e.target === el && closePeek());
  bTab.addEventListener('click', () => {
    const u = current();
    closePeek(true);
    openUrl(u);
  });
  bCopy.addEventListener('click', () => {
    A.copy(current());
    toast(T('Lien copié'));
  });
  bClose.addEventListener('click', () => closePeek());
  wv.addEventListener('dom-ready', () => A.peekBind(wv.getWebContentsId()), { once: true });
  wv.addEventListener('page-title-updated', (e) => (title.textContent = e.title || C.hostOf(current())));
  wv.addEventListener('did-navigate', (e) => {
    host.textContent = C.hostOf(e.url);
    fav.src = C.faviconFor(e.url);
  });
  wv.addEventListener('did-start-loading', () => progress.classList.add('on'));
  wv.addEventListener('did-stop-loading', () => progress.classList.remove('on'));
  $('#content').append(el);
  ui.peekView = { el, wv, open: () => bTab.click() };
  requestAnimationFrame(() => {
    el.classList.add('show');
    wv.focus();
  });
}
function closePeek(instant) {
  const p = ui.peekView;
  if (!p) return;
  ui.peekView = null;
  p.el.classList.remove('show');
  if (instant) p.el.remove();
  else setTimeout(() => p.el.remove(), 200);
  focusActive();
}

// ---------------------------------------------------------------------------
// impression, espace privé
// ---------------------------------------------------------------------------
function printActive() {
  const v = ui.peekView ? { ready: true, wv: ui.peekView.wv } : views.get(activeId());
  if (!v || !v.ready) return toast(T('Rien à imprimer'));
  const id = safe(() => v.wv.getWebContentsId(), null);
  if (id != null) A.print(id);
}

function newPrivateSpace() {
  if (PRIVATE_WIN) return;
  const existing = state.spaces.find((s) => s.private);
  if (existing) return switchSpace(existing.id);
  const sp = C.createSpace(T('Privé'), '🕶️', '#2B2B33');
  sp.private = true;
  state.spaces.push(sp);
  setSpace(sp.id);
  commit();
  toast(T('Espace privé : ni historique, ni cookies gardés. Il disparaît en quittant Héon.'), { ms: 5000 });
  openCmd('new');
}

// ---------------------------------------------------------------------------
// Boost : CSS / JS perso pour un site
// ---------------------------------------------------------------------------
async function openBoost(hostArg) {
  const t = state.tabs[activeId()];
  const host = hostArg || (t && /^https?:/i.test(t.url) ? C.hostOf(t.url) : '');
  if (!host) return toast(T('Ouvre d’abord un site à booster'));
  const b = (await A.addons.boostGet(host).catch(() => null)) || { css: '', js: '', enabled: true };
  const had = !!(b.css || b.js);
  let enabled = b.enabled !== false;
  const css = h('textarea', { class: 'code', spellcheck: 'false', placeholder: `/* CSS pour ${host} — s’applique tout de suite */\nbody { font-size: 17px; }\n.pub, .cookie-banner { display: none !important; }` });
  css.value = b.css || '';
  const js = h('textarea', { class: 'code', spellcheck: 'false', placeholder: '// JavaScript lancé à chaque chargement de page (dans la page)\ndocument.title = "★ " + document.title;' });
  js.value = b.js || '';
  const row = addonRow('🚀', T`Boost de ${host}`, T`S’applique à ${host} et à ses sous-domaines, dans tous les espaces.`, enabled, (v) => (enabled = v));
  const ok = h('button', { class: 'btn primary' }, T('Enregistrer'));
  const cancel = h('button', { class: 'btn' }, T('Annuler'));
  const del = had ? h('button', { class: 'btn danger left' }, T('Supprimer le boost')) : null;
  const done = async (data) => {
    await A.addons.boostSet(host, data);
    closeOverlay();
    const jsChanged = (data.js || '') !== (b.js || '');
    const reload = () => views.forEach((v, id) => v.ready && C.hostOf(state.tabs[id] && state.tabs[id].url) === host && safe(() => v.wv.reload()));
    if (jsChanged) toast(T('Boost enregistré — le JavaScript s’appliquera au prochain chargement'), { ms: 5000, action: { label: T('Recharger'), run: reload } });
    else toast(data.css || data.js ? T('Boost enregistré') : T('Boost supprimé'));
  };
  ok.addEventListener('click', () => done({ css: css.value, js: js.value, enabled }));
  cancel.addEventListener('click', () => closeOverlay());
  if (del) del.addEventListener('click', () => done({ css: '', js: '' }));
  showOverlay(
    h(
      'div',
      { class: 'sheet modal wide boost' },
      h('h2', null, T('Boost')),
      h('div', { class: 'addon-list' }, row),
      field('CSS', css),
      field('JavaScript', js),
      h('div', { class: 'actions' }, del, cancel, ok)
    )
  );
  css.focus();
}

// ---------------------------------------------------------------------------
// mots de passe
// ---------------------------------------------------------------------------
function passwordOffer(o) {
  if (o.saved) return toast(T`Mot de passe fort enregistré pour ${o.host}${o.username ? ' (' + o.username + ')' : ''}`, { ms: 4500 });
  const old = $('#pw-offer');
  if (old) old.remove();
  const answer = (a) => {
    A.passwords.answer(o.id, a).then(() => a === 'save' && toast(o.update ? T('Mot de passe mis à jour') : T('Mot de passe enregistré')));
    el.classList.remove('show');
    setTimeout(() => el.remove(), 200);
  };
  const save = h('button', { class: 'btn primary' }, o.update ? T('Mettre à jour') : T('Enregistrer'));
  const never = o.update ? null : h('button', { class: 'btn' }, T('Jamais ici'));
  const close = h('button', { class: 'pw-x', title: T('Plus tard') }, icon('x'));
  const el = h(
    'div',
    { id: 'pw-offer', class: 'sheet' },
    h('div', { class: 'pw-head' }, h('span', { class: 'pw-ico' }, '🔑'), h('div', { class: 'pw-txt' }, h('div', { class: 'pw-t' }, o.update ? T('Mettre à jour le mot de passe ?') : o.generated ? T('Enregistrer le mot de passe fort ?') : T('Enregistrer le mot de passe ?')), h('div', { class: 'pw-s' }, `${o.username || '(sans identifiant)'} · ${o.host}`)), close),
    h('div', { class: 'pw-actions' }, never, save)
  );
  save.addEventListener('click', () => answer('save'));
  if (never) never.addEventListener('click', () => answer('never'));
  close.addEventListener('click', () => answer('dismiss'));
  $('#content').append(el);
  requestAnimationFrame(() => el.classList.add('show'));
  setTimeout(() => el.isConnected && answer('dismiss'), 45000);
}

async function openPasswords() {
  const data = await A.passwords.list().catch(() => null);
  if (!data) return;
  const search = h('input', { type: 'text', placeholder: T('Rechercher un site ou un identifiant…') });
  const list = h('div', { class: 'pw-list' });
  const info = h('div', { class: 'muted' });
  const draw = () => {
    const q = search.value.trim().toLowerCase();
    const rows = data.entries.filter((e) => !q || e.host.includes(q) || (e.username || '').toLowerCase().includes(q));
    info.textContent = data.available
      ? T`${data.entries.length} mot${data.entries.length > 1 ? 's' : ''} de passe, chiffrés avec le trousseau macOS. Afficher ou copier demande Touch ID.`
      : T('Chiffrement indisponible : les mots de passe ne peuvent pas être enregistrés.');
    list.replaceChildren(
      ...(rows.length
        ? rows.map((e) => {
            const pw = h('span', { class: 'pw-dots' }, '••••••••');
            const show = h('button', { class: 'btn small' }, T('Afficher'));
            const copy = h('button', { class: 'btn small' }, T('Copier'));
            const del = h('button', { class: 'btn small danger' }, T('Supprimer'));
            show.addEventListener('click', async () => {
              const r = await A.passwords.reveal(e.id, false);
              if (!r || r.denied) return;
              pw.textContent = r.password;
              pw.classList.add('shown');
              setTimeout(() => {
                pw.textContent = '••••••••';
                pw.classList.remove('shown');
              }, 20000);
            });
            copy.addEventListener('click', async () => {
              const r = await A.passwords.reveal(e.id, true);
              if (r && r.copied) toast(T('Copié — effacé du presse-papiers dans 60 s'));
            });
            del.addEventListener('click', async () => {
              if (del.dataset.armed !== '1') {
                del.dataset.armed = '1';
                del.textContent = T('Confirmer');
                return;
              }
              await A.passwords.remove(e.id);
              data.entries = data.entries.filter((x) => x.id !== e.id);
              draw();
            });
            return h(
              'div',
              { class: 'pw-row' },
              h('img', { class: 'pw-fav', src: C.faviconFor(e.origin), alt: '' }),
              h('div', { class: 'pw-who' }, h('div', { class: 'pw-host' }, e.host), h('div', { class: 'pw-user' }, e.username || '(sans identifiant)')),
              pw,
              show,
              copy,
              del
            );
          })
        : [h('div', { class: 'pw-empty' }, q ? T('Aucun résultat') : T('Aucun mot de passe. Héon propose de les enregistrer quand tu te connectes à un site, ou importe un fichier CSV.'))])
    );
  };
  search.addEventListener('input', draw);
  const refresh = async () => {
    const fresh = await A.passwords.list();
    if (fresh) Object.assign(data, fresh);
    draw();
  };
  const imp = h('button', { class: 'btn left' }, icon('download'), T('Importer un CSV…'));
  imp.addEventListener('click', async () => {
    const r = await A.passwords.importCsv();
    if (!r || r.error === 'cancel') return;
    if (r.error) return toast(T('Import impossible : ') + r.error, { ms: 6000 });
    await refresh();
    offerTrashPlain(T`${r.added} ajouté${r.added > 1 ? 's' : ''}, ${r.updated} mis à jour.`);
  });
  const gen = h('button', { class: 'btn' }, icon('key'), T('Générer'));
  gen.addEventListener('click', copyStrongPassword);
  let appleBox = null;
  if (data.applePasswords) {
    const aImp = h('button', { class: 'btn' }, T('Importer depuis Mots de passe…'));
    const aExp = h('button', { class: 'btn' }, T('Exporter vers Mots de passe…'));
    aImp.addEventListener('click', () => appleImport());
    aExp.addEventListener('click', () => appleExport());
    appleBox = h(
      'div',
      { class: 'apple-pw' },
      h('div', { class: 'addon-group' }, T('App Mots de passe d’Apple (iPhone, iPad, iCloud)')),
      h('div', { class: 'apple-pw-row' }, h('span', { class: 'muted' }, T('Fais passer tes mots de passe d’un côté à l’autre.')), h('span', { class: 'flex' }), aImp, aExp)
    );
  }
  const neverBox = data.never.length
    ? h(
        'div',
        null,
        h('div', { class: 'addon-group' }, T('Jamais proposé sur')),
        h(
          'div',
          { class: 'allow-list' },
          ...data.never.map((o) => {
            const x = h('button', { title: T('Proposer à nouveau') }, icon('x'));
            const chip = h('span', { class: 'allow-chip' }, o.replace(/^https?:\/\//, ''), x);
            x.addEventListener('click', async () => {
              await A.passwords.forgetNever(o);
              chip.remove();
            });
            return chip;
          })
        )
      )
    : null;
  const close = h('button', { class: 'btn primary' }, T('Fermer'));
  close.addEventListener('click', () => closeOverlay());
  showOverlay(h('div', { class: 'sheet modal wide' }, h('h2', null, T('Mots de passe')), info, h('div', { style: { height: '10px' } }), search, list, appleBox, neverBox, h('div', { class: 'actions' }, imp, gen, close)));
  draw();
  search.focus();
}

// Mot de passe fort façon Safari (« kidfu7-xyqTep-mophaz »), copié 60 s
function copyStrongPassword() {
  const pw = C.strongPassword((n) => {
    const a = new Uint32Array(1);
    const lim = Math.floor(0x100000000 / n) * n;
    do crypto.getRandomValues(a);
    while (a[0] >= lim);
    return a[0] % n;
  });
  A.copy(pw);
  setTimeout(() => navigator.clipboard && navigator.clipboard.readText().then((t) => t === pw && A.copy(''), () => {}), 60e3);
  toast(T`Copié : ${pw}`, { ms: 5000 });
}

// Un CSV contient les mots de passe en clair : on propose de le mettre à la corbeille
function offerTrashPlain(lead, extra) {
  const trash = h('button', { class: 'btn primary' }, T('Mettre à la corbeille'));
  const keep = h('button', { class: 'btn' }, T('Garder le fichier'));
  const reveal = h('button', { class: 'btn left' }, T('Afficher dans le Finder'));
  trash.addEventListener('click', async () => {
    const ok = await A.passwords.trashPlain();
    toast(ok ? T('Fichier mis à la corbeille — pense à la vider') : T('Impossible de supprimer le fichier'), { ms: 4500 });
    openPasswords();
  });
  keep.addEventListener('click', () => openPasswords());
  reveal.addEventListener('click', () => A.passwords.revealPlain());
  showOverlay(
    h(
      'div',
      { class: 'sheet modal' },
      h('h2', null, T('Fichier en clair')),
      h('p', { class: 'lead' }, lead),
      extra || null,
      h('p', { class: 'muted' }, T('Ce fichier CSV contient tes mots de passe sans chiffrement : n’importe quelle app ou personne qui y a accès peut les lire. Supprime-le dès que tu n’en as plus besoin.')),
      h('div', { class: 'actions' }, reveal, keep, trash)
    )
  );
}

function appleSteps(steps) {
  return h('ol', { class: 'steps' }, ...steps.map((x) => h('li', null, ...[].concat(x))));
}

function appleImport() {
  const open = h('button', { class: 'btn small' }, T('Ouvrir Mots de passe'));
  open.addEventListener('click', () => A.passwords.openApple());
  const pick = h('button', { class: 'btn primary' }, T('Choisir le fichier exporté…'));
  const back = h('button', { class: 'btn' }, T('Retour'));
  back.addEventListener('click', () => openPasswords());
  pick.addEventListener('click', async () => {
    const r = await A.passwords.importCsv('apple');
    if (!r || r.error === 'cancel') return;
    if (r.error) return toast(T('Import impossible : ') + r.error, { ms: 6000 });
    offerTrashPlain(T`${r.added} mot${r.added > 1 ? 's' : ''} de passe ajouté${r.added > 1 ? 's' : ''}, ${r.updated} mis à jour depuis « ${r.file} ».`);
  });
  showOverlay(
    h(
      'div',
      { class: 'sheet modal' },
      h('h2', null, T('Importer depuis Mots de passe')),
      h('p', { class: 'lead' }, T('Récupère dans Héon les mots de passe de ton trousseau iCloud (ceux de ton iPhone, de Safari…).')),
      appleSteps([
        [T('Ouvre l’app Mots de passe et déverrouille-la. '), open],
        T('Dans la barre des menus : Fichier › Exporter tous les mots de passe…, puis enregistre le fichier (par exemple dans Téléchargements).'),
        T('Reviens ici et choisis ce fichier. Héon le chiffre aussitôt avec ton trousseau, puis te propose de le supprimer.'),
      ]),
      h('div', { class: 'actions' }, back, pick)
    )
  );
}

async function appleExport() {
  const r = await A.passwords.exportCsv();
  if (!r || r.error === 'cancel') return;
  if (r.error) return toast(T('Export impossible : ') + r.error, { ms: 6000 });
  const open = h('button', { class: 'btn small' }, T('Ouvrir Mots de passe'));
  open.addEventListener('click', () => A.passwords.openApple());
  offerTrashPlain(
    T`${r.count} mot${r.count > 1 ? 's' : ''} de passe exporté${r.count > 1 ? 's' : ''} dans « ${r.file} »${r.skipped ? ` (${r.skipped} illisible${r.skipped > 1 ? 's' : ''} ignoré${r.skipped > 1 ? 's' : ''})` : ''}.`,
    appleSteps([
      [T('Ouvre l’app Mots de passe. '), open],
      T('Dans la barre des menus : Fichier › Importer des mots de passe…, puis choisis ce fichier. Ils arrivent sur ton iPhone via iCloud.'),
      T('Une fois l’import terminé, mets le fichier à la corbeille (bouton ci-dessous).'),
    ])
  );
}

// État du moteur : version d'Electron/Chromium face aux versions maintenues
async function showEngine(st, refresh) {
  if (!st) {
    toast(T('Vérification du moteur…'), { key: 'engine' });
    st = await A.engine(refresh).catch(() => null);
  }
  const copy = h('button', { class: 'btn left' }, T('Copier la commande'));
  copy.addEventListener('click', () => {
    A.copy('npm run engine -- update');
    toast(T('Commande copiée'));
  });
  const ok = h('button', { class: 'btn primary' }, T('Fermer'));
  ok.addEventListener('click', () => closeOverlay());
  const title = !st ? T('Moteur') : st.level === 'ok' ? T('Moteur à jour') : st.level === 'patch' ? T('Correctif disponible') : T('Moteur plus maintenu');
  showOverlay(
    h(
      'div',
      { class: 'sheet modal' },
      h('h2', null, title),
      h('p', { class: 'lead' }, st ? st.text : T('Impossible de joindre la liste des versions d’Electron.')),
      st ? h('p', { class: 'muted' }, T`Héon : Electron ${st.current}${st.chrome ? ` (Chromium ${st.chrome})` : ''}. Dernière version : Electron ${st.newest} (Chromium ${st.newestChrome}).`) : null,
      st && st.level !== 'ok'
        ? h('p', null, T('Dans le Terminal, dossier du projet : '), h('code', null, 'npm run engine -- update'), T(', puis '), h('code', null, 'npm run release'), T(' pour que tout le monde reçoive la version corrigée.'))
        : null,
      h('div', { class: 'actions' }, st && st.level !== 'ok' ? copy : null, ok)
    )
  );
}

// ---------------------------------------------------------------------------
// mode lecture — article extrait par Readability (Mozilla), puis reconstruit nœud par nœud
// avec une liste blanche stricte : aucun script, style ni attribut de la page n'arrive dans Héon.
// ---------------------------------------------------------------------------
const readers = new Map(); // tabId -> { el, off }
const READER_KEEP = new Set('p h1 h2 h3 h4 h5 h6 a em strong b i u s sub sup small mark code pre kbd samp blockquote q cite ul ol li dl dt dd figure figcaption img table thead tbody tfoot tr th td caption hr br abbr time del ins'.split(' '));
const READER_DROP = new Set('script style link meta base iframe frame frameset object embed applet form input button select textarea option svg math video audio source track canvas noscript template dialog'.split(' '));
const readerPrefs = (() => {
  const d = { size: 19, font: 'serif', theme: 'auto' };
  try {
    return { ...d, ...JSON.parse(localStorage.getItem('heon:reader') || '{}') };
  } catch (_) {
    return d;
  }
})();
const saveReaderPrefs = () => {
  try {
    localStorage.setItem('heon:reader', JSON.stringify(readerPrefs));
  } catch (_) {
    /* stockage indisponible */
  }
};

function readerBuild(src, base) {
  const frag = document.createDocumentFragment();
  for (const n of src.childNodes) {
    if (n.nodeType === 3) {
      frag.append(document.createTextNode(n.nodeValue));
      continue;
    }
    if (n.nodeType !== 1) continue;
    const tag = n.localName;
    if (READER_DROP.has(tag)) continue;
    if (!READER_KEEP.has(tag)) {
      frag.append(readerBuild(n, base)); // balise inconnue : on garde seulement son contenu
      continue;
    }
    const el = document.createElement(tag);
    if (tag === 'img') {
      const u = C.readerUrl(n.getAttribute('src'), base, true);
      if (!u) continue;
      el.src = u;
      el.alt = (n.getAttribute('alt') || '').slice(0, 300);
      el.loading = 'lazy';
      el.referrerPolicy = 'no-referrer';
      el.draggable = false;
    } else if (tag === 'a') {
      const u = C.readerUrl(n.getAttribute('href'), base, false);
      if (u) {
        el.dataset.href = u;
        el.title = u;
      }
    } else if ((tag === 'td' || tag === 'th') && /^\d{1,2}$/.test(n.getAttribute('colspan') || '')) el.colSpan = +n.getAttribute('colspan');
    if (tag === 'abbr' && n.getAttribute('title')) el.title = n.getAttribute('title').slice(0, 200);
    el.append(readerBuild(n, base));
    frag.append(el);
  }
  return frag;
}

// Rend absolues les adresses avant Readability (le document analysé n'a pas l'URL de la page)
function readerAbsolutize(doc, base) {
  for (const img of doc.querySelectorAll('img')) {
    const lazy = img.getAttribute('data-src') || img.getAttribute('data-lazy-src') || img.getAttribute('data-original');
    const set = img.getAttribute('srcset') || img.getAttribute('data-srcset');
    const best = set ? set.split(',').map((x) => x.trim().split(/\s+/)[0]).filter(Boolean).pop() : null;
    const cur = img.getAttribute('src') || '';
    if (lazy || ((!cur || cur.startsWith('data:')) && best)) img.setAttribute('src', lazy || best);
    img.removeAttribute('srcset');
  }
  for (const a of doc.querySelectorAll('[href],[src]')) {
    for (const k of ['href', 'src']) {
      const v = a.getAttribute(k);
      if (v == null || /^(data|#)/i.test(v)) continue;
      try {
        a.setAttribute(k, new URL(v, base).href);
      } catch (_) {
        a.removeAttribute(k);
      }
    }
  }
}

async function toggleReader() {
  const id = activeId();
  if (!id) return;
  if (readers.has(id)) return closeReader(id);
  const v = views.get(id);
  if (!v || !v.ready) return toast(T('La page charge encore, réessaie dans un instant'));
  const page = await Promise.resolve(
    safe(() => v.wv.executeJavaScript('({ html: document.documentElement.outerHTML, url: location.href, lang: document.documentElement.lang || "" })'))
  ).catch(() => null);
  if (!page || typeof page.html !== 'string' || !/^https?:/i.test(page.url || '')) return toast(T('Mode lecture indisponible sur cette page'));
  if (page.html.length > 12e6) return toast(T('Page trop lourde pour le mode lecture'));
  let article = null;
  try {
    const doc = new DOMParser().parseFromString(page.html, 'text/html');
    readerAbsolutize(doc, page.url);
    article = new Readability(doc, { charThreshold: 400, keepClasses: false }).parse();
  } catch (e) {
    console.warn('reader:', e);
  }
  if (!article || !article.content || (article.textContent || '').trim().length < 300) return toast(T('Pas d’article à lire sur cette page'));
  openReader(id, article, page.url, page.lang);
}

function openReader(id, article, url, lang) {
  const v = views.get(id);
  if (!v) return;
  const body = new DOMParser().parseFromString(article.content, 'text/html').body;
  const words = (article.textContent || '').trim().split(/\s+/).length;
  const minutes = Math.max(1, Math.round(words / 230));
  const meta = [article.siteName || C.hostOf(url), T`${minutes} min de lecture`].filter(Boolean).join(' · ');
  const art = h(
    'article',
    { class: 'reader-article', lang: (lang || '').slice(0, 20) || null },
    h('div', { class: 'reader-meta' }, meta),
    h('h1', { class: 'reader-title' }, article.title || C.hostOf(url)),
    article.byline ? h('div', { class: 'reader-byline' }, article.byline) : null,
    h('div', { class: 'reader-body' }, readerBuild(body, url))
  );
  const btn = (label, tip, cls2) => h('button', { class: cls('reader-btn', cls2), title: tip }, label);
  const smaller = btn('A', T('Texte plus petit (⌘−)'), 'small');
  const bigger = btn('A', T('Texte plus grand (⌘+)'), 'big');
  const font = btn(readerPrefs.font === 'serif' ? 'Serif' : 'Sans', T('Police'));
  const themes = ['auto', 'light', 'sepia', 'gray', 'night'].map((t) => {
    const b = h('button', { class: cls('reader-theme', 't-' + t, readerPrefs.theme === t && 'on'), title: { auto: T('Automatique'), light: T('Clair'), sepia: T('Sépia'), gray: T('Gris'), night: T('Nuit') }[t] });
    b.addEventListener('click', () => {
      readerPrefs.theme = t;
      saveReaderPrefs();
      apply();
    });
    return b;
  });
  const close = h('button', { class: 'reader-btn icon', title: T('Quitter le mode lecture (⌥⌘R ou Échap)') }, icon('x'));
  const scroller = h('div', { class: 'reader-scroll', tabindex: '-1' }, art);
  const progress = h('div', { class: 'reader-progress' });
  const el = h(
    'div',
    { class: 'reader' },
    h('div', { class: 'reader-bar' }, smaller, bigger, h('span', { class: 'reader-sep' }), font, h('span', { class: 'reader-sep' }), ...themes, h('span', { class: 'flex' }), close),
    progress,
    scroller
  );
  const apply = () => {
    el.style.setProperty('--reader-size', readerPrefs.size + 'px');
    el.dataset.theme = readerPrefs.theme;
    el.dataset.font = readerPrefs.font;
    font.textContent = readerPrefs.font === 'serif' ? 'Serif' : 'Sans';
    themes.forEach((b, i) => b.classList.toggle('on', ['auto', 'light', 'sepia', 'gray', 'night'][i] === readerPrefs.theme));
  };
  const resize = (d) => {
    readerPrefs.size = Math.max(14, Math.min(32, readerPrefs.size + d));
    saveReaderPrefs();
    apply();
  };
  smaller.addEventListener('click', () => resize(-1));
  bigger.addEventListener('click', () => resize(1));
  font.addEventListener('click', () => {
    readerPrefs.font = readerPrefs.font === 'serif' ? 'sans' : 'serif';
    saveReaderPrefs();
    apply();
  });
  close.addEventListener('click', () => closeReader(id));
  scroller.addEventListener(
    'scroll',
    () => {
      const max = scroller.scrollHeight - scroller.clientHeight;
      progress.style.transform = T`scaleX(${max > 0 ? scroller.scrollTop / max : 0})`;
    },
    { passive: true }
  );
  el.addEventListener('keydown', (e) => {
    if ((e.metaKey || e.ctrlKey) && (e.key === '=' || e.key === '+')) (e.preventDefault(), resize(1));
    else if ((e.metaKey || e.ctrlKey) && e.key === '-') (e.preventDefault(), resize(-1));
  });
  // liens : ouverts dans l'onglet (⌘ clic : nouvel onglet en arrière-plan)
  art.addEventListener('click', (e) => {
    const a = e.target.closest('a[data-href]');
    if (!a) return;
    e.preventDefault();
    if (e.metaKey || e.ctrlKey || e.button === 1) openUrl(a.dataset.href, { background: true });
    else {
      closeReader(id);
      navigate(id, a.dataset.href);
    }
  });
  art.addEventListener('auxclick', (e) => {
    const a = e.target.closest('a[data-href]');
    if (a && e.button === 1) openUrl(a.dataset.href, { background: true });
  });
  // la page change sous le mode lecture : on le referme
  const onNav = () => closeReader(id);
  v.wv.addEventListener('did-navigate', onNav);
  apply();
  v.pane.append(el);
  readers.set(id, { el, off: () => v.wv.removeEventListener('did-navigate', onNav) });
  requestAnimationFrame(() => {
    el.classList.add('show');
    scroller.focus();
  });
}

function closeReader(id) {
  const r = readers.get(id);
  if (!r) return;
  readers.delete(id);
  r.off();
  r.el.classList.remove('show');
  setTimeout(() => r.el.remove(), 220);
  if (id === activeId()) focusActive();
}

// ---------------------------------------------------------------------------
// import Chrome / Brave / Edge / Vivaldi / Safari
// ---------------------------------------------------------------------------
async function importBrowser() {
  const found = await A.browsers.detect().catch(() => []);
  if (!found.length) return toast(T('Aucun autre navigateur trouvé (Chrome, Brave, Edge, Vivaldi, Safari).'), { ms: 5000 });
  const key = found.length === 1 ? found[0].key : await A.menu(found.map((b) => ({ id: b.key, label: T`Importer depuis ${b.name}` })));
  if (!key) return;
  const name = (found.find((b) => b.key === key) || {}).name || key;
  toast(T`Import depuis ${name}…`, { key: 'import' });
  const r = await A.browsers.import(key).catch((e) => ({ error: e.message }));
  if (r.error === 'fda') return fullDiskAccessHelp(name, () => importBrowser());
  if (r.error) return toast(T`Import impossible : ${r.error}`, { key: 'import', ms: 6000 });
  const b = C.applyBookmarksImport(state, state.activeSpaceId, T`Favoris ${r.name}`, r.bookmarks);
  let added = 0;
  for (const e of r.history || []) {
    if (!e || !/^https?:/i.test(e.url || '')) continue;
    const ex = histIndex.get(e.url);
    if (ex) {
      ex.visits = Math.max(ex.visits || 0, e.visits || 0);
      ex.last = Math.max(ex.last || 0, e.last || 0);
      if (!ex.title) ex.title = e.title;
    } else {
      const ne = { url: e.url, title: e.title || '', visits: e.visits || 1, last: e.last || Date.now() };
      history.push(ne);
      histIndex.set(e.url, ne);
      added++;
    }
  }
  history.sort((x, y) => (y.last || 0) - (x.last || 0));
  if (history.length > 6000) for (const x of history.splice(6000)) histIndex.delete(x.url);
  A.saveHistory(history);
  commit();
  toast(T`${r.name} importé : ${b.tabs} favori${b.tabs > 1 ? 's' : ''} (dossier « Favoris ${r.name} ») et ${added} page${added > 1 ? 's' : ''} d’historique`, { key: 'import', ms: 6000 });
}

function fullDiskAccessHelp(name, retry) {
  const open = h('button', { class: 'btn' }, T('Ouvrir Réglages Système'));
  const again = h('button', { class: 'btn primary' }, T('Réessayer'));
  open.addEventListener('click', () => A.browsers.openFdaSettings());
  again.addEventListener('click', () => {
    closeOverlay(true);
    retry();
  });
  showOverlay(
    h(
      'div',
      { class: 'sheet modal' },
      h('h2', null, T`Accès aux données de ${name}`),
      h(
        'p',
        { class: 'lead' },
        T`macOS protège les fichiers de ${name}. Dans Réglages Système › Confidentialité et sécurité › Accès complet au disque, active Héon (ajoute-le avec « + » depuis le dossier Applications), puis reviens et clique sur Réessayer. Héon devra peut-être être relancé.`
      ),
      h('div', { class: 'actions' }, open, again)
    )
  );
}

// ---------------------------------------------------------------------------
// téléchargements
// ---------------------------------------------------------------------------
const fmtBytes = (n) => {
  if (!(n > 0)) return '0 o';
  const u = ['o', 'Ko', 'Mo', 'Go'];
  const i = Math.min(3, Math.floor(Math.log(n) / Math.log(1024)));
  return `${(n / 1024 ** i).toFixed(i ? 1 : 0).replace('.', ',')} ${u[i]}`;
};
function renderDownloadsButton() {
  const b = $('#btn-downloads');
  if (!b) return;
  const active = (ui.downloads || []).filter((d) => d.state === 'progressing');
  const total = active.reduce((s, d) => s + (d.total || 0), 0);
  const got = active.reduce((s, d) => s + (d.received || 0), 0);
  b.classList.toggle('busy', active.length > 0);
  b.style.setProperty('--p', total ? Math.round((got / total) * 100) + '%' : '25%');
  b.title = active.length ? T`${active.length} téléchargement${active.length > 1 ? 's' : ''} en cours (⌥⌘L)` : T('Téléchargements (⌥⌘L)');
}
function pulseDownloads() {
  const b = $('#btn-downloads');
  if (!b) return;
  b.classList.remove('pulse');
  void b.offsetWidth;
  b.classList.add('pulse');
}
function downloadResult(r) {
  if (r && r.error) toast(r.error, { ms: 5000 });
}
function openDownloads() {
  const list = h('div', { class: 'dl-list' });
  const draw = () => {
    const items = ui.downloads || [];
    list.replaceChildren(
      ...(items.length
        ? items.map((d) => {
            const pct = d.total ? Math.min(100, Math.round((d.received / d.total) * 100)) : 0;
            const status =
              d.state === 'progressing'
                ? `${fmtBytes(d.received)}${d.total ? T(' sur ') + fmtBytes(d.total) : ''}${d.paused ? T(' · en pause') : ''}`
                : d.state === 'completed'
                  ? d.exists === false
                    ? T('Supprimé ou déplacé')
                    : `${fmtBytes(d.total || d.received)} · ${C.hostOf(d.url) || ''}`
                  : d.state === 'cancelled'
                    ? T('Annulé')
                    : T('Interrompu');
            const btn = (ic, tip, fn) => {
              const b = h('button', { class: 'dl-btn', title: tip }, icon(ic));
              b.addEventListener('click', (e) => {
                e.stopPropagation();
                fn();
              });
              return b;
            };
            const actions = [];
            if (d.state === 'progressing') {
              actions.push(d.paused ? btn('play', T('Reprendre'), () => A.downloads.action(d.id, 'resume')) : btn('pause', T('Pause'), () => A.downloads.action(d.id, 'pause')));
              actions.push(btn('x', T('Annuler'), () => A.downloads.action(d.id, 'cancel')));
            } else {
              if (d.state === 'completed' && d.exists !== false) {
                actions.push(btn('eye', T('Coup d’œil (barre d’espace)'), () => A.downloads.quickLook(d.id)));
                actions.push(btn('search', T('Afficher dans le Finder'), () => A.downloads.reveal(d.id)));
              }
              actions.push(btn('x', T('Retirer de la liste'), () => A.downloads.action(d.id, 'remove')));
            }
            const row = h(
              'div',
              { class: cls('dl-row', d.state, d.exists === false && 'gone') },
              h('div', { class: 'dl-ico' }, icon('file')),
              h(
                'div',
                { class: 'dl-txt' },
                h('div', { class: 'dl-name' }, d.name),
                d.state === 'progressing' ? h('div', { class: 'dl-bar' }, h('i', { style: { width: (d.total ? pct : 30) + '%' } })) : null,
                h('div', { class: 'dl-sub' }, status)
              ),
              ...actions
            );
            if (d.state === 'completed' && d.exists !== false) row.addEventListener('dblclick', () => A.downloads.open(d.id).then(downloadResult));
            // barre d'espace sur une ligne : Quick Look, comme dans le Finder
            row.setAttribute('tabindex', '0');
            row.addEventListener('keydown', (e) => {
              if (e.key === ' ' && d.state === 'completed' && d.exists !== false) {
                e.preventDefault();
                A.downloads.quickLook(d.id);
              }
            });
            row.addEventListener('mouseenter', () => row.focus({ preventScroll: true }));
            if (d.state === 'completed' && d.exists !== false) row.title = T('Double-clic pour ouvrir');
            return row;
          })
        : [h('div', { class: 'pw-empty' }, T('Aucun téléchargement.'))])
    );
  };
  const clear = h('button', { class: 'btn left' }, T('Effacer la liste'));
  clear.addEventListener('click', () => A.downloads.clear());
  const close = h('button', { class: 'btn primary' }, T('Fermer'));
  close.addEventListener('click', () => closeOverlay());
  showOverlay(
    h('div', { class: 'sheet modal wide' }, h('h2', null, T('Téléchargements')), h('div', { class: 'muted' }, T('Dans ton dossier Téléchargements. Les programmes demandent une confirmation avant de s’ouvrir.')), list, h('div', { class: 'actions' }, clear, close)),
    { onClose: () => (ui.dlPanel = null) }
  );
  ui.dlPanel = { draw };
  draw();
  A.downloads.list().then((l) => {
    ui.downloads = l || [];
    draw();
  });
}

// ---------------------------------------------------------------------------
// extensions
// ---------------------------------------------------------------------------
async function extensionsMenu(anchorEl) {
  const exts = (await A.extensions.list().catch(() => [])) || [];
  const items = exts.map((x) => ({ id: 'open:' + x.id, label: x.popup ? x.name : `${x.name} (pas de fenêtre)`, enabled: x.popup }));
  if (items.length) items.push({ type: 'separator' });
  items.push({ id: 'store', label: T('Ajouter depuis le Chrome Web Store…') }, { id: 'manage', label: T('Gérer les extensions…') });
  const pick = await A.menu(items);
  if (!pick) return;
  if (pick === 'store') return addExtensionFromStore();
  if (pick === 'manage') return openExtensions();
  const r = anchorEl.getBoundingClientRect();
  const titleBar = window.outerHeight - window.innerHeight;
  A.extensions.popup(pick.slice(5), { x: window.screenX + r.left, y: window.screenY + titleBar + r.bottom + 6 });
}
async function addExtensionFromStore() {
  const input = await askText(T('Lien de l’extension sur le Chrome Web Store'), '');
  if (!input) return;
  toast(T('Installation de l’extension…'), { key: 'ext' });
  const r = await A.extensions.installFromStore(input);
  if (!r || r.error === 'cancel') return;
  if (r.error) return toast(T('Extension non installée : ') + r.error, { key: 'ext', ms: 6000 });
  if (!state.settings.extensions.includes(r.path)) state.settings.extensions.push(r.path);
  save();
  toast(T`Extension « ${r.name} » installée — bouton 🧩 en haut de la sidebar`, { key: 'ext', ms: 5000 });
}
async function openExtensions() {
  const exts = (await A.extensions.list().catch(() => [])) || [];
  const rows = exts.map((x) => {
    const del = h('button', { class: 'btn small danger' }, T('Retirer'));
    del.addEventListener('click', async () => {
      const r = await A.extensions.remove(x.id);
      if (r && r.path) state.settings.extensions = state.settings.extensions.filter((p) => p !== r.path);
      save();
      row.remove();
    });
    const row = h(
      'div',
      { class: 'pw-row' },
      x.icon ? h('img', { class: 'pw-fav', src: x.icon, alt: '' }) : h('span', { class: 'pw-fav' }, icon('puzzle')),
      h('div', { class: 'pw-who' }, h('div', { class: 'pw-host' }, x.name), h('div', { class: 'pw-user' }, `version ${x.version}${x.popup ? '' : T(' · sans fenêtre')}`)),
      del
    );
    return row;
  });
  const add = h('button', { class: 'btn left' }, icon('plus'), T('Chrome Web Store…'));
  add.addEventListener('click', () => {
    closeOverlay(true);
    addExtensionFromStore();
  });
  const folder = h('button', { class: 'btn' }, T('Dossier décompressé…'));
  folder.addEventListener('click', () => {
    closeOverlay(true);
    loadExtension();
  });
  const close = h('button', { class: 'btn primary' }, T('Fermer'));
  close.addEventListener('click', () => closeOverlay());
  showOverlay(
    h(
      'div',
      { class: 'sheet modal wide' },
      h('h2', null, T('Extensions')),
      h('div', { class: 'muted' }, T('Héon gère une partie des extensions Chrome : certaines fonctions peuvent manquer. Elles marchent dans les espaces au profil commun.')),
      h('div', { class: 'pw-list' }, ...(rows.length ? rows : [h('div', { class: 'pw-empty' }, T('Aucune extension. Ajoute-en une depuis le Chrome Web Store.'))])),
      h('div', { class: 'actions' }, add, folder, close)
    )
  );
}

// ---------------------------------------------------------------------------
// traduction, liens d'autres apps
// ---------------------------------------------------------------------------
function translateActive() {
  const id = activeId();
  const t = state.tabs[id];
  if (!t || !/^https?:/i.test(t.url)) return toast(T('Ouvre d’abord une page à traduire'));
  if (/translate\.(goog|google)/.test(t.url)) return toast(T('Cette page est déjà traduite'));
  const lang = (navigator.language || 'fr').split('-')[0];
  navigate(id, `https://translate.google.com/translate?sl=auto&tl=${lang}&hl=${lang}&u=${encodeURIComponent(t.url)}`);
}

function openLinkSettings() {
  const s = state.settings;
  if (!Array.isArray(s.linkRules)) s.linkRules = [];
  const mode = h(
    'select',
    null,
    h('option', { value: 'little', selected: s.externalLinks !== 'tab' ? '' : null }, T('Dans Little Héon (petite fenêtre rapide)')),
    h('option', { value: 'tab', selected: s.externalLinks === 'tab' ? '' : null }, T('Dans un nouvel onglet'))
  );
  mode.addEventListener('change', () => {
    s.externalLinks = mode.value;
    save();
  });
  const rules = h('div', { class: 'rule-list' });
  const spaceSel = (value, onChange) => {
    const el = h('select', null, ...state.spaces.filter((x) => !x.private).map((x) => h('option', { value: x.id, selected: x.id === value ? '' : null }, `${x.emoji ? x.emoji + ' ' : ''}${x.name}`)));
    el.addEventListener('change', () => onChange(el.value));
    return el;
  };
  const draw = () => {
    rules.replaceChildren(
      ...s.linkRules.map((r, i) => {
        const host = h('input', { type: 'text', value: r.host, placeholder: 'notion.so' });
        host.addEventListener('change', () => {
          r.host = C.hostOf(host.value.includes('://') ? host.value : 'https://' + host.value.trim()) || host.value.trim().toLowerCase();
          host.value = r.host;
          save();
        });
        const del = h('button', { class: 'dl-btn', title: T('Supprimer la règle') }, icon('x'));
        del.addEventListener('click', () => {
          s.linkRules.splice(i, 1);
          save();
          draw();
        });
        return h('div', { class: 'rule' }, host, h('span', { class: 'muted' }, '→'), spaceSel(r.spaceId, (v) => ((r.spaceId = v), save())), del);
      })
    );
  };
  const add = h('button', { class: 'btn small' }, icon('plus'), T('Ajouter une règle'));
  add.addEventListener('click', () => {
    s.linkRules.push({ host: '', spaceId: state.activeSpaceId });
    draw();
    const inputs = $$('.rule input', rules);
    if (inputs.length) inputs[inputs.length - 1].focus();
  });
  const close = h('button', { class: 'btn primary' }, T('Fermer'));
  close.addEventListener('click', () => {
    s.linkRules = s.linkRules.filter((r) => r.host && r.spaceId);
    save();
    closeOverlay();
  });
  showOverlay(
    h(
      'div',
      { class: 'sheet modal' },
      h('h2', null, T('Liens des autres apps')),
      h('p', { class: 'lead' }, T('Quand tu cliques un lien dans Mail, Discord, Messages… (Héon doit être ton navigateur par défaut).')),
      field(T('Ouvrir les liens'), mode),
      field(T('Règles : ce site s’ouvre directement dans cet espace'), h('div', null, rules, add)),
      h('div', { class: 'actions' }, close)
    )
  );
  draw();
}

async function showWelcome() {
  const hasArc = await A.detectArc().catch(() => false);
  const kb = (k, l) => h('div', { class: 'li', style: { height: '30px' } }, h('kbd', null, k), h('span', { class: 't' }, l));
  const go = h('button', { class: 'btn primary' }, hasArc ? T('Importer mon Arc') : T('C’est parti'));
  const later = hasArc ? h('button', { class: 'btn' }, T('Plus tard')) : null;
  showOverlay(
    h(
      'div',
      { class: 'sheet modal welcome' },
      h('div', { class: 'hero' }, '🌈'),
      h('h2', null, T('Bienvenue dans Héon')),
      h(
        'p',
        { class: 'lead' },
        hasArc
          ? T('Arc ferme le 22 décembre. Récupère tes espaces, dossiers, onglets épinglés et favoris maintenant — une copie de sauvegarde est gardée au passage.')
          : T('Sidebar verticale, espaces, onglets épinglés, barre de commande, split view. Tout est là.')
      ),
      isMac ? kb('⌘ T', T('Barre de commande / nouvel onglet')) : kb(T('Ctrl T'), T('Barre de commande / nouvel onglet')),
      kb(isMac ? '⌘ S' : T('Ctrl S'), T('Masquer la sidebar')),
      kb(isMac ? '⌘ D' : T('Ctrl D'), T('Épingler / désépingler')),
      kb('⌃ ⇧ =', T('Split view')),
      kb(isMac ? '⌥ ⌘ → / ←' : T('Ctrl Alt → / ←'), T('Changer d’espace (ou swipe sur la sidebar)')),
      h('div', { class: 'actions' }, later, go)
    ),
    {
      onClose: () => {
        state.onboarded = true;
        save();
      },
    }
  );
  go.addEventListener('click', () => {
    closeOverlay(true);
    if (hasArc) importArc();
    else openCmd('new');
  });
  if (later) later.addEventListener('click', () => closeOverlay());
}

async function importArc() {
  const res = await A.importArc().catch((e) => ({ error: e.message }));
  if (!res || res.error) {
    if (res && res.error !== 'cancel') toast(T('Import impossible : ') + res.error, { ms: 6000 });
    return;
  }
  const r = C.applyArcImport(state, res.data);
  state.importedArc = true;
  state.onboarded = true;
  commit();
  toast(T`Arc importé : ${r.spaces} espace${r.spaces > 1 ? 's' : ''}, ${r.tabs} onglet${r.tabs > 1 ? 's' : ''}`, { ms: 5000 });
}

async function setDefaultBrowser() {
  const r = await A.setDefaultBrowser();
  if (!r.packaged) toast(T('Il faut la version empaquetée de Héon (npm run dist) pour être navigateur par défaut.'), { ms: 6000 });
  else toast(r.ok ? T('Confirme dans la fenêtre macOS pour finaliser.') : T('Refusé — vérifie dans Réglages Système › Bureau et Dock.'), { ms: 6000 });
}

async function loadExtension() {
  const r = await A.loadExtension();
  if (!r || r.error) {
    if (r && r.error !== 'cancel') toast(T('Extension non chargée : ') + r.error, { ms: 6000 });
    return;
  }
  if (!state.settings.extensions.includes(r.path)) state.settings.extensions.push(r.path);
  save();
  toast(T`Extension « ${r.name} » chargée`);
}

// ---------------------------------------------------------------------------
// historique
// ---------------------------------------------------------------------------
function recordHistory(url, title, visit, favicon) {
  if (PRIVATE_WIN || !/^https?:/i.test(url || '')) return;
  let e = histIndex.get(url);
  if (!e) {
    e = { url, title: '', visits: 0, last: Date.now() };
    history.unshift(e);
    histIndex.set(url, e);
  }
  if (title) e.title = title;
  if (favicon) e.favicon = favicon;
  if (visit) {
    e.visits = (e.visits || 0) + 1;
    e.last = Date.now();
  }
  clearTimeout(ui.histT);
  ui.histT = setTimeout(() => {
    history.sort((a, b) => (b.last || 0) - (a.last || 0));
    if (history.length > 6000) for (const x of history.splice(6000)) histIndex.delete(x.url);
    A.saveHistory(history);
  }, 1500);
}

// ---------------------------------------------------------------------------
// toasts
// ---------------------------------------------------------------------------
function toast(text, opts = {}) {
  const box = $('#toasts');
  if (opts.key) {
    const old = $$('.toast', box).find((el) => el.dataset.key === opts.key);
    if (old) old.remove();
  }
  const el = h('div', { class: 'toast', dataset: opts.key ? { key: opts.key } : null }, h('span', null, text));
  const dismiss = () => {
    el.classList.add('out');
    setTimeout(() => el.remove(), 260);
  };
  if (opts.action) {
    const b = h('button', null, opts.action.label);
    b.addEventListener('click', () => {
      opts.action.run();
      dismiss();
    });
    el.append(b);
  }
  box.append(el);
  setTimeout(dismiss, opts.ms || 3000);
}

// ---------------------------------------------------------------------------
// commandes (menu natif / raccourcis)
// ---------------------------------------------------------------------------
function handleCommand(cmd) {
  if (cmd.startsWith('tab-')) {
    const n = +cmd.slice(4);
    const order = C.visibleOrder(state);
    const id = n === 9 ? order[order.length - 1] : order[n - 1];
    if (id) activate(id);
    return;
  }
  if (cmd.startsWith('space-')) {
    const sp = state.spaces[+cmd.slice(6) - 1];
    if (sp) switchSpace(sp.id);
    return;
  }
  switch (cmd) {
    case 'new-tab':
      return ui.cmd && ui.cmd.mode === 'new' ? closeOverlay() : openCmd('new');
    case 'location':
      return openCmd('edit');
    case 'close-tab':
      if (ui.overlay) return closeOverlay();
      if (ui.find) return closeFind(true);
      if (ui.sel.size > 1) return closeMany(selectedIds());
      return activeId() && closeTab(activeId());
    case 'reopen':
      return reopenClosed();
    case 'pin':
      return activeId() && togglePin(activeId());
    case 'copy-url':
      return copyUrl();
    case 'clear-data':
      return openClearData();
    case 'dark-site':
      return toggleDarkSite();
    case 'screenshot':
      return startScreenshot();
    case 'find':
      return openFind();
    case 'toggle-sidebar':
      return toggleSidebar();
    case 'split':
      return toggleSplit();
    case 'reload':
    case 'hard-reload':
    case 'back':
    case 'forward':
      return nav(cmd);
    case 'zoom-in':
      return zoom(0.5);
    case 'zoom-out':
      return zoom(-0.5);
    case 'zoom-reset':
      return zoom(0);
    case 'devtools': {
      const v = views.get(activeId());
      if (v && v.ready) safe(() => (v.wv.isDevToolsOpened() ? v.wv.closeDevTools() : v.wv.openDevTools()));
      return;
    }
    case 'next-tab':
      return cycleTab(1);
    case 'prev-tab':
      return cycleTab(-1);
    case 'next-space':
      return cycleSpace(1);
    case 'prev-space':
      return cycleSpace(-1);
    case 'archive':
      return openArchive();
    case 'settings':
      return openSettings();
    case 'addons':
      return openAddons();
    case 'print':
      return printActive();
    case 'new-private':
      return newPrivateSpace();
    case 'peek-close':
      return closePeek();
    case 'boost':
      return openBoost();
    case 'passwords':
      return openPasswords();
    case 'import-browser':
      return importBrowser();
    case 'downloads':
      return openDownloads();
    case 'translate':
      return translateActive();
    case 'reader':
      return toggleReader();
    case 'extensions':
      return openExtensions();
    case 'new-space':
      return newSpace();
    case 'new-folder':
      return newFolder();
    case 'import-arc':
      return importArc();
  }
}

init();
