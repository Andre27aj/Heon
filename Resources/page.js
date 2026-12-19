// Héon — addons (script injecté dans chaque page et chaque iframe, monde isolé « heon » de WebKit)
// Injecté au début de chaque document (WKUserScript) : tourne avant les scripts du site,
// sans exposer quoi que ce soit à la page.
'use strict';
// --- pont WebKit : heonBridge (messages vers Héon) et pageFrame (CSS, code dans le monde de la page) ---
// Ce script tourne dans le monde isolé « heon » (WKContentWorld) : la page ne voit ni ce pont ni
// la configuration. window.__HEON (config globale) et window.__HEON_TAB (cet onglet) sont posés par
// Héon juste avant ce script.
const heonBridge = (() => {
  const ch = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.heon;
  const listeners = {};
  const topHostOf = () => {
    const h = location.hostname.replace(/^www\./, '');
    if (window === window.top) return h;
    try { const a = location.ancestorOrigins; return new URL(a[a.length - 1]).hostname.replace(/^www\./, ''); } catch (_) { return h; }
  };
  const best = (map, h) => {
    let r = null, k0 = '';
    for (const [k, v] of Object.entries(map || {})) if ((h === k || h.endsWith('.' + k)) && k.length > k0.length) { r = v; k0 = k; }
    return r;
  };
  const pageConfig = (topHost) => {
    const G = window.__HEON || {};
    const h = (topHost || '').replace(/^www\./, '');
    const dark = best((G.dark || {}).sites, h);
    return Object.assign({}, G.enabled || {}, {
      speed: (G.speeds || {})[h] || 1,
      boost: best(G.boosts, h),
      dark: dark === null ? !!(G.dark || {}).all : !!dark,
      lang: G.lang || 'fr',
      mediaHold: !!(window.__HEON_TAB || {}).hold,
      hidden: best(G.hidden, h) || [],
      ai: !!G.ai,
      siteFont: G.siteFont || '',
      audio: best(G.audio, h),
      duck: !!G.duck,
    });
  };
  Object.defineProperty(window, '__heonEmit', {
    value: (name, data) => {
      if (name === 'arco-addons:update') { window.__HEON = data; data = pageConfig(topHostOf()); }
      for (const f of listeners[name] || []) { try { f(null, data); } catch (e) { console.error('[Héon]', e); } }
    },
  });
  return {
    send(name, ...args) { try { ch && ch.postMessage({ ch: name, args }); } catch (_) {} },
    invoke(name, ...args) { return ch ? ch.postMessage({ ch: name, args }) : Promise.reject(new Error('Héon indisponible')); },
    sendSync(name, ...args) { return name === 'arco-addons:config' ? pageConfig(args[0]) : null; },
    on(name, fn) { (listeners[name] = listeners[name] || []).push(fn); },
  };
})();
const pageFrame = {
  // code exécuté dans le monde de la page (Boost JS, Media Session) : passé à Héon, qui l'exécute dans cette frame
  executeJavaScript(code) { heonBridge.send('main-world', String(code)); return Promise.resolve(); },
  insertCSS(text) {
    const s = document.createElement('style');
    s.setAttribute('data-heon', '');
    s.textContent = text;
    const put = () => (document.head || document.documentElement).appendChild(s);
    if (document.documentElement) put();
    else new MutationObserver((_, o) => { if (document.documentElement) { o.disconnect(); put(); } }).observe(document, { childList: true });
    return s;
  },
  removeInsertedCSS(s) { try { s.remove(); } catch (_) {} },
};


(function () {
  if (!/^https?:$/.test(location.protocol)) return;

  // Page de connexion Google : Héon s'y présente comme Firefox (voir main.js). Firefox n'a pas
  // navigator.userAgentData : on le masque pour rester cohérent, et aucun addon n'y touche
  // (rien d'injecté là où se tape le mot de passe).
  if (location.hostname === 'accounts.google.com') {
    pageFrame.executeJavaScript(
      `try { Object.defineProperty(Navigator.prototype, 'userAgentData', { get: () => undefined, configurable: true }); } catch (_) {}`
    );
    return;
  }

  const isTop = window === window.top;
  const host = location.hostname.replace(/^www\./, '');
  const topHost = (() => {
    if (isTop) return host;
    try {
      const a = location.ancestorOrigins;
      return new URL(a[a.length - 1]).hostname.replace(/^www\./, '');
    } catch (_) {
      return host;
    }
  })();

  let cfg;
  try {
    cfg = heonBridge.sendSync('arco-addons:config', topHost);
  } catch (_) {
    return;
  }
  if (!cfg) return;

  // Traduction des quelques textes affichés dans les pages (même dictionnaire que src/i18n.js ;
  // ce script tourne dans le bac à sable et ne peut pas le charger). Langue donnée par Héon.
  const PAGE_EN = {
    "Ralentir (S)": "Slower (S)",
    "1× ↔ dernière vitesse (R)": "1× ↔ last speed (R)",
    "Accélérer (D)": "Faster (D)",
    " épisode": " episode",
    "Héon — mots de passe": "Héon — passwords",
    "Héon — mot de passe fort": "Héon — strong password",
    "Utiliser un mot de passe fort": "Use a strong password",
    "En générer un autre": "Generate another one",
    "Enregistré automatiquement dans Héon": "Saved automatically in Héon",
    "Ajouter à Héon": "Add to Héon",
    "Installation…": "Installing…",
    "Héon va te montrer ses permissions": "Héon will show you its permissions",
    "Ajoutée à Héon": "Added to Héon",
    "Bouton 🧩 en haut de la sidebar": "🧩 button at the top of the sidebar",
    "Installation impossible": "Installation failed",
    "Héon — cartes": "Héon — cards",
    "Revoir": "Rewatch",
    "passé": "skipped",
    "Autopromo": "Self-promotion",
    "Rappel d’abonnement": "Subscribe reminder",
    "Intro": "Intro",
    "Générique de fin": "End credits",
    "Traduction…": "Translating…",
    "Traduit par l’IA": "Translated by AI",
    "Original": "Original",
    "Fermer": "Close",
    "Ignorer": "Ignore",
    "Fautes trouvées par LanguageTool": "Mistakes found by LanguageTool",
    "Héon — adresses": "Héon — addresses",
    "Héon — adresse privée": "Héon — private address",
    "Créer une adresse privée @duck.com": "Create a private @duck.com address",
    "Les e-mails arrivent dans ta vraie boîte": "Emails still reach your real inbox",
    "Chargement…": "Loading…",
    "Télécharger": "Download",
    "Lecteur de Drive": "Drive player",
    "Impossible de lire cette vidéo ici. Elle peut être téléchargée.": "This video can’t be played here. You can download it.",
    "Clique sur ce qu’il faut masquer · ↑ élément plus grand · ↓ plus petit · Échap pour annuler": "Click what to hide · ↑ bigger element · ↓ smaller · Esc to cancel",
    "Expliquer": "Explain",
    "Lecture de la page…": "Reading the page…",
    "Gérer les mots de passe…": "Manage passwords…",
    "Traduire": "Translate",
    "Copier": "Copy",
    "IA de Héon": "Héon AI",
    "Active une IA dans Réglages › IA.": "Turn on an AI in Settings › AI.",
    "Image dans l’image": "Picture in picture",
  };
  let LANG = cfg.lang === 'en' ? 'en' : 'fr';
  heonBridge.on('arco-addons:update', (_e, c) => c && c.lang && (LANG = c.lang === 'en' ? 'en' : 'fr'));
  function T(a, ...vals) {
    const s = Array.isArray(a) && a.raw ? a.reduce((k, p, i) => k + p + (i < vals.length ? String(vals[i]) : ''), '') : a;
    return LANG === 'en' && typeof s === 'string' && PAGE_EN[s] !== undefined ? PAGE_EN[s] : s;
  }

  // ---------- utilitaires ----------
  const cssKeys = {};
  function setCSS(name, on, text) {
    if (on && !cssKeys[name]) cssKeys[name] = pageFrame.insertCSS(text, { cssOrigin: 'user' });
    else if (!on && cssKeys[name]) {
      pageFrame.removeInsertedCSS(cssKeys[name]);
      delete cssKeys[name];
    }
  }
  const onReady = (fn) => (document.readyState === 'loading' ? document.addEventListener('DOMContentLoaded', fn, { once: true }) : fn());
  const typing = (e) => {
    const t = e.composedPath ? e.composedPath()[0] : e.target;
    if (!t || !t.tagName) return false;
    return t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName);
  };
  const isHost = (h) => host === h || host.endsWith('.' + h);
  // Construction d'éléments sans innerHTML : YouTube, le Chrome Web Store… imposent les « Trusted Types »,
  // qui font échouer toute insertion de HTML sous forme de texte.
  function mk(tag, props, ...kids) {
    const e = document.createElement(tag);
    for (const [k, v] of Object.entries(props || {})) {
      if (v == null) continue;
      if (k === 'class') e.className = v;
      else if (k === 'text') e.textContent = v;
      else e.setAttribute(k, v);
    }
    for (const c of kids.flat()) if (c != null) e.append(c);
    return e;
  }
  const styleTag = (css) => mk('style', { text: css });

  const modules = [];

  // =====================================================================
  // 1. Vitesse vidéo : pastille sur les vidéos + raccourcis S / D / R
  //    (pas de flou d'arrière-plan sur ce qui se pose sur une vidéo : dans WebKit, backdrop-filter au-dessus d'une vidéo
  //     la fait clignoter / passer au noir, surtout quand la pastille apparaît ou disparaît)
  //    La pastille n'est jamais retirée puis remise (display) : chaque ajout / retrait d'un calque au-dessus de la vidéo
  //    oblige WebKit à recomposer la page, et la vidéo passait au noir ou changeait de luminosité (HDR) à chaque survol,
  //    puis 2 s plus tard quand la pastille partait. Elle reste en place, transparente et sans clics quand elle est cachée.
  // =====================================================================
  modules.push(
    (() => {
      const PRESETS = [1, 1.5, 2, 3];
      const STEP = 0.25;
      let on = false;
      let desired = cfg.speed || 1;
      let lastNonOne = desired !== 1 ? desired : 2;
      const expected = new WeakMap(); // vidéo -> vitesse que nous avons posée
      const loadedAt = new WeakMap(); // vidéo -> moment du dernier chargement
      let ui = null;
      let target = null; // vidéo survolée
      let hideT = 0;

      const fmt = (r) => (Math.round(r * 100) / 100).toString().replace('.', ',') + '×';
      const videos = () => [...document.querySelectorAll('video')];

      function setRate(v, r) {
        if (!v || Math.abs(v.playbackRate - r) < 0.001) return;
        expected.set(v, r);
        try {
          v.playbackRate = r;
        } catch (_) {
          /* source qui refuse (rare) */
        }
      }
      function applyAll() {
        for (const v of videos()) setRate(v, desired);
      }
      function change(r, persist = true) {
        desired = Math.min(16, Math.max(0.25, Math.round(r * 100) / 100));
        if (desired !== 1) lastNonOne = desired;
        applyAll();
        if (persist) heonBridge.send('arco-addons:speed', topHost, desired);
        if (ui) {
          renderUI();
          flash();
        }
      }

      // --- événements média (capture : play/ratechange ne remontent pas) ---
      const onLoad = (e) => {
        if (!on || !(e.target instanceof HTMLVideoElement)) return;
        loadedAt.set(e.target, performance.now());
        setRate(e.target, desired);
      };
      const onRate = (e) => {
        const v = e.target;
        if (!on || !(v instanceof HTMLVideoElement)) return;
        if (Math.abs(v.playbackRate - (expected.get(v) || -1)) < 0.001) return; // c'est nous
        // Le site remet sa vitesse juste après un chargement (vidéo suivante…) : on réimpose.
        if (performance.now() - (loadedAt.get(v) || 0) < 1500) return setRate(v, desired);
        // Sinon c'est l'utilisateur via le lecteur du site : on suit.
        desired = v.playbackRate;
        expected.set(v, desired);
        if (ui) renderUI();
      };

      // --- pastille ---
      function buildUI() {
        const hostEl = document.createElement('arco-speed');
        hostEl.style.cssText = 'all:initial;position:fixed;z-index:2147483647;top:0;left:0;display:block;pointer-events:none;will-change:transform,opacity';
        const root = hostEl.attachShadow({ mode: 'closed' });
        root.append(
          styleTag(`
          :host{all:initial}
          .pill{display:flex;align-items:center;gap:2px;padding:3px;border-radius:999px;background:rgba(18,18,22,.9);
            box-shadow:0 4px 18px rgba(0,0,0,.35),inset 0 0 0 1px rgba(255,255,255,.1);
            font:600 12px/1 -apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif;color:#fff;
            opacity:0;transition:opacity .16s ease;user-select:none;pointer-events:none;will-change:opacity}
          .pill.show{opacity:1;pointer-events:auto}
          button{all:unset;cursor:pointer;height:24px;min-width:24px;padding:0 7px;border-radius:999px;display:grid;place-items:center;
            color:rgba(255,255,255,.86);font:inherit;box-sizing:border-box;transition:background .12s ease}
          button:hover{background:rgba(255,255,255,.14);color:#fff}
          button:active{transform:scale(.94)}
          .val{min-width:46px;font-variant-numeric:tabular-nums;font-size:13px;color:#fff}
          .sep{width:1px;height:14px;background:rgba(255,255,255,.18);margin:0 3px}
          .p.on{background:#fff;color:#111}
          .presets{display:contents}
          .small .presets,.small .sep{display:none}`),
          mk(
            'div',
            { class: 'pill', part: 'pill' },
            mk('button', { class: 'dn', title: T('Ralentir (S)'), text: '−' }),
            mk('button', { class: 'val', title: T('1× ↔ dernière vitesse (R)') }),
            mk('button', { class: 'up', title: T('Accélérer (D)'), text: '+' }),
            mk('span', { class: 'sep' }),
            mk('span', { class: 'presets' }, PRESETS.map((p) => mk('button', { class: 'p', 'data-r': String(p), text: fmt(p) })))
          )
        );
        const pill = root.querySelector('.pill');
        root.querySelector('.dn').addEventListener('click', () => change(desired - STEP));
        root.querySelector('.up').addEventListener('click', () => change(desired + STEP));
        root.querySelector('.val').addEventListener('click', () => change(desired === 1 ? lastNonOne : 1));
        root.querySelectorAll('.p').forEach((b) => b.addEventListener('click', () => change(+b.dataset.r)));
        // les clics sur la pastille ne doivent pas mettre la vidéo en pause
        for (const t of ['click', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'dblclick']) hostEl.addEventListener(t, (e) => e.stopPropagation());
        hostEl.addEventListener('mouseenter', () => clearTimeout(hideT));
        hostEl.addEventListener('mouseleave', () => scheduleHide(1200));
        ui = { hostEl, root, pill, val: root.querySelector('.val'), presets: [...root.querySelectorAll('.p')] };
        renderUI();
      }
      function renderUI() {
        ui.val.textContent = fmt(desired);
        ui.presets.forEach((b) => b.classList.toggle('on', Math.abs(+b.dataset.r - desired) < 0.001));
      }
      function mount() {
        if (!ui) buildUI();
        // en plein écran, seul l'élément plein écran est visible : on s'y accroche
        const fs = document.fullscreenElement;
        const parent = fs && !(fs instanceof HTMLVideoElement) ? fs : document.documentElement;
        if (ui.hostEl.parentNode !== parent) parent.appendChild(ui.hostEl);
      }
      function place() {
        if (!ui || !target || !target.isConnected) return false;
        const r = target.getBoundingClientRect();
        if (r.width < 200 || r.height < 110) return false;
        ui.pill.classList.toggle('small', r.width < 420);
        ui.hostEl.style.transform = T`translate(${Math.max(4, r.left + 10)}px, ${Math.max(4, r.top + 10)}px)`;
        return true;
      }
      function show(ms) {
        mount();
        if (!place()) return;
        if (!ui.pill.classList.contains('show')) requestAnimationFrame(() => ui && ui.pill.classList.add('show'));
        scheduleHide(ms);
      }
      function scheduleHide(ms) {
        clearTimeout(hideT);
        hideT = setTimeout(() => {
          if (!ui) return;
          ui.pill.classList.remove('show');
        }, ms);
      }
      const flash = () => show(1600);

      // Survol : on cherche la vidéo sous la souris (les overlays des lecteurs captent la souris)
      let raf = 0;
      const onMove = (e) => {
        if (!on || raf) return;
        raf = requestAnimationFrame(() => {
          raf = 0;
          const x = e.clientX;
          const y = e.clientY;
          const hit = videos().find((v) => {
            const r = v.getBoundingClientRect();
            return x >= r.left && x <= r.right && y >= r.top && y <= r.bottom && r.width >= 200;
          });
          if (hit) {
            target = hit;
            show(2200);
          }
        });
      };
      const onKey = (e) => {
        if (!on || e.metaKey || e.ctrlKey || e.altKey || typing(e)) return;
        const k = e.key.toLowerCase();
        if (!'sdr'.includes(k) || e.key.length !== 1 || !videos().some((v) => v.readyState > 0)) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        if (!target || !target.isConnected) target = videos().sort((a, b) => b.offsetWidth * b.offsetHeight - a.offsetWidth * a.offsetHeight)[0];
        if (k === 's') change(desired - STEP);
        else if (k === 'd') change(desired + STEP);
        else change(desired === 1 ? lastNonOne : 1);
        flash();
      };
      const onScroll = () => ui && ui.pill.classList.contains('show') && place();
      const onFs = () => ui && mount();

      return {
        apply(c) {
          const want = !!c.videoSpeed;
          if (want === on) return;
          on = want;
          const m = on ? 'addEventListener' : 'removeEventListener';
          for (const t of ['loadedmetadata', 'play']) document[m](t, onLoad, true);
          document[m]('ratechange', onRate, true);
          window[m]('mousemove', onMove, { capture: true, passive: true });
          window[m]('keydown', onKey, true);
          window[m]('scroll', onScroll, { capture: true, passive: true });
          document[m]('fullscreenchange', onFs);
          if (on) onReady(applyAll);
          else {
            for (const v of videos()) setRate(v, 1);
            if (ui) ui.hostEl.remove();
            ui = null;
          }
        },
      };
    })()
  );

  // =====================================================================
  // 2. YouTube : sans miniatures, sans Shorts
  // =====================================================================
  if (isTop && isHost('youtube.com')) {
    const NO_THUMBS = `
      ytd-thumbnail, ytd-playlist-thumbnail, yt-thumbnail-view-model, yt-collection-thumbnail-view-model,
      a.ytLockupViewModelContentImage, .ytLockupViewModelContentImage, ytd-video-preview, #video-preview,
      ytd-moving-thumbnail-renderer, ytd-rich-grid-media #thumbnail, ytd-structured-description-video-lockup-renderer #thumbnail,
      ytd-compact-infocard-renderer #thumbnail, .ytp-videowall-still, .ytp-ce-video .ytp-ce-covering-image,
      .ytp-ce-playlist .ytp-ce-covering-image, .ytp-autonav-endscreen-upnext-thumbnail, .ytp-suggestion-image,
      ytd-notification-renderer .thumbnail-container { display: none !important; }
      .ytp-cued-thumbnail-overlay-image { background-image: none !important; }
      /* les cartes sans image restent lisibles */
      ytd-rich-item-renderer #details, ytd-rich-item-renderer .yt-lockup-view-model { margin-top: 0 !important; }
      ytd-rich-item-renderer { margin-bottom: 18px !important; }
    `;
    const NO_SHORTS = `
      ytd-reel-shelf-renderer, ytd-rich-shelf-renderer[is-shorts], ytm-shorts-lockup-view-model, ytm-shorts-lockup-view-model-v2,
      ytd-rich-section-renderer:has(ytd-rich-shelf-renderer[is-shorts]), ytd-rich-section-renderer:has(ytm-shorts-lockup-view-model),
      grid-shelf-view-model:has(ytm-shorts-lockup-view-model), ytd-item-section-renderer:has(> #contents > ytd-reel-shelf-renderer),
      ytd-video-renderer:has(a[href^="/shorts/"]), ytd-rich-item-renderer:has(a[href^="/shorts/"]),
      ytd-grid-video-renderer:has(a[href^="/shorts/"]), yt-lockup-view-model:has(a[href^="/shorts/"]),
      ytd-compact-video-renderer:has(a[href^="/shorts/"]),
      ytd-guide-entry-renderer:has(a[title="Shorts"]), ytd-guide-entry-renderer:has(a[href="/shorts/"]),
      ytd-mini-guide-entry-renderer:has(a[href="/shorts/"]), ytd-mini-guide-entry-renderer:has(a[title="Shorts"]),
      yt-chip-cloud-chip-renderer[arco-shorts],
      yt-tab-shape[tab-title="Shorts"], ytd-pivot-bar-item-renderer:has(.pivot-shorts) { display: none !important; }
    `;
    const shortsId = (u) => {
      const m = /^\/shorts\/([\w-]{6,})/.exec(u.pathname);
      return m && m[1];
    };
    let shortsOn = false;
    // Le filtre « Shorts » (recherche, accueil) n'a aucun attribut distinctif : on le repère au texte.
    const markChips = () => {
      for (const c of document.querySelectorAll('yt-chip-cloud-chip-renderer:not([arco-shorts])')) {
        if (c.textContent.trim() === 'Shorts') c.setAttribute('arco-shorts', '');
      }
    };
    let chipT = 0;
    const redirect = () => {
      const id = shortsOn && shortsId(location);
      if (id) return location.replace(T`/watch?v=${id}`);
      if (!shortsOn) return;
      markChips();
      clearTimeout(chipT);
      chipT = setTimeout(markChips, 1500); // les filtres arrivent parfois après la navigation
    };
    const onClick = (e) => {
      if (!shortsOn || e.button !== 0) return;
      const a = e.composedPath().find((n) => n.tagName === 'A' && n.href);
      if (!a) return;
      const u = new URL(a.href, location.href);
      const id = /(^|\.)youtube\.com$/.test(u.hostname) && shortsId(u);
      if (!id) return;
      e.preventDefault();
      e.stopImmediatePropagation();
      location.assign(T`/watch?v=${id}`);
    };
    modules.push({
      apply(c) {
        setCSS('yt-thumbs', !!c.ytNoThumbs, NO_THUMBS);
        setCSS('yt-shorts', !!c.ytNoShorts, NO_SHORTS);
        if (!!c.ytNoShorts === shortsOn) return;
        shortsOn = !!c.ytNoShorts;
        const m = shortsOn ? 'addEventListener' : 'removeEventListener';
        window[m]('click', onClick, true);
        document[m]('yt-navigate-finish', redirect);
        document[m]('yt-page-data-updated', redirect);
        window[m]('popstate', redirect);
        redirect(); // /shorts/… ouvert directement : redirection avant même le rendu
      },
    });
  }

  // =====================================================================
  // 3. Voiranime+ : thème sombre, grand lecteur, lecteur préféré, ⇧← / ⇧→
  // =====================================================================
  if (isTop && /(^|\.)voiranime\./.test(host)) {
    const CSS = `
      :root { color-scheme: dark; --va-bg:#0e0f13; --va-s1:#16171d; --va-s2:#1e2027; --va-line:#2a2c35; --va-tx:#e8e8ec; --va-mu:#9a9caa; --va-ac:#8b90ff; }
      html, body, .wrap, .body-wrap, .site-content, .c-page-content, .content-area, .main-col, .main-col-inner,
      .c-blog-post, .c-page, .c-page__content, .profile-manga, .profile-manga .tab-summary, .c-sub-header-nav,
      .site-footer, .bottom-footer, .c-sidebar, .sidebar-col, .widget, .widget-content, .page-content-listing,
      .listing-chapters_wrap, .entry-header, .entry-content, .read-container, .c-blog__content, .tab-wrap,
      .page-item-detail, .c-tabs-item, .manga-action, .version-chap, .main-navigation, .c-header__top,
      .settings-page, .c-page__inner, .reading-content-wrap, .manga-content, .summary_content_wrap,
      .post-content, .post-content_item, .summary__content, .c-blog__heading, .body-wrap > .site-content > div
      { background: var(--va-bg) !important; background-image: none !important; }
      body, .site-content, p, li, label, .summary-content, .summary-heading h5, .post-title h1, .post-title h3,
      .h4, h1, h2, h3, h4, h5, h6, .breadcrumb, .breadcrumb a, .heading, .c-blog__heading .h4, .post-on, .chapter-release-date i,
      .item-summary, .post-content_item .summary-heading h5, .score, .rating .score, .nav-footer a, .copyright
      { color: var(--va-tx) !important; }
      a { color: var(--va-tx); }
      a:hover { color: var(--va-ac) !important; }
      .post-on, .chapter-release-date i, .summary-content, .copyright, .breadcrumb li, .breadcrumb a { color: var(--va-mu) !important; }

      /* en-tête compact et collant */
      .site-header { position: sticky !important; top: 0; z-index: 1000; box-shadow: 0 1px 0 var(--va-line); }
      .site-header .main-navigation, .site-header .c-header__top { background: rgba(14,15,19,.97) !important; }
      .main-navigation { padding: 0 !important; }
      .main-navigation .main-navigation_wrap { padding: 12px 0 !important; }
      .site-header *, .site-content *, .c-sub-header-nav, .site-footer { border-color: var(--va-line) !important; }
      h3.h5 > a, .post-title a, .item-summary a, .genres-content a { color: var(--va-tx) !important; }
      .genres-content a:hover { color: var(--va-ac) !important; }
      .summary_content_wrap .summary_content, .tab-summary .summary_content { background: transparent !important; }
      .wp-pagenavi span, .wp-pagenavi a { background: var(--va-s2) !important; color: var(--va-tx) !important; border-color: var(--va-line) !important; border-radius: 8px !important; }
      .wp-pagenavi span.current { background: var(--va-ac) !important; color: #fff !important; }
      .asp_w .probox * { background: transparent !important; border: 0 !important; box-shadow: none !important; }
      input::placeholder { color: var(--va-mu) !important; opacity: 1 !important; }
      .main-navigation .wrap_branding img { max-height: 34px !important; width: auto !important; }
      .main-navigation .main-menu .nav > li > a, .main-navigation .main-menu ul li a { font-size: 13px !important; letter-spacing: .02em; padding-top: 8px !important; padding-bottom: 8px !important; }
      .c-sub-header-nav { border-bottom: 1px solid var(--va-line) !important; }
      .c-sub-header-nav .sub-nav_list > li > a, .c-sub-header-nav a { color: var(--va-mu) !important; font-size: 12px !important; }
      .c-sub-header-nav .c-sub-nav_wrap { padding: 6px 0 !important; min-height: 0 !important; }
      .c-sub-header-nav .sub-menu { background: var(--va-s1) !important; border: 1px solid var(--va-line) !important; border-radius: 10px; }

      /* cartes, listes, champs */
      .page-item-detail .item-thumb img, .summary_image img, .item-thumb img { border-radius: 10px !important; }
      .page-listing-item .row, .page-item-detail, .c-blog__heading { border-color: var(--va-line) !important; }
      .page-listing-item .row { border-bottom: 1px solid var(--va-line) !important; }
      .chapter-item .chapter a, .chapter-item .btn-link, .list-chapter .chapter-item .chapter a, .version-chap li a,
      .chapter-item .chapter .btn-link { background: var(--va-s2) !important; color: var(--va-tx) !important; border-radius: 8px !important; }
      .chapter-item .chapter a:hover, .version-chap li a:hover { background: var(--va-ac) !important; color: #fff !important; }
      .version-chap li { border-bottom: 1px solid var(--va-line) !important; padding: 10px 6px !important; }
      .profile-manga .summary_image, .profile-manga .tab-summary .summary_content_wrap, .profile-manga .post-content { background: var(--va-s1) !important; border-radius: 14px; }
      .profile-manga .summary_image { padding: 12px !important; }
      .c-blog__heading .h4 i, .c-blog__heading.style-2 i, .c-blog__heading:before { background: var(--va-ac) !important; color: #fff !important; }
      .c-blog__heading.style-2 { border-bottom-color: var(--va-line) !important; }
      .c-blog__heading.style-2 .h4:before, .c-blog__heading.style-2 .h4:after { border-color: transparent transparent transparent var(--va-ac) !important; }
      .c-nav-tabs ul li a, .nav-tabs .nav-link { color: var(--va-mu) !important; }
      .c-nav-tabs ul li.active a, .nav-tabs .nav-link.active { color: var(--va-ac) !important; border-color: var(--va-ac) !important; }
      input[type=text], input[type=search], .search-wrap input, .probox, .asp_w .probox, select, .c-selectpicker select, .selectpicker {
        background: var(--va-s2) !important; color: var(--va-tx) !important; border: 1px solid var(--va-line) !important; border-radius: 10px !important; box-shadow: none !important; }
      .asp_w, .asp_w_container .asp_w { border-radius: 12px !important; border: 1px solid var(--va-line) !important; background: var(--va-s2) !important; box-shadow: none !important; }
      .asp_w .probox .proinput input, .asp_w .probox input { color: var(--va-tx) !important; background: transparent !important; border: 0 !important; }
      .asp_w .probox .promagnifier .innericon svg, .asp_w .probox svg { fill: var(--va-mu) !important; }
      .btn, .c-btn, a.btn, .c-btn-custom-1, .manga-action a, .c-chapter-readmore .btn, #init-links a {
        background: var(--va-s2) !important; color: var(--va-tx) !important; border: 1px solid var(--va-line) !important; border-radius: 10px !important; box-shadow: none !important; }
      .btn:hover, a.btn:hover, #init-links a:hover { background: var(--va-ac) !important; border-color: var(--va-ac) !important; color: #fff !important; }
      .site-footer, .site-footer * { border-color: var(--va-line) !important; }
      .c-sidebar .widget, .widget { border-color: var(--va-line) !important; }
      hr, .border, .bordered { border-color: var(--va-line) !important; }
      ::selection { background: var(--va-ac); color: #fff; }
      ::-webkit-scrollbar { width: 10px; height: 10px; background: var(--va-bg); }
      ::-webkit-scrollbar-thumb { background: #2c2e38; border-radius: 10px; border: 2px solid var(--va-bg); }

      /* page d'épisode : grand lecteur, barre d'outils propre */
      body.reading-manga .c-sub-header-nav { display: none !important; }
      body.reading-manga #manga-reading-nav-foot { display: none !important; }
      body.reading-manga .c-page-content .container { max-width: min(1600px, 94vw) !important; }
      body.reading-manga .c-breadcrumb-wrapper, body.reading-manga .breadcrumb { margin: 12px 0 6px !important; padding: 0 !important; background: transparent !important; }
      body.reading-manga .breadcrumb li:last-child { color: var(--va-tx) !important; font-weight: 600; }
      .chapter-video-frame { margin: 10px 0 0 !important; }
      .chapter-video-frame p { margin: 0 !important; }
      .chapter-video-frame iframe { display: block; width: 100% !important; height: auto !important; aspect-ratio: 16 / 9;
        max-height: calc(100vh - 190px); background: #000; border-radius: 14px; box-shadow: 0 20px 60px rgba(0,0,0,.45), 0 0 0 1px var(--va-line); }
      #manga-reading-nav-head .wp-manga-nav { display: flex !important; align-items: center; gap: 8px 10px; flex-wrap: wrap; background: transparent !important; padding: 0 !important; }
      #manga-reading-nav-head .entry-header_wrap { flex: 0 0 100%; margin: 0 !important; padding: 0 !important; }
      #manga-reading-nav-head .entry-header_wrap .action-icon { display: none !important; }
      #manga-reading-nav-head .select-view { display: flex !important; align-items: center; gap: 8px; float: none !important; margin: 0 !important; }
      #manga-reading-nav-head .select-view .c-selectpicker { margin: 0 !important; float: none !important; }
      #manga-reading-nav-head .select-view select { height: 36px !important; padding: 0 30px 0 12px !important; font-size: 13px !important; }
      #manga-reading-nav-head .select-view .video-light { display: none !important; }
      #manga-reading-nav-head .select-pagination { float: none !important; margin: 0 !important; }
      #manga-reading-nav-head .nav-links { display: flex !important; gap: 8px; float: none !important; margin: 0 !important; }
      #manga-reading-nav-head .nav-links > div { float: none !important; margin: 0 !important; }
      #manga-reading-nav-head .nav-links .btn { height: 36px; display: inline-flex !important; align-items: center; gap: 6px; padding: 0 16px !important; font-size: 13px !important; font-weight: 600; }
      #manga-reading-nav-head .nav-links .btn::before, #manga-reading-nav-head .nav-links .btn::after {
        position: static !important; transform: none !important; margin: 0 !important; font: 600 14px/1 -apple-system, system-ui, sans-serif !important; display: inline !important; }
      #manga-reading-nav-head .prev_page::before { content: "←" !important; }
      #manga-reading-nav-head .prev_page::after, #manga-reading-nav-head .next_page::before { content: none !important; display: none !important; }
      #manga-reading-nav-head .next_page::after { content: "→" !important; }
      #manga-reading-nav-head .nav-links .next_page { background: var(--va-ac) !important; border-color: var(--va-ac) !important; color: #fff !important; }
      #manga-reading-nav-head .nav-links .next_page:hover { filter: brightness(1.12); }
      .arco-va-hint { color: var(--va-mu); font: 500 12px/1 -apple-system, system-ui, sans-serif; margin-left: auto; white-space: nowrap; }
      .arco-va-hint kbd { font: inherit; padding: 3px 6px; border-radius: 6px; background: var(--va-s2); border: 1px solid var(--va-line); color: var(--va-tx); }
      @media (max-width: 900px) { .arco-va-hint { display: none; } }
    `;
    const PREF = 'arco:va-host';
    let on = false;
    let enhanced = false;
    const episodeNav = (dir) => {
      const a = document.querySelector(`#manga-reading-nav-head .${dir < 0 ? 'prev_page' : 'next_page'}, .nav-links .${dir < 0 ? 'prev_page' : 'next_page'}`);
      if (a && a.href) location.href = a.href;
    };
    const onKey = (e) => {
      if (!on || !e.shiftKey || e.metaKey || e.ctrlKey || e.altKey || typing(e)) return;
      if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
      if (!document.querySelector('.chapter-video-frame')) return;
      e.preventDefault();
      episodeNav(e.key === 'ArrowLeft' ? -1 : 1);
    };
    function enhance() {
      if (!on || enhanced) return;
      const frame = document.querySelector('.chapter-video-frame');
      if (!frame) return;
      enhanced = true;
      const hosts = [...document.querySelectorAll('select.host-select')];
      // lecteur préféré : mémorisé au changement, réappliqué sur les épisodes suivants
      hosts.forEach((s) => s.addEventListener('change', () => safeSet(PREF, s.value)));
      const pref = safeGet(PREF);
      const forced = new URLSearchParams(location.search).has('host');
      const s = hosts[0];
      if (s && pref && !forced && s.value !== pref && [...s.options].some((o) => o.value === pref)) {
        s.value = pref;
        s.dispatchEvent(new Event('change', { bubbles: true }));
      }
      // aide clavier dans la barre
      const bar = document.querySelector('#manga-reading-nav-head .wp-manga-nav');
      if (bar && !bar.querySelector('.arco-va-hint')) {
        const hint = mk('span', { class: 'arco-va-hint' }, mk('kbd', { text: '⇧ ←' }), ' ', mk('kbd', { text: '⇧ →' }), T(' épisode'));
        const pag = bar.querySelector(':scope > .select-pagination');
        bar.insertBefore(hint, pag || null);
      }
      // amène le lecteur à l'écran
      const top = frame.getBoundingClientRect().top + scrollY - 140;
      if (top > 40 && scrollY < 10) scrollTo({ top: Math.max(0, top - 70), behavior: 'instant' });
    }
    const safeGet = (k) => {
      try {
        return localStorage.getItem(k);
      } catch (_) {
        return null;
      }
    };
    const safeSet = (k, v) => {
      try {
        localStorage.setItem(k, v);
      } catch (_) {
        /* stockage bloqué */
      }
    };
    modules.push({
      apply(c) {
        const want = !!c.voiranime;
        setCSS('voiranime', want, CSS);
        if (want === on) return;
        on = want;
        window[on ? 'addEventListener' : 'removeEventListener']('keydown', onKey, true);
        if (on) onReady(enhance);
      },
    });
  }

  // =====================================================================
  // 4. Mots de passe : proposer d'enregistrer, remplir au clic
  //    (le mot de passe n'arrive dans la page qu'après un clic sur le compte choisi)
  // =====================================================================
  modules.push(
    (() => {
      let started = false;
      let accounts = null;
      let menu = null;
      let lastSent = '';
      let filledAt = 0;
      const USER_KEY = 'arco:pw-user';
      const query = () => accounts || (accounts = heonBridge.invoke('pw:query').catch(() => []));
      const visible = (el) => !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
      const isPw = (el) => el instanceof HTMLInputElement && el.type === 'password';
      const isUserish = (el) =>
        el instanceof HTMLInputElement &&
        /^(text|email|tel|)$/.test(el.type) &&
        (/username|email/.test(el.autocomplete || '') || /user|login|mail|ident|account|compte/i.test(`${el.name} ${el.id} ${el.placeholder} ${el.getAttribute('aria-label') || ''}`));
      const scopeOf = (el) => el.form || el.closest('form') || el.getRootNode() || document;
      function userFieldFor(pw) {
        const inputs = [...scopeOf(pw).querySelectorAll('input')].filter((i) => visible(i) && /^(text|email|tel|)$/.test(i.type));
        const tagged = inputs.find((i) => /username|email/.test(i.autocomplete || ''));
        if (tagged) return tagged;
        const before = inputs.filter((i) => i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING);
        return before[before.length - 1] || inputs.find(isUserish) || null;
      }
      const pwFieldFor = (el) => [...scopeOf(el).querySelectorAll('input[type=password]')].find(visible) || null;
      const rememberUser = (v) => {
        try {
          if (v) sessionStorage.setItem(USER_KEY, v);
        } catch (_) {
          /* stockage bloqué */
        }
      };
      const lastUser = () => {
        try {
          return sessionStorage.getItem(USER_KEY) || '';
        } catch (_) {
          return '';
        }
      };

      // --- enregistrement ---
      function capture(root) {
        const pw = [...(root || document).querySelectorAll('input[type=password]')].find((p) => p.value && visible(p));
        if (!pw) {
          // connexion en deux étapes (identifiant puis mot de passe) : on retient l'identifiant
          const u = [...(root || document).querySelectorAll('input')].find((i) => isUserish(i) && i.value && visible(i));
          if (u) rememberUser(u.value);
          return;
        }
        const u = userFieldFor(pw);
        const username = (u && u.value) || lastUser();
        const key = username + '\u0000' + pw.value;
        if (key === lastSent) return;
        lastSent = key;
        heonBridge.send('pw:captured', { username, password: pw.value, generated: !!generated && pw.value === generated });
      }
      const onSubmit = (e) => {
        const scope = e.target instanceof HTMLFormElement ? e.target : document;
        capture(scope);
        try { captureAutofill(scope); } catch (_) {}
      };
      const onClick = (e) => {
        const b = e.composedPath().find((n) => n instanceof Element && n.matches('button, input[type=submit], input[type=button], [role=button]'));
        if (b) setTimeout(() => capture(b.closest('form') || document), 0);
        // paiement / livraison sans <form> envoyé (sites en JavaScript) : bouton de validation
        if (b && (b.matches('[type=submit]') || /pay|payer|commander|order|checkout|continu|valider|confirm|suivant|next|save|enregistr/i.test(b.textContent || b.value || '')))
          setTimeout(() => { try { captureAutofill(b.closest('form') || document); } catch (_) {} }, 0);
      };
      const onKey = (e) => {
        if (e.key === 'Enter' && e.target instanceof HTMLInputElement) setTimeout(() => capture(e.target.form || document), 0);
        if (e.key === 'Escape') closeMenu();
      };

      // --- remplissage ---
      function setValue(el, v) {
        if (!el) return;
        el.focus();
        el.value = v;
        el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
      }
      async function fill(field, id) {
        const r = await heonBridge.invoke('pw:fill', id).catch(() => null);
        if (!r) return;
        const pw = isPw(field) ? field : pwFieldFor(field);
        const user = isPw(field) ? userFieldFor(field) : field;
        filledAt = Date.now(); // le focus posé par le remplissage ne rouvre pas le menu
        if (user && r.username) setValue(user, r.username);
        if (pw) setValue(pw, r.password);
        closeMenu();
      }
      function closeMenu() {
        if (menu) menu.host.remove();
        menu = null;
      }
      // coque du menu (shadow DOM fermé : la page ne peut ni le lire ni le styler)
      function menuShell(field, title) {
        closeMenu();
        const host = document.createElement('arco-pw');
        host.style.cssText = 'all:initial;position:fixed;z-index:2147483647;top:0;left:0';
        const root = host.attachShadow({ mode: 'closed' });
        const box = mk('div', { class: 'm' }, mk('div', { class: 'h', text: title }));
        root.append(
          styleTag(`
          .m{min-width:220px;max-width:320px;padding:4px;border-radius:12px;background:rgba(250,250,252,.96);color:#111;
            -webkit-backdrop-filter:blur(16px);backdrop-filter:blur(16px);box-shadow:0 10px 30px rgba(0,0,0,.18),0 0 0 1px rgba(0,0,0,.08);
            font:13px/1.3 -apple-system,BlinkMacSystemFont,system-ui,sans-serif}
          @media (prefers-color-scheme: dark){.m{background:rgba(38,38,42,.96);color:#f2f2f5;box-shadow:0 10px 30px rgba(0,0,0,.45),0 0 0 1px rgba(255,255,255,.1)}}
          .h{padding:6px 10px 4px;font-size:11px;font-weight:600;opacity:.55}
          button{all:unset;box-sizing:border-box;display:flex;align-items:center;gap:10px;width:100%;padding:8px 10px;border-radius:8px;cursor:pointer}
          button:hover,button:focus-visible{background:rgba(127,127,140,.16)}
          .k{width:26px;height:26px;border-radius:7px;display:grid;place-items:center;background:rgba(127,127,140,.16);font-size:13px;flex:none}
          .u{font-weight:600;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
          .s{font-size:11px;opacity:.55;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
          .g{font:600 13px/1.2 ui-monospace,SFMono-Regular,Menlo,monospace;letter-spacing:.02em;opacity:1;color:#1a7f37}
          @media (prefers-color-scheme: dark){.g{color:#5fd47a}}
          .t{min-width:0}`),
          box
        );
        for (const t of ['mousedown', 'click', 'pointerdown']) host.addEventListener(t, (e) => e.stopPropagation());
        return { host, box, show() {
          document.documentElement.appendChild(host);
          const r = field.getBoundingClientRect();
          const below = r.bottom + 6 + box.offsetHeight < innerHeight;
          host.style.transform = T`translate(${Math.max(6, Math.min(r.left, innerWidth - box.offsetWidth - 6))}px, ${below ? r.bottom + 6 : Math.max(6, r.top - box.offsetHeight - 6)}px)`;
          menu = { host, field };
        } };
      }
      function menuItem(iconText, title, sub, subClass, onPick) {
        const b = mk('button', null, mk('span', { class: 'k', text: iconText }), mk('span', { class: 't' }, mk('div', { class: 'u', text: title }), mk('div', { class: 's' + (subClass ? ' ' + subClass : ''), text: sub })));
        b.addEventListener('mousedown', (e) => e.preventDefault()); // garde le focus sur le champ
        b.addEventListener('click', onPick);
        return b;
      }
      function openMenu(field, list) {
        const m = menuShell(field, T('Héon — mots de passe'));
        for (const a of list.slice(0, 6)) m.box.append(menuItem('🔑', a.username || '(sans identifiant)', a.site, '', () => fill(field, a.id)));
        m.box.append(menuItem('⚙︎', T('Gérer les mots de passe…'), '⌥⌘P', '', () => { closeMenu(); heonBridge.send('pw:manage'); }));
        m.show();
      }

      // --- mot de passe fort (comme Safari : « kidfu7-xyqTep-mophaz ») ---
      function rnd(n) {
        // tirage sans biais
        const a = new Uint32Array(1);
        const lim = Math.floor(0x100000000 / n) * n;
        let x;
        do {
          crypto.getRandomValues(a);
          x = a[0];
        } while (x >= lim);
        return x % n;
      }
      function strongPassword(max) {
        const L = 'abcdefghijkmnopqrstuvwxyz';
        const D = '23456789';
        if (max && max < 20) {
          // champ limité : alphanumérique dense, au moins une majuscule et un chiffre
          const A = L + L.toUpperCase() + D;
          const n = Math.max(8, max);
          const c = Array.from({ length: n }, () => A[rnd(A.length)]);
          c[rnd(n)] = D[rnd(D.length)];
          let up;
          do up = rnd(n);
          while (/\d/.test(c[up]));
          c[up] = L[rnd(L.length)].toUpperCase();
          return c.join('').slice(0, max);
        }
        const c = Array.from({ length: 18 }, () => L[rnd(L.length)]);
        const dig = rnd(18);
        let up;
        do up = rnd(18);
        while (up === dig);
        c[dig] = D[rnd(D.length)];
        c[up] = c[up].toUpperCase();
        return [c.slice(0, 6), c.slice(6, 12), c.slice(12)].map((g) => g.join('')).join('-');
      }
      const NEW_RE = /new|nouv|confirm|repeat|retype|again|verif|create|cr[ée]e|choos|choisi|regist|inscri|sign.?up|join/i;
      const OLD_RE = /current|old|actuel|ancien|existing/i;
      const labelOf = (el) => `${el.name} ${el.id} ${el.placeholder} ${el.getAttribute('aria-label') || ''}`;
      const isCurrentPw = (el) => el.autocomplete === 'current-password' || OLD_RE.test(labelOf(el));
      function isNewPw(el) {
        if (!isPw(el) || isCurrentPw(el)) return false;
        if (el.autocomplete === 'new-password') return true;
        if (NEW_RE.test(labelOf(el))) return true;
        const scope = scopeOf(el);
        if ([...scope.querySelectorAll('input[type=password]')].filter(visible).length >= 2) return true;
        const f = el.form;
        return !!(f && NEW_RE.test(`${f.id} ${f.name} ${f.getAttribute('action') || ''} ${f.className}`));
      }
      let generated = '';
      function useGenerated(field, pw) {
        generated = pw;
        const targets = [...scopeOf(field).querySelectorAll('input[type=password]')].filter((i) => visible(i) && !isCurrentPw(i) && (i === field || !i.value));
        for (const t of targets) setValue(t, pw);
        setValue(field, pw);
        closeMenu();
        // enregistré tout de suite : si l'inscription échoue après, le mot de passe n'est pas perdu
        const u = userFieldFor(field);
        heonBridge.send('pw:captured', { username: (u && u.value) || lastUser(), password: pw, generated: true });
        lastSent = ((u && u.value) || lastUser()) + '\u0000' + pw;
      }
      function openGenMenu(field) {
        const max = field.maxLength > 0 ? field.maxLength : 0;
        let pw = strongPassword(max);
        const m = menuShell(field, T('Héon — mot de passe fort'));
        const sub = () => m.box.querySelector('.s.g');
        m.box.append(
          menuItem('🔐', T('Utiliser un mot de passe fort'), pw, 'g', () => useGenerated(field, pw)),
          menuItem('↻', T('En générer un autre'), T('Enregistré automatiquement dans Héon'), '', () => {
            pw = strongPassword(max);
            sub().textContent = pw;
          })
        );
        m.show();
      }

      // --- adresses et cartes bancaires ---
      // type d'un champ : d'abord l'attribut autocomplete (standard), sinon nom / id / libellé (français et anglais)
      const AC = {
        'given-name': 'given', 'family-name': 'family', name: 'name', email: 'email', tel: 'tel', 'tel-national': 'tel',
        organization: 'org', 'street-address': 'street', 'address-line1': 'street', 'address-line2': 'street2',
        'postal-code': 'postal', 'address-level2': 'city', 'address-level1': 'region', country: 'country', 'country-name': 'country',
        'cc-name': 'ccName', 'cc-number': 'ccNumber', 'cc-exp': 'ccExp', 'cc-exp-month': 'ccExpMonth', 'cc-exp-year': 'ccExpYear', 'cc-csc': 'ccCsc',
      };
      const RULES = [
        ['ccCsc', /cvc|cvv|csc|security.?code|cryptogram|code.?de.?s[ée]curit[ée]|card.?code/i],
        ['ccExp', /mm\s*\/\s*(yy|aa)/i],
        ['ccExpMonth', /(exp|valid).*(month|mm\b|mois)|(month|mois).*(exp|valid)|cc.?month|expmonth/i],
        ['ccExpYear', /(exp|valid).*(year|yy|aa\b|ann[ée]e)|(year|ann[ée]e).*(exp|valid)|cc.?year|expyear/i],
        ['ccExp', /expir|exp.?date|mm\s*\/\s*(yy|aa)|date.?d.?exp|validit[ée]|cc.?exp/i],
        ['ccNumber', /card.?(number|no\b|num)|cc.?num|cardnumber|num[ée]ro.?(de.?)?(la.?)?carte|credit.?card|^cc$/i],
        ['ccName', /(card|cc).?(holder|name|owner)|name.?on.?card|titulaire|nom.?(sur|du.?titulaire)/i],
        ['email', /e.?mail|courriel/i],
        ['tel', /phone|t[ée]l[ée]phone|mobile|portable|\btel\b/i],
        ['given', /first.?name|given.?name|pr[ée]nom|fname/i],
        ['family', /last.?name|family.?name|surname|nom.?de.?famille|lname|^nom$/i],
        ['org', /company|organi[sz]ation|soci[ée]t[ée]|entreprise/i],
        ['street2', /address.?(line)?.?2|(ligne|line).?2|addr2|compl[ée]ment|appartement|b[aâ]timent|\bapt\b/i],
        ['postal', /zip|postal|post.?code|code.?postal|\bcp\b/i],
        ['city', /city|ville|town|locality|commune/i],
        ['region', /state|r[ée]gion|province|county|d[ée]partement/i],
        ['country', /country|pays/i],
        ['street', /address|adresse|street|\brue\b|addr|line.?1/i],
        ['name', /full.?name|^name$|your.?name|nom.?complet/i],
      ];
      function kindOf(el) {
        if (!(el instanceof HTMLInputElement || el instanceof HTMLSelectElement) || el.disabled) return null;
        if (el instanceof HTMLInputElement && !/^(text|email|tel|number|search|)$/.test(el.type)) return null;
        const toks = (el.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/);
        for (const t of toks.reverse()) if (AC[t]) return AC[t];
        if (el.type === 'email') return 'email';
        if (el.type === 'tel') return 'tel';
        const lab = el.labels && el.labels[0] ? el.labels[0].textContent : '';
        // chaque indice testé à part (une règle « ^nom$ » doit pouvoir viser le seul nom du champ)
        const parts = [el.name, el.id, el.getAttribute('placeholder'), el.getAttribute('aria-label'), lab].map((x) => (x || '').trim()).filter(Boolean);
        if (!parts.length || parts.some((x) => /search|recherche|coupon|promo|captcha/i.test(x))) return null;
        for (const [k, re] of RULES) if (parts.some((x) => re.test(x))) return k;
        return null;
      }
      const isCardKind = (k) => k && k.startsWith('cc');
      const PLACE = new Set(['street', 'street2', 'postal', 'city', 'region', 'country']);
      // le formulaire ressemble à une adresse : un champ de lieu (rue, code postal, ville…) et au moins 3 champs reconnus
      function addressForm(el, k) {
        const kinds = new Set(fieldsIn(scopeOf(el)).map(kindOf).filter((x) => x && !isCardKind(x)));
        return [...kinds].some((x) => PLACE.has(x)) && kinds.size >= 3;
      }
      const fieldsIn = (scope) => [...scope.querySelectorAll('input, select')].filter((i) => visible(i) && !i.disabled && !i.readOnly);
      function setSelect(sel, candidates) {
        const want = candidates.filter((c) => c !== '' && c != null).map((c) => String(c).toLowerCase());
        const opt = [...sel.options].find((o) => want.includes(o.value.toLowerCase()) || want.includes(o.text.trim().toLowerCase()));
        if (!opt) return;
        sel.value = opt.value;
        sel.dispatchEvent(new Event('input', { bubbles: true }));
        sel.dispatchEvent(new Event('change', { bubbles: true }));
      }
      function fillForm(scope, r, card) {
        filledAt = Date.now();
        const pad = (n) => String(n).padStart(2, '0');
        const all = fieldsIn(scope);
        const hasGiven = all.some((i) => kindOf(i) === 'given');
        for (const el of all) {
          const k = kindOf(el);
          if (!k || isCardKind(k) !== card || k === 'ccCsc') continue;
          if (el.value && el !== document.activeElement && el.tagName === 'INPUT') continue; // ne remplace pas ce qui est déjà tapé
          let v;
          if (k === 'ccExp') v = `${pad(r.ccExpMonth)}/${String(r.ccExpYear).slice(-2)}`;
          else if (k === 'ccExpMonth') v = el.tagName === 'SELECT' ? null : pad(r.ccExpMonth);
          else if (k === 'ccExpYear') v = el.tagName === 'SELECT' ? null : el.maxLength === 2 ? String(r.ccExpYear).slice(-2) : String(r.ccExpYear);
          else if (k === 'name' && !card) v = r.name;
          else if (k === 'family' && !hasGiven) v = r.name; // « Nom » seul : nom complet
          else v = r[k];
          if (el.tagName === 'SELECT') {
            if (k === 'ccExpMonth') setSelect(el, [r.ccExpMonth, pad(r.ccExpMonth)]);
            else if (k === 'ccExpYear') setSelect(el, [r.ccExpYear, String(r.ccExpYear).slice(-2)]);
            else if (k === 'country') setSelect(el, [r.countryCode, r.country]);
            else if (v) setSelect(el, [v]);
            continue;
          }
          if (v) setValue(el, String(v));
        }
        closeMenu();
      }
      async function openAutofillMenu(el, k) {
        const kind = isCardKind(k) ? 'card' : 'address';
        const list = await heonBridge.invoke('af:query', kind).catch(() => []);
        if (!list || !list.length || document.activeElement !== el) return;
        const m = menuShell(el, kind === 'card' ? T('Héon — cartes') : T('Héon — adresses'));
        for (const a of list.slice(0, 5))
          m.box.append(menuItem(kind === 'card' ? '💳' : '🏠', a.title, a.sub, '', async () => {
            const r = await heonBridge.invoke('af:fill', kind, a.id).catch(() => null);
            if (r) fillForm(scopeOf(el), r, kind === 'card');
            else closeMenu();
          }));
        m.show();
      }
      function openAliasMenu(el) {
        const m = menuShell(el, T('Héon — adresse privée'));
        m.box.append(menuItem('🦆', T('Créer une adresse privée @duck.com'), T('Les e-mails arrivent dans ta vraie boîte'), '', async () => {
          const r = await heonBridge.invoke('alias:new', location.hostname).catch(() => null);
          if (r && r.address) setValue(el, r.address);
          closeMenu();
        }));
        m.show();
      }
      // formulaire envoyé : Héon propose d'enregistrer une carte ou une adresse nouvelle
      let afSent = '';
      function captureAutofill(scope) {
        const vals = {};
        for (const el of fieldsIn(scope || document)) {
          const k = kindOf(el);
          if (!k || k === 'ccCsc' || !el.value) continue;
          if (!vals[k]) vals[k] = el.tagName === 'SELECT' ? (el.selectedOptions[0] ? (k === 'country' ? el.selectedOptions[0].text : el.value) : '') : el.value;
        }
        let d = null;
        if (vals.ccNumber && vals.ccNumber.replace(/\D/g, '').length >= 12) {
          let mo = vals.ccExpMonth, yr = vals.ccExpYear;
          if (vals.ccExp) { const m = /(\d{1,2})\s*[\/\-. ]\s*(\d{2,4})/.exec(vals.ccExp); if (m) { mo = m[1]; yr = m[2]; } }
          d = { kind: 'card', ccNumber: vals.ccNumber, ccName: vals.ccName || '', ccExpMonth: mo || '', ccExpYear: yr || '' };
        } else if (vals.street && (vals.postal || vals.city)) d = Object.assign({ kind: 'address' }, vals);
        if (!d) return;
        const key = JSON.stringify(d);
        if (key === afSent) return;
        afSent = key;
        heonBridge.send('af:captured', d);
      }

      // auto-test de Héon (copie de test seulement) : accès au remplissage depuis le monde « heon »
      if ((window.__HEON || {}).selftest)
        window.__heonTest = {
          async fillFirst(kind) {
            const l = await heonBridge.invoke('af:query', kind).catch(() => []);
            if (!l || !l.length) return 'empty';
            const r = await heonBridge.invoke('af:fill', kind, l[0].id).catch(() => null);
            if (!r) return 'refused';
            fillForm(document, r, kind === 'card');
            return 'ok';
          },
          capture() { captureAutofill(document); },
          kinds() { return [...document.querySelectorAll('input, select')].map((i) => (i.name || i.id) + '=' + kindOf(i)).join(','); },
        };

      const onFocus = async (e) => {
        if (Date.now() - filledAt < 1500) return;
        const el = e.composedPath()[0];
        if (el instanceof HTMLSelectElement) return;
        if (!(el instanceof HTMLInputElement) || el.readOnly || el.disabled) return;
        if (isNewPw(el)) {
          if (!el.value || el.value === generated) openGenMenu(el);
          return;
        }
        // inscription (ou lettre d'info) : une adresse privée @duck.com au lieu de la vraie
        if (cfg.duck && !el.value && kindOf(el) === 'email' && !fieldsIn(scopeOf(el)).some((i) => isPw(i) && !isNewPw(i))) {
          openAliasMenu(el);
          return;
        }
        const relevant = isPw(el) || (isUserish(el) && (pwFieldFor(el) || /username|email/.test(el.autocomplete || '')));
        if (!relevant) {
          // champ d'identifiant seul (1re étape d'une connexion, sans mot de passe visible) : les comptes du site
          if (isUserish(el) && !el.value) {
            const list = await query();
            if (list && list.length && document.activeElement === el) { openMenu(el, list); return; }
          }
          const k = kindOf(el);
          // une adresse seulement dans un vrai formulaire d'adresse : un champ e-mail, téléphone ou nom tout seul
          // (inscription à une lettre, connexion, recherche…) ne propose rien
          if (k && k !== 'ccCsc' && !el.value && (isCardKind(k) || addressForm(el, k))) openAutofillMenu(el, k);
          return;
        }
        if (el.autocomplete === 'new-password') return;
        const list = await query();
        if (list && list.length && document.activeElement && (document.activeElement === el || el.getRootNode().activeElement === el)) openMenu(el, list);
      };
      const onBlur = () => setTimeout(() => menu && menu.field !== document.activeElement && closeMenu(), 150);

      return {
        apply() {
          if (started) return;
          started = true;
          document.addEventListener('submit', onSubmit, true);
          window.addEventListener('click', onClick, true);
          window.addEventListener('keydown', onKey, true);
          document.addEventListener('focusin', onFocus, true);
          document.addEventListener('focusout', onBlur, true);
          window.addEventListener('scroll', closeMenu, { capture: true, passive: true });
          window.addEventListener('pagehide', () => capture(document));
        },
      };
    })()
  );

  // =====================================================================
  // 5. Boost : CSS / JS perso du site (réglé dans Héon, page principale seulement)
  // =====================================================================
  // réglages rapides du Boost : teinte des couleurs (les images et vidéos gardent les leurs) et police
  const BOOST_FONTS = {
    system: '-apple-system, system-ui, "Helvetica Neue", sans-serif',
    serif: '"New York", ui-serif, Georgia, serif',
    rounded: 'ui-rounded, "SF Pro Rounded", -apple-system, sans-serif',
    mono: 'ui-monospace, "SF Mono", Menlo, monospace',
  };
  const quick = (b, siteFont) => {
    let out = '';
    const h = Math.round(Number(b.hue) || 0) % 360;
    if (h) out += `html { filter: hue-rotate(${h}deg) !important; }
      img, video, picture, canvas, iframe, embed, object, svg image { filter: hue-rotate(-${h}deg) !important; }\n`;
    const f = BOOST_FONTS[b.font] || BOOST_FONTS[siteFont];
    if (f) out += `body, body :not(code):not(pre):not(kbd):not(samp):not(i):not([class*="icon"]):not([class*="Icon"]):not([class*="symbol"]) { font-family: ${f} !important; }\n`;
    return out;
  };
  if (isTop) {
    let boostCss = '';
    let jsDone = false;
    modules.push({
      apply(c) {
        const b = c.boost && c.boost.enabled !== false ? c.boost : null;
        // police de tous les sites (Réglages › Apparence), sauf si le Boost du site en choisit une autre
        const css = quick(b || {}, c.siteFont) + ((b && b.css) || '');
        if (css !== boostCss) {
          setCSS('boost', false);
          if (css) setCSS('boost', true, css);
          boostCss = css;
        }
        // le JS ne tourne qu'une fois par chargement de page (dans le monde de la page)
        if (b && b.js && !jsDone) {
          jsDone = true;
          onReady(() => pageFrame.executeJavaScript(`try { ${b.js}\n} catch (e) { console.error('[Héon Boost]', e); }`).catch(() => {}));
        }
      },
    });
  }

  // =====================================================================
  // 6. Chrome Web Store : bouton « Ajouter à Héon » (le bouton de Google ne marche que dans Chrome)
  // =====================================================================
  if (isTop && host === 'chromewebstore.google.com') {
    let ui = null;
    const idOf = () => (/\/detail\/(?:[^/]+\/)?([a-p]{32})(?:[/?#]|$)/.exec(location.pathname + '/') || [])[1] || null;
    function build() {
      const el = document.createElement('arco-store');
      el.style.cssText = 'all:initial;position:fixed;z-index:2147483647;right:24px;bottom:24px';
      const root = el.attachShadow({ mode: 'closed' });
      root.append(
        styleTag(`
        button{all:unset;cursor:pointer;display:flex;align-items:center;gap:10px;padding:12px 18px 12px 14px;border-radius:999px;
          background:linear-gradient(135deg,#8b7cf6,#c77dff 60%,#ff8fb1);color:#fff;
          font:600 14px/1 -apple-system,BlinkMacSystemFont,system-ui,sans-serif;box-shadow:0 10px 30px rgba(120,60,200,.35),0 0 0 1px rgba(255,255,255,.25) inset;
          transition:transform .15s ease,filter .15s ease}
        button:hover{transform:translateY(-1px);filter:brightness(1.06)}
        button[disabled]{cursor:default;filter:saturate(.6);transform:none}
        .i{width:22px;height:22px;border-radius:50%;background:rgba(255,255,255,.25);display:grid;place-items:center;font-size:15px}
        .s{font-weight:500;font-size:12px;opacity:.85;display:block;margin-top:3px}`),
        mk('button', null, mk('span', { class: 'i', text: '＋' }), mk('span', null, mk('span', { class: 't', text: T('Ajouter à Héon') }), mk('span', { class: 's' })))
      );
      const b = root.querySelector('button');
      const t = root.querySelector('.t');
      const s = root.querySelector('.s');
      const set = (icon, title, sub, busy) => {
        root.querySelector('.i').textContent = icon;
        t.textContent = title;
        s.textContent = sub || '';
        s.style.display = sub ? '' : 'none';
        b.disabled = !!busy;
      };
      set('＋', T('Ajouter à Héon'));
      b.addEventListener('click', async () => {
        const id = idOf();
        if (!id) return;
        set('…', T('Installation…'), T('Héon va te montrer ses permissions'), true);
        const r = await heonBridge.invoke('ext:install-from-store-page', id).catch((e) => ({ error: e.message }));
        if (r && r.path) set('✓', T('Ajoutée à Héon'), T('Bouton 🧩 en haut de la sidebar'), true);
        else if (r && r.error === 'cancel') set('＋', T('Ajouter à Héon'));
        else set('!', T('Installation impossible'), (r && r.error) || '', false);
      });
      document.documentElement.appendChild(el);
      return { el, reset: () => set('＋', T('Ajouter à Héon')) };
    }
    let lastId = null;
    const sync = () => {
      const id = idOf();
      if (!id) {
        if (ui) ui.el.remove();
        ui = null;
        lastId = null;
        return;
      }
      if (!ui) ui = build();
      else if (!ui.el.isConnected) document.documentElement.appendChild(ui.el);
      if (id !== lastId && lastId) ui.reset();
      lastId = id;
    };
    let started = false;
    modules.push({
      apply() {
        if (started) return;
        started = true;
        onReady(sync);
        setInterval(sync, 800); // le Store est une appli d'une seule page : l'adresse change sans rechargement
      },
    });
  }

  // =====================================================================
  // 7. Gestes façon Safari / iPhone
  //    - balayage horizontal à deux doigts : page précédente / suivante (flèche qui suit le doigt)
  //    - appui long sur un lien : aperçu (Peek), comme le « toucher prolongé » d'iOS
  // =====================================================================
  {
    // --- balayage ---
    let acc = 0;
    let idleT = 0;
    let fired = false;
    const canScrollX = (path, dir) => {
      for (const el of path) {
        if (!(el instanceof Element)) continue;
        const cs = getComputedStyle(el);
        if (!/(auto|scroll)/.test(cs.overflowX) || el.scrollWidth <= el.clientWidth + 1) continue;
        if (dir < 0 ? el.scrollLeft > 0 : el.scrollLeft + el.clientWidth < el.scrollWidth - 1) return true;
      }
      const se = document.scrollingElement;
      if (se && se.scrollWidth > se.clientWidth + 1 && (dir < 0 ? se.scrollLeft > 0 : se.scrollLeft + se.clientWidth < se.scrollWidth - 1)) return true;
      return false;
    };
    const reset = () => {
      if (acc) heonBridge.send('nav:swipe', { dir: acc < 0 ? -1 : 1, p: 0, done: false });
      acc = 0;
      fired = false;
    };
    window.addEventListener(
      'wheel',
      (e) => {
        if (!isTop || e.ctrlKey || e.metaKey || Math.abs(e.deltaX) < Math.abs(e.deltaY) * 1.6 || !e.deltaX) return;
        const dir = e.deltaX < 0 ? -1 : 1; // -1 : vers la gauche = page précédente
        if (canScrollX(e.composedPath(), dir)) return reset();
        clearTimeout(idleT);
        idleT = setTimeout(reset, 220);
        if (fired) return;
        if (acc && Math.sign(acc) !== dir) acc = 0;
        acc += e.deltaX;
        const p = Math.min(1, Math.abs(acc) / 160);
        heonBridge.send('nav:swipe', { dir, p, done: false });
        if (p >= 1) {
          fired = true;
          heonBridge.send('nav:swipe', { dir, p: 1, done: true });
        }
      },
      { passive: true, capture: true }
    );

    // --- appui long sur un lien → aperçu ---
    let pressT = 0;
    let start = null;
    let suppressClick = false;
    const cancel = () => {
      clearTimeout(pressT);
      start = null;
    };
    window.addEventListener(
      'pointerdown',
      (e) => {
        if (e.button !== 0 || e.shiftKey || e.metaKey || e.ctrlKey || e.altKey || e.pointerType === 'touch') return;
        const a = e.composedPath().find((n) => n instanceof HTMLAnchorElement && n.href);
        if (!a || !/^https?:/i.test(a.href)) return;
        start = { x: e.clientX, y: e.clientY };
        pressT = setTimeout(() => {
          if (!start) return;
          suppressClick = true;
          start = null;
          heonBridge.send('peek:request', a.href);
        }, 520);
      },
      true
    );
    window.addEventListener('pointermove', (e) => start && Math.hypot(e.clientX - start.x, e.clientY - start.y) > 8 && cancel(), true);
    // WebKit : pointerup n'arrive pas toujours (sites qui naviguent au clic, comme YouTube) → tout relâchement annule
    for (const t of ['pointerup', 'pointercancel', 'mouseup', 'click', 'auxclick', 'contextmenu', 'blur', 'pagehide', 'popstate'])
      window.addEventListener(t, cancel, true);
    window.addEventListener('scroll', cancel, { capture: true, passive: true });
    window.addEventListener('dragstart', cancel, true);
    window.addEventListener(
      'click',
      (e) => {
        if (!suppressClick) return;
        suppressClick = false;
        e.preventDefault();
        e.stopImmediatePropagation();
      },
      true
    );
  }

  // =====================================================================
  // 8. Pré-connexion : un lien survolé (ou pressé) ouvre déjà sa connexion (DNS + TLS),
  //    pour que la page suivante démarre sans attendre. Rien n'est chargé ni envoyé au site.
  // =====================================================================
  {
    let hoverT = 0;
    let lastOrigin = '';
    const hrefOf = (e) => {
      const a = e.composedPath().find((n) => n instanceof HTMLAnchorElement || (n instanceof Element && n.localName === 'area'));
      const href = a && a.href;
      return href && /^https?:/i.test(href) ? href : null;
    };
    const send = (href) => {
      let o;
      try {
        o = new URL(href).origin;
      } catch (_) {
        return;
      }
      if (o === lastOrigin || o === location.origin) return; // même site : la connexion est déjà ouverte
      lastOrigin = o;
      // WebKit : pas d'API de pré-connexion côté app, mais <link rel=preconnect> ouvre DNS + TLS vers ce site
      try {
        const l = document.createElement('link');
        l.rel = 'preconnect';
        l.href = o;
        (document.head || document.documentElement).appendChild(l);
        setTimeout(() => l.remove(), 15000);
      } catch (_) {}
    };
    document.addEventListener(
      'mouseover',
      (e) => {
        clearTimeout(hoverT);
        const href = hrefOf(e);
        if (href) hoverT = setTimeout(() => send(href), 60);
      },
      { capture: true, passive: true }
    );
    document.addEventListener(
      'pointerdown',
      (e) => {
        const href = e.button === 0 || e.button === 1 ? hrefOf(e) : null;
        if (href) send(href);
      },
      { capture: true, passive: true }
    );
  }

  // =====================================================================
  // 9. ⌘+clic (ou clic molette) sur un lien : nouvel onglet en arrière-plan, sans quitter la page.
  //    Les liens ordinaires le font déjà, mais beaucoup de sites (React, applis web) gèrent leurs
  //    liens en JavaScript et changent alors la page courante : on passe avant eux.
  //    ⌘+Maj+clic : nouvel onglet affiché tout de suite (comme Chrome et Safari).
  // =====================================================================
  {
    const mac = navigator.platform.startsWith('Mac');
    const linkOf = (e) => {
      const a = e.composedPath().find((n) => n instanceof HTMLAnchorElement || (n instanceof Element && n.localName === 'area'));
      if (!a || a.hasAttribute('download')) return null;
      const href = a.href;
      if (!href || !/^https?:/i.test(href)) return null;
      // simple ancre dans la même page (#section) : on laisse le site faire ; mais une route d'appli web
      // (#/boite, #!/page) est une vraie page : nouvel onglet
      const here = location.href.split('#')[0];
      const [base, hash = ''] = href.split('#');
      if (href.includes('#') && base === here && !/^!?\//.test(hash)) return null;
      return href;
    };
    const onClick = (e) => {
      if (!e.isTrusted || e.altKey) return; // ⌥+clic = télécharger
      const mod = e.type === 'auxclick' ? e.button === 1 : e.button === 0 && (mac ? e.metaKey : e.ctrlKey);
      if (!mod) return;
      const href = linkOf(e);
      // pas un vrai lien (carte, bouton, ligne de tableau qui change la page en JavaScript) : Héon est prévenu
      // et envoie dans un nouvel onglet la page que le site ouvre juste après, au lieu de quitter celle-ci
      if (!href) {
        if (isTop && !e.composedPath().some((n) => n instanceof HTMLAnchorElement)) heonBridge.send('link:cmd-press', !!e.shiftKey);
        return;
      }
      e.preventDefault();
      e.stopImmediatePropagation();
      heonBridge.send('link:open-tab', href, !!e.shiftKey);
    };
    window.addEventListener('click', onClick, true);
    window.addEventListener('auxclick', onClick, true);
  }

  // =====================================================================
  // 10. Onglet ouvert en arrière-plan : vidéos et sons en pause jusqu'à ce qu'on l'affiche
  //     (une vidéo YouTube ouverte d'un ⌘+clic démarre quand on va sur l'onglet, pas avant).
  // =====================================================================
  {
    let hold = !!cfg.mediaHold;
    const held = new Set();
    const stop = (m) => {
      held.add(m);
      try {
        m.pause();
      } catch (_) {}
    };
    // les événements média ne remontent pas, mais passent par la phase de capture
    window.addEventListener(
      'play',
      (e) => {
        if (hold && e.target instanceof HTMLMediaElement) stop(e.target);
      },
      true
    );
    heonBridge.on('arco-media:hold', (_e, on) => {
      hold = !!on;
      if (hold) {
        document.querySelectorAll('video, audio').forEach((m) => !m.paused && stop(m));
        return;
      }
      for (const m of held) if (m.isConnected && m.paused) m.play().catch(() => {});
      held.clear();
    });
  }

  // requêtes des addons, faites par Héon (seulement vers SponsorBlock, DeArrow, Return YouTube Dislike, LanguageTool)
  const net = (url, opt) => heonBridge.invoke('net:fetch', url, opt || {}).catch(() => null);
  const sha256Prefix = async (s) => {
    const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s));
    return [...new Uint8Array(d)].slice(0, 2).map((b) => b.toString(16).padStart(2, '0')).join('');
  };

  // =====================================================================
  // 10a. YouTube : SponsorBlock (passages sponsorisés sautés), Return YouTube Dislike, DeArrow
  //      (titres / miniatures de la communauté). Les vidéos sont demandées par préfixe de hachage
  //      (4 caractères) : le serveur ne sait pas quelle vidéo est regardée.
  // =====================================================================
  if (isTop && isHost('youtube.com'))
    modules.push(
      (() => {
        const CSS = `
          .heon-sb-toast { position: absolute; left: 12px; bottom: 64px; z-index: 70; display: flex; gap: 10px; align-items: center;
            padding: 8px 12px; border-radius: 10px; background: rgba(20,20,24,.86); color: #fff; font: 500 13px/1.2 -apple-system, system-ui, sans-serif;
            transition: opacity .3s; }
          .heon-sb-toast button { all: unset; cursor: pointer; padding: 4px 9px; border-radius: 7px; background: rgba(255,255,255,.16); font-weight: 600; }
          .heon-sb-bar { position: absolute; inset: 0; pointer-events: none; z-index: 40; }
          .heon-sb-bar i { position: absolute; top: 0; bottom: 0; background: #00d400; opacity: .85; }
          .heon-sb-bar i.selfpromo { background: #ffff00; } .heon-sb-bar i.interaction { background: #cc00ff; }
          .heon-sb-bar i.intro { background: #00ffff; } .heon-sb-bar i.outro { background: #0202ed; }
          .heon-ryd { margin-left: 6px; font: 500 14px/1 Roboto, Arial, sans-serif; white-space: nowrap; }
        `;
        const CATS = ['sponsor', 'selfpromo', 'interaction', 'intro', 'outro'];
        const NAMES = { sponsor: 'Sponsor', selfpromo: 'Autopromo', interaction: 'Rappel d’abonnement', intro: 'Intro', outro: 'Générique de fin' };
        // intros et génériques : sautés seulement si l'option est active
        const wanted = (s) => (s.cat !== 'intro' && s.cat !== 'outro') || !!c.ytIntro;
        let c = {};
        let vid = '';
        let segs = [];
        const unskipped = new Set();
        let video = null;
        const videoId = () => (location.pathname === '/watch' ? new URLSearchParams(location.search).get('v') || '' : '');
        const player = () => document.querySelector('#movie_player');
        const adShowing = () => !!document.querySelector('#movie_player.ad-showing, #movie_player.ad-interrupting');

        // ---- SponsorBlock ----
        async function loadSegments(id) {
          segs = [];
          drawBar();
          if (!c.ytAddons || !id) return;
          const r = await net(`https://sponsor.ajay.app/api/skipSegments/${await sha256Prefix(id)}?categories=${encodeURIComponent(JSON.stringify(CATS))}`);
          if (id !== vid || !r || r.status !== 200 || !r.body) return;
          try {
            const v = JSON.parse(r.body).find((x) => x.videoID === id);
            segs = v ? v.segments.filter((s) => s.actionType === 'skip' && CATS.includes(s.category)).map((s) => ({ a: s.segment[0], b: s.segment[1], cat: s.category, id: s.UUID })) : [];
          } catch (_) { segs = []; }
          drawBar();
        }
        function toast(text, undo) {
          const p = player();
          if (!p) return;
          p.querySelectorAll('.heon-sb-toast').forEach((t) => t.remove());
          const b = mk('button', { type: 'button', text: T('Revoir') });
          const t = mk('div', { class: 'heon-sb-toast' }, mk('span', { text }), b);
          b.addEventListener('click', (e) => { e.stopPropagation(); undo(); t.remove(); });
          p.appendChild(t);
          setTimeout(() => { t.style.opacity = '0'; setTimeout(() => t.remove(), 400); }, 5000);
        }
        function onTime() {
          const v = video;
          if (!c.ytAddons || !v || !segs.length || adShowing() || (v.paused && v.currentTime === 0)) return;
          const t = v.currentTime;
          for (const s of segs) {
            if (!wanted(s) || unskipped.has(s.id) || t < s.a || t >= s.b - 0.3) continue;
            v.currentTime = s.b;
            toast(T(NAMES[s.cat] || 'Sponsor') + ' ' + T('passé'), () => { unskipped.add(s.id); v.currentTime = s.a; });
            break;
          }
        }
        function drawBar() {
          document.querySelectorAll('.heon-sb-bar').forEach((b) => b.remove());
          const v = video, bar = document.querySelector('.ytp-progress-bar');
          if (!c.ytAddons || !segs.length || !v || !bar || !(v.duration > 0)) return;
          const layer = mk('div', { class: 'heon-sb-bar' });
          for (const s of segs.filter(wanted)) {
            const i = mk('i', { class: s.cat });
            i.style.left = (s.a / v.duration) * 100 + '%';
            i.style.width = Math.max(0.2, ((s.b - s.a) / v.duration) * 100) + '%';
            layer.appendChild(i);
          }
          bar.appendChild(layer);
        }
        function hookVideo() {
          const v = document.querySelector('video.html5-main-video') || document.querySelector('#movie_player video');
          if (v === video) return;
          if (video) { video.removeEventListener('timeupdate', onTime); video.removeEventListener('loadedmetadata', drawBar); }
          video = v;
          if (v) { v.addEventListener('timeupdate', onTime); v.addEventListener('loadedmetadata', drawBar); }
        }

        // ---- Return YouTube Dislike ----
        const fmt = (n) => { try { return new Intl.NumberFormat(LANG === 'en' ? 'en' : 'fr', { notation: 'compact', maximumFractionDigits: 1 }).format(n); } catch (_) { return String(n); } };
        async function loadDislikes(id) {
          document.querySelectorAll('.heon-ryd').forEach((x) => x.remove());
          if (!c.ytDislikes || !id) return;
          const r = await net(`https://returnyoutubedislikeapi.com/votes?videoId=${encodeURIComponent(id)}`);
          if (id !== vid || !r || r.status !== 200) return;
          let n;
          try { n = JSON.parse(r.body).dislikes; } catch (_) { return; }
          if (typeof n !== 'number') return;
          for (let i = 0; i < 20 && id === vid; i++) {
            const btn = document.querySelector('ytd-watch-metadata dislike-button-view-model button, ytd-watch-metadata #segmented-dislike-button button, #top-level-buttons-computed dislike-button-view-model button');
            if (btn) {
              btn.querySelectorAll('.heon-ryd').forEach((x) => x.remove());
              btn.appendChild(mk('span', { class: 'heon-ryd', text: fmt(n) }));
              btn.style.width = 'auto';
              btn.style.paddingRight = '14px';
              return;
            }
            await new Promise((res) => setTimeout(res, 500));
          }
        }

        // ---- DeArrow ----
        const branding = new Map(); // id → { title, time } | null
        const cleanTitle = (t) => t.replace(/(^|\s)>(\S)/g, '$1$2').trim();
        async function brandingOf(id) {
          if (branding.has(id)) return branding.get(id);
          branding.set(id, null);
          const r = await net(`https://sponsor.ajay.app/api/branding/${await sha256Prefix(id)}`);
          let out = null;
          try {
            const b = r && r.status === 200 && JSON.parse(r.body)[id];
            if (b) {
              const t = (b.titles || []).find((x) => !x.original && (x.locked || x.votes >= 0));
              const th = (b.thumbnails || []).find((x) => !x.original && (x.locked || x.votes >= 0) && typeof x.timestamp === 'number');
              out = { title: t ? cleanTitle(t.title) : '', time: th ? th.timestamp : null };
            }
          } catch (_) { out = null; }
          branding.set(id, out);
          return out;
        }
        const thumbs = new Map();
        async function thumbOf(id, time) {
          const k = id + '@' + time;
          if (thumbs.has(k)) return thumbs.get(k);
          thumbs.set(k, '');
          const r = await net(`https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=${encodeURIComponent(id)}&time=${time}`, { as: 'dataurl' });
          const u = r && r.status === 200 && r.body ? r.body : '';
          thumbs.set(k, u);
          return u;
        }
        const idFromHref = (h) => { const m = /[?&]v=([\w-]{11})/.exec(h || ''); return m && m[1]; };
        const CARD_SEL = 'ytd-rich-grid-media, ytd-video-renderer, ytd-compact-video-renderer, ytd-grid-video-renderer, yt-lockup-view-model, ytd-playlist-video-renderer';
        const TITLE_SEL = '#video-title, a.yt-lockup-metadata-view-model__title > span, .yt-lockup-metadata-view-model-wiz__title > span, h3.yt-lockup-metadata-view-model__heading-reset span.yt-core-attributed-string';
        const itemId = (el) => {
          const a = el.closest('a[href*="watch?v="]') || ((el.closest(CARD_SEL) || el.parentElement || el).querySelector('a[href*="watch?v="]'));
          return a ? idFromHref(a.getAttribute('href')) : null;
        };
        async function dearrowItem(el, id) {
          el.setAttribute('data-heon-da', id);
          const b = await brandingOf(id);
          if (!b || !c.deArrow || el.getAttribute('data-heon-da') !== id) return;
          if (b.title) { el.textContent = b.title; el.setAttribute('title', b.title); }
          if (b.time != null && !c.ytNoThumbs) {
            const card = el.closest(CARD_SEL);
            const img = card && card.querySelector('ytd-thumbnail img, yt-thumbnail-view-model img, img.yt-core-image');
            if (img) {
              const u = await thumbOf(id, b.time);
              if (u && el.getAttribute('data-heon-da') === id) { img.src = u; img.removeAttribute('srcset'); }
            }
          }
        }
        async function dearrowWatch(id) {
          const h = document.querySelector('ytd-watch-metadata h1 yt-formatted-string, ytd-watch-metadata #title h1');
          if (!h) return;
          const b = await brandingOf(id);
          if (b && b.title && id === vid && c.deArrow) { h.textContent = b.title; h.setAttribute('title', b.title); }
        }
        let scanT = 0;
        function scanTitles() {
          if (!c.deArrow || document.hidden) return;
          let n = 0;
          for (const el of document.querySelectorAll(TITLE_SEL)) {
            if (n >= 40) break;
            const r = el.getBoundingClientRect();
            if (!r.width || r.bottom < -200 || r.top > innerHeight + 600) continue;
            const id = itemId(el);
            if (!id || el.getAttribute('data-heon-da') === id) continue;
            n++;
            dearrowItem(el, id);
          }
        }

        // ---- navigation interne de YouTube ----
        function onNav() {
          hookVideo();
          const id = videoId();
          if (id === vid) return;
          vid = id;
          unskipped.clear();
          loadSegments(id);
          loadDislikes(id);
          if (c.deArrow && id) setTimeout(() => dearrowWatch(id), 800);
        }
        if ((window.__HEON || {}).selftest) window.__heonYT = { state: () => ({ vid, segs: segs.length, ryd: !!document.querySelector('.heon-ryd')}) };
        let started = false;
        function start() {
          if (started) return;
          started = true;
          setCSS('yt-extras', true, CSS);
          document.addEventListener('yt-navigate-finish', () => { vid = ''; setTimeout(onNav, 300); });
          window.addEventListener('scroll', () => { clearTimeout(scanT); scanT = setTimeout(scanTitles, 250); }, { passive: true });
          setInterval(() => {
            hookVideo();
            if (video && segs.length && !document.querySelector('.heon-sb-bar')) drawBar();
            scanTitles();
          }, 2000);
          onReady(() => setTimeout(onNav, 500));
        }
        return {
          apply(cfg) {
            const was = c;
            c = cfg;
            if (!(c.ytAddons || c.ytDislikes || c.deArrow)) { segs = []; drawBar(); document.querySelectorAll('.heon-ryd').forEach((x) => x.remove()); return; }
            start();
            if (was.ytAddons !== c.ytAddons || was.ytDislikes !== c.ytDislikes) { vid = ''; onReady(() => setTimeout(onNav, 300)); }
          },
        };
      })()
    );

  // =====================================================================
  // 10d. Masquer un élément pour de bon (⇧⌘H) : on pointe, on clique, il disparaît sur ce site, aussi aux prochaines visites.
  //      Gardé par site sous forme de sélecteurs CSS, remis par une feuille de style posée avant que la page s'affiche.
  //      Seulement dans la page principale (pas dans les iframes).
  if (window === window.top) modules.push(
    (() => {
      let applied = '';
      let local = [];
      const toCSS = (list) => (list.length ? list.join(',\n') + ' { display: none !important; }' : '');
      const setHidden = (list) => {
        const css = toCSS(list);
        if (css === applied) return;
        setCSS('heon-hidden', false);
        applied = css;
        if (css) setCSS('heon-hidden', true, css);
      };
      // classes et id générés (css-1x2y3z, sc-abc123, _a1b2c3…) : changent à chaque version du site, inutilisables
      const random = (s) => /\d{4,}|[a-f0-9]{8,}|^(css|sc|jsx|svelte|emotion)-|^_[a-zA-Z0-9]{5,}$|__[a-zA-Z0-9]{5,}$/.test(s);
      const part = (el) => {
        if (el.id && !random(el.id) && document.querySelectorAll('#' + CSS.escape(el.id)).length === 1) return { p: '#' + CSS.escape(el.id), unique: true };
        let p = el.tagName.toLowerCase();
        const cls = [...el.classList].filter((c) => !random(c) && c.length < 40).slice(0, 3);
        if (cls.length) p += cls.map((c) => '.' + CSS.escape(c)).join('');
        return { p, unique: false };
      };
      const count = (sel) => { try { return document.querySelectorAll(sel).length; } catch (_) { return 0; } };
      function selectorFor(el) {
        const parts = [];
        let e = el;
        while (e && e.nodeType === 1 && e !== document.documentElement && e !== document.body) {
          const { p, unique } = part(e);
          if (unique) { parts.unshift(p); break; }
          let q = p;
          const par = e.parentElement;
          if (par && [...par.children].filter((x) => x.matches(p)).length > 1) {
            q += ':nth-of-type(' + ([...par.children].filter((x) => x.tagName === e.tagName).indexOf(e) + 1) + ')';
          }
          parts.unshift(q);
          if (count(parts.join(' > ')) === 1) break;
          e = par;
        }
        if (e === document.body) parts.unshift('body');
        return parts.join(' > ');
      }
      const labelOf = (el) => {
        const t = (el.getAttribute('aria-label') || el.innerText || el.getAttribute('alt') || '').replace(/\s+/g, ' ').trim();
        return (t ? t.slice(0, 60) : '<' + el.tagName.toLowerCase() + '>');
      };

      let picking = false;
      function pick() {
        if (picking || !document.body) return;
        picking = true;
        const hostEl = document.createElement('heon-picker');
        hostEl.style.cssText = 'all: initial; position: fixed; inset: 0; z-index: 2147483647; pointer-events: none;';
        const root = hostEl.attachShadow({ mode: 'closed' });
        const box = mk('div', { class: 'box' });
        const tip = mk('div', { class: 'tip' });
        const bar = mk('div', { class: 'bar', text: T('Clique sur ce qu’il faut masquer · ↑ élément plus grand · ↓ plus petit · Échap pour annuler') });
        root.append(styleTag(`
          .box { position: fixed; border: 2px solid #8b7cf6; background: rgba(139,124,246,.18); border-radius: 4px; transition: all .06s; pointer-events: none; }
          .tip { position: fixed; font: 600 11px -apple-system, system-ui; color: #fff; background: #8b7cf6; padding: 2px 6px; border-radius: 4px; pointer-events: none; white-space: nowrap; }
          .bar { position: fixed; left: 50%; bottom: 18px; transform: translateX(-50%); font: 13px -apple-system, system-ui; color: #fff;
                 background: rgba(30,30,36,.92); padding: 9px 14px; border-radius: 10px; box-shadow: 0 6px 24px rgba(0,0,0,.3); pointer-events: none; }`), box, tip, bar);
        document.documentElement.appendChild(hostEl);
        let cur = null;
        const trail = [];
        const show = (el) => {
          cur = el;
          if (!el) { box.style.display = tip.style.display = 'none'; return; }
          const r = el.getBoundingClientRect();
          Object.assign(box.style, { display: 'block', left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px' });
          tip.textContent = el.tagName.toLowerCase() + (el.id ? '#' + el.id : '') + '  ' + Math.round(r.width) + '×' + Math.round(r.height);
          Object.assign(tip.style, { display: 'block', left: Math.max(4, r.left) + 'px', top: Math.max(4, r.top - 22) + 'px' });
        };
        const ok = (el) => el && el !== document.documentElement && el !== document.body && el !== hostEl;
        const onMove = (e) => {
          const el = document.elementFromPoint(e.clientX, e.clientY);
          if (ok(el) && el !== cur) { trail.length = 0; show(el); }
        };
        const stop = (e) => { e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); };
        const finish = () => {
          picking = false;
          removeEventListener('mousemove', onMove, true);
          for (const t of ['mousedown', 'mouseup', 'click', 'pointerdown', 'pointerup']) removeEventListener(t, block, true);
          removeEventListener('keydown', onKey, true);
          hostEl.remove();
        };
        const block = (e) => {
          stop(e);
          if (e.type !== 'click' || !cur) return;
          const sel = selectorFor(cur);
          const label = labelOf(cur);
          finish();
          if (!sel) return;
          local = local.concat([sel]);
          setHidden(local);
          heonBridge.send('hide:add', host, sel, label);
        };
        const onKey = (e) => {
          if (e.key === 'Escape') { stop(e); finish(); }
          else if (e.key === 'ArrowUp' && cur && ok(cur.parentElement)) { stop(e); trail.push(cur); show(cur.parentElement); }
          else if (e.key === 'ArrowDown' && trail.length) { stop(e); show(trail.pop()); }
        };
        addEventListener('mousemove', onMove, true);
        for (const t of ['mousedown', 'mouseup', 'click', 'pointerdown', 'pointerup']) addEventListener(t, block, true);
        addEventListener('keydown', onKey, true);
      }
      heonBridge.on('hide:pick', () => pick());
      if (cfg.selftest) window.__heonHide = { selectorFor, count: () => local.length, pickActive: () => picking };
      return {
        apply(c) {
          local = (c.hidden || []).slice();
          setHidden(local);
        },
      };
    })(),
  );

  // 10c. LanguageTool : orthographe et grammaire dans les champs de texte. Pastille en bas à droite
  //      du champ (nombre de fautes) ; clic = liste des fautes et suggestions. Jamais dans les mots de
  //      passe, cartes, champs de recherche ou éditeurs de code ; jamais en navigation privée (Héon refuse).
  // =====================================================================
  modules.push(
    (() => {
      let on = false;
      let host = null, root = null, badge = null, panel = null;
      let field = null, matches = [], lastText = '', timer = 0, busy = false;
      const ignored = new Set();
      const SKIP = /pass|card|carte|cvc|cvv|csc|iban|search|recherche|otp|token|captcha|url|e.?mail|courriel/i;
      function eligible(el) {
        if (!el || !el.closest || el.closest('arco-pw, arco-lt')) return false;
        if (el instanceof HTMLTextAreaElement) return !el.readOnly && !el.disabled && !SKIP.test(`${el.name} ${el.id} ${el.autocomplete}`);
        if (el instanceof HTMLInputElement)
          return el.type === 'text' && !el.readOnly && !el.disabled && !SKIP.test(`${el.name} ${el.id} ${el.autocomplete} ${el.placeholder}`);
        if (el.isContentEditable) return !el.closest('.cm-editor, .CodeMirror, .monaco-editor, pre, code');
        return false;
      }
      const editRoot = (el) => { let r = el; while (r.parentElement && r.parentElement.isContentEditable) r = r.parentElement; return r; };
      // texte d'un éditeur riche + correspondance position → nœud texte (un saut de ligne entre deux blocs)
      function richText(r) {
        const map = [];
        let s = '', lastBlock = null;
        const w = document.createTreeWalker(r, NodeFilter.SHOW_TEXT);
        for (let n; (n = w.nextNode()); ) {
          const b = n.parentElement && n.parentElement.closest('p, div, li, h1, h2, h3, h4, blockquote, td');
          if (lastBlock && b !== lastBlock && s && !s.endsWith('\n')) s += '\n';
          lastBlock = b;
          map.push({ n, at: s.length });
          s += n.data;
        }
        return { s, map };
      }
      const textOf = (el) => (el.isContentEditable ? richText(editRoot(el)).s : el.value);

      function ui() {
        if (host && host.isConnected) return;
        host = document.createElement('arco-lt');
        host.style.cssText = 'all:initial;position:fixed;z-index:2147483646;top:0;left:0';
        root = host.attachShadow({ mode: 'closed' });
        root.append(styleTag(`
          .b{position:fixed;min-width:20px;height:20px;padding:0 6px;box-sizing:border-box;border-radius:10px;display:none;align-items:center;justify-content:center;cursor:pointer;
            font:700 11px/1 -apple-system,system-ui,sans-serif;color:#fff;background:#e5484d;box-shadow:0 2px 8px rgba(0,0,0,.25);user-select:none}
          .b.ok{background:#30a46c} .b.busy{background:#8e8e93}
          .p{position:fixed;width:330px;max-height:360px;overflow:auto;padding:6px;border-radius:12px;display:none;box-sizing:border-box;
            background:rgba(250,250,252,.98);color:#111;box-shadow:0 10px 30px rgba(0,0,0,.2),0 0 0 1px rgba(0,0,0,.08);font:13px/1.35 -apple-system,system-ui,sans-serif}
          @media (prefers-color-scheme: dark){.p{background:rgba(38,38,42,.98);color:#f2f2f5}}
          .h{padding:4px 8px 6px;font-size:11px;font-weight:600;opacity:.55}
          .m{padding:8px;border-radius:8px} .m+.m{border-top:1px solid rgba(127,127,140,.18)}
          .c{opacity:.75;word-break:break-word} .c b{color:#e5484d;font-weight:600}
          .r{display:flex;flex-wrap:wrap;gap:5px;margin-top:6px}
          button{all:unset;cursor:pointer;padding:3px 8px;border-radius:6px;background:rgba(48,164,108,.16);color:#1a7f37;font-weight:600}
          @media (prefers-color-scheme: dark){button{color:#5fd47a}}
          button.i{background:rgba(127,127,140,.16);color:inherit;font-weight:500}`));
        badge = mk('div', { class: 'b' });
        panel = mk('div', { class: 'p' });
        root.append(badge, panel);
        for (const t of ['mousedown', 'pointerdown', 'click']) host.addEventListener(t, (e) => e.stopPropagation());
        badge.addEventListener('mousedown', (e) => e.preventDefault());
        panel.addEventListener('mousedown', (e) => e.preventDefault()); // le champ garde le focus
        badge.addEventListener('click', () => (panel.style.display === 'block' ? (panel.style.display = 'none') : openPanel()));
        document.documentElement.appendChild(host);
      }
      function place() {
        if (!field || !badge) return;
        const r = field.getBoundingClientRect();
        if (!r.width || r.bottom < 0 || r.top > innerHeight) { badge.style.display = 'none'; panel.style.display = 'none'; return; }
        badge.style.left = Math.min(innerWidth - 30, r.right - 28) + 'px';
        badge.style.top = Math.max(2, Math.min(innerHeight - 26, r.bottom - 26)) + 'px';
        panel.style.left = Math.max(6, Math.min(innerWidth - 336, r.right - 330)) + 'px';
        panel.style.top = (r.bottom + 370 < innerHeight ? r.bottom + 4 : Math.max(6, r.top - 364)) + 'px';
      }
      const visibleMatches = () => matches.filter((m) => !ignored.has(m.key));
      function render() {
        ui();
        const list = visibleMatches();
        badge.className = 'b' + (busy ? ' busy' : list.length ? '' : ' ok');
        badge.textContent = busy ? '…' : list.length ? String(list.length) : '✓';
        badge.title = list.length ? T('Fautes trouvées par LanguageTool') : 'LanguageTool';
        badge.style.display = field && lastText.trim().length >= 3 ? 'flex' : 'none';
        if (!list.length) panel.style.display = 'none';
        else if (panel.style.display === 'block') openPanel();
        place();
      }
      function openPanel() {
        const list = visibleMatches();
        panel.replaceChildren(mk('div', { class: 'h', text: 'LanguageTool' }));
        for (const m of list.slice(0, 12)) {
          const ctx = lastText.slice(Math.max(0, m.offset - 24), m.offset), bad = lastText.substr(m.offset, m.length), after = lastText.substr(m.offset + m.length, 24);
          const reps = (m.replacements || []).slice(0, 4).map((r) => {
            const b = mk('button', { type: 'button', text: r.value || '∅' });
            b.addEventListener('mousedown', (e) => e.preventDefault());
            b.addEventListener('click', () => apply(m, r.value));
            return b;
          });
          const ig = mk('button', { type: 'button', class: 'i', text: T('Ignorer') });
          ig.addEventListener('mousedown', (e) => e.preventDefault());
          ig.addEventListener('click', () => { ignored.add(m.key); render(); });
          panel.append(mk('div', { class: 'm' }, mk('div', { class: 'c' }, '…' + ctx, mk('b', { text: bad }), after + '…'), mk('div', { text: m.message }), mk('div', { class: 'r' }, reps, ig)));
        }
        panel.style.display = 'block';
        place();
      }
      function apply(m, rep) {
        const el = field;
        if (!el || textOf(el) !== lastText) return check(true);
        if (el.isContentEditable) {
          const { map } = richText(el);
          const seg = [...map].reverse().find((x) => x.at <= m.offset);
          if (!seg || m.offset + m.length > seg.at + seg.n.data.length) return;
          const r = document.createRange();
          r.setStart(seg.n, m.offset - seg.at);
          r.setEnd(seg.n, m.offset - seg.at + m.length);
          const sel = getSelection();
          sel.removeAllRanges();
          sel.addRange(r);
          if (!document.execCommand('insertText', false, rep)) { r.deleteContents(); r.insertNode(document.createTextNode(rep)); }
        } else {
          el.focus();
          el.setSelectionRange(m.offset, m.offset + m.length);
          if (!document.execCommand('insertText', false, rep)) {
            el.value = el.value.slice(0, m.offset) + rep + el.value.slice(m.offset + m.length);
            el.dispatchEvent(new Event('input', { bubbles: true }));
          }
        }
        // décale les autres fautes sans attendre la nouvelle vérification
        const d = rep.length - m.length;
        matches = matches.filter((x) => x !== m).map((x) => (x.offset > m.offset ? Object.assign({}, x, { offset: x.offset + d }) : x));
        lastText = textOf(el);
        render();
        clearTimeout(timer);
        timer = setTimeout(() => check(true), 2500);
      }
      let lastSent = 0;
      async function check(force) {
        const el = field;
        if (!on || !el) return;
        const text = textOf(el);
        if (text.length > 15000) return;
        if (!force && text === lastText) return;
        if (text.trim().split(/\s+/).length < 2) { lastText = text; matches = []; return render(); }
        // l'API gratuite accepte 20 requêtes par minute : au plus une toutes les 3 s
        const wait = 3000 - (Date.now() - lastSent);
        if (wait > 0) { clearTimeout(timer); timer = setTimeout(() => check(force), wait); return; }
        lastSent = Date.now();
        busy = true; lastText = text; render();
        const fr = /^fr/.test(document.documentElement.lang || '') || LANG === 'fr';
        const body = 'text=' + encodeURIComponent(text) + '&language=auto' + (fr ? '&preferredVariants=fr-FR' : '');
        const r = await net('https://api.languagetool.org/v2/check', { method: 'POST', body });
        busy = false;
        if (el !== field || textOf(el) !== text) return render();
        try {
          matches = r && r.status === 200 ? JSON.parse(r.body).matches.map((m) => Object.assign(m, { key: m.rule.id + ':' + text.substr(m.offset, m.length) })) : [];
        } catch (_) { matches = []; }
        render();
      }
      const onInput = (e) => {
        const el = e.composedPath()[0];
        if (!eligible(el)) return;
        const f = el.isContentEditable ? editRoot(el) : el;
        if (f !== field) { field = f; matches = []; lastText = ''; }
        clearTimeout(timer);
        timer = setTimeout(() => check(false), 1500);
      };
      const onFocus = (e) => {
        const el = e.composedPath()[0];
        if (el && el.closest && el.closest('arco-lt')) return;
        if (!eligible(el)) { if (panel) panel.style.display = 'none'; if (badge) badge.style.display = 'none'; return; }
        const f = el.isContentEditable ? editRoot(el) : el;
        if (f !== field) { field = f; matches = []; lastText = ''; }
        if (textOf(field).trim().length >= 3) { clearTimeout(timer); timer = setTimeout(() => check(false), 600); }
        render();
      };
      if ((window.__HEON || {}).selftest) window.__heonLT = { count: () => (busy ? -1 : visibleMatches().length) };
      const onBlur = () => setTimeout(() => {
        const a = document.activeElement;
        if (a === host || (a && eligible(a))) return;
        if (badge) badge.style.display = 'none';
        if (panel) panel.style.display = 'none';
      }, 200);
      const onMove = () => place();
      return {
        apply(c) {
          const want = !!c.languageTool;
          if (want === on) return;
          on = want;
          const m = on ? 'addEventListener' : 'removeEventListener';
          document[m]('input', onInput, true);
          document[m]('focusin', onFocus, true);
          document[m]('focusout', onBlur, true);
          window[m]('scroll', onMove, { capture: true, passive: true });
          window[m]('resize', onMove);
          if (!on && host) { host.remove(); host = null; field = null; }
        },
      };
    })()
  );

  // =====================================================================
  // 10b. Google Drive : aperçu des .mov. Drive ne sait pas lire beaucoup de .mov (HEVC d'iPhone,
  //      ProRes, ou « traitement en cours » après l'envoi) ; WebKit, lui, les lit nativement.
  //      On pose donc un vrai lecteur <video> sur le fichier d'origine (drive.usercontent, avec les
  //      cookies de la session Drive) par-dessus l'aperçu de Drive.
  //      - page /file/d/ID/view (ou /preview dans une iframe) : nom tiré du titre de la page ;
  //      - aperçu ouvert depuis la liste de Drive : nom lu dans l'en-tête de l'aperçu, identifiant
  //        retrouvé sur la ligne du fichier (attribut data-id).
  // =====================================================================
  if (host === 'drive.google.com')
    modules.push(
      (() => {
        const VIDEO = /\.(mov|qt)$/i;
        const ID = /^[\w-]{20,}$/;
        const CSS = `
          .heon-dmov { position: fixed; z-index: 2147483646; display: flex; align-items: center; justify-content: center;
            background: #000; overflow: hidden; }
          .heon-dmov video { width: 100%; height: 100%; object-fit: contain; background: #000; outline: none; }
          .heon-dmov-bar { position: absolute; top: 10px; right: 10px; display: flex; gap: 6px; opacity: 0; transition: opacity .2s; }
          .heon-dmov:hover .heon-dmov-bar, .heon-dmov.err .heon-dmov-bar { opacity: 1; }
          .heon-dmov-bar a, .heon-dmov-bar button { font: 500 12px/1 -apple-system, system-ui, sans-serif; color: #fff; cursor: pointer;
            background: rgba(30,30,34,.9); border: 1px solid rgba(255,255,255,.14);
            border-radius: 999px; padding: 7px 11px; text-decoration: none; }
          .heon-dmov-bar a:hover, .heon-dmov-bar button:hover { background: rgba(60,60,68,.9); }
          .heon-dmov-msg { position: absolute; color: #ddd; font: 500 14px/1.4 -apple-system, system-ui, sans-serif; text-align: center; padding: 20px; }
        `;
        let on = false;
        let shown = null; // { id, name, layer, video, header }
        let lastItem = null; // dernière ligne de fichier cliquée dans la liste
        const dismissed = new Set();
        const viewMatch = /^\/(?:u\/\d+\/)?file\/d\/([\w-]{20,})\/(view|preview)/.exec(location.pathname);

        const authuser = () => {
          const m = /\/u\/(\d+)\//.exec(location.pathname);
          return m ? m[1] : new URLSearchParams(location.search).get('authuser');
        };
        const srcFor = (id) => {
          const u = authuser();
          return `https://drive.usercontent.google.com/download?id=${encodeURIComponent(id)}&export=download&confirm=t` +
            (u ? `&authuser=${encodeURIComponent(u)}` : '');
        };
        const visible = (el) => !!el && el.isConnected && (el.checkVisibility ? el.checkVisibility() : el.getClientRects().length > 0);

        function hide() {
          if (!shown) return;
          try { shown.video.pause(); shown.video.removeAttribute('src'); shown.video.load(); } catch (_) {}
          shown.layer.remove();
          shown = null;
        }
        function place(box) {
          const s = shown.layer.style;
          s.top = box.top + 'px'; s.left = box.left + 'px'; s.right = box.right + 'px'; s.bottom = box.bottom + 'px';
          s.borderRadius = box.top || box.left ? '12px' : '0';
        }
        function show(id, name, box, header) {
          if (shown && shown.id === id) return place(box);
          hide();
          if (dismissed.has(id)) return;
          setCSS('drive-mov', true, CSS);
          const video = mk('video', { controls: '', autoplay: '', playsinline: '', preload: 'auto', title: name });
          const msg = mk('div', { class: 'heon-dmov-msg', text: T('Chargement…') });
          const dl = mk('a', { href: srcFor(id), text: T('Télécharger') });
          const close = mk('button', { type: 'button', text: T('Lecteur de Drive') });
          const layer = mk('div', { class: 'heon-dmov' }, msg, video, mk('div', { class: 'heon-dmov-bar' }, dl, close));
          close.addEventListener('click', (e) => { e.stopPropagation(); dismissed.add(id); hide(); });
          video.addEventListener('loadeddata', () => msg.remove(), { once: true });
          video.addEventListener('error', () => {
            if (!video.getAttribute('src')) return; // hide() vide la source
            layer.classList.add('err');
            video.style.display = 'none';
            msg.textContent = T('Impossible de lire cette vidéo ici. Elle peut être téléchargée.');
            if (!msg.isConnected) layer.prepend(msg);
          });
          // les clics et la molette ne doivent pas arriver à Drive (qui fermerait l'aperçu)
          for (const t of ['click', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'dblclick', 'wheel'])
            layer.addEventListener(t, (e) => e.stopPropagation());
          video.src = srcFor(id);
          (document.body || document.documentElement).appendChild(layer);
          shown = { id, name, layer, video, header };
          place(box);
        }

        // touches du lecteur (avant les raccourcis de Drive : ce script est enregistré en premier)
        window.addEventListener('keydown', (e) => {
          if (!shown || e.metaKey || e.ctrlKey || e.altKey || typing(e)) return;
          const v = shown.video;
          const k = e.key;
          if (k === ' ' || k === 'k') v.paused ? v.play().catch(() => {}) : v.pause();
          else if (k === 'ArrowLeft' || k === 'j') v.currentTime = Math.max(0, v.currentTime - (k === 'j' ? 10 : 5));
          else if (k === 'ArrowRight' || k === 'l') v.currentTime = Math.min(v.duration || 1e9, v.currentTime + (k === 'l' ? 10 : 5));
          else if (k === 'f') document.fullscreenElement ? document.exitFullscreen() : v.webkitEnterFullscreen ? v.webkitEnterFullscreen() : v.requestFullscreen();
          else if (k === 'm') v.muted = !v.muted;
          else return;
          e.preventDefault();
          e.stopImmediatePropagation();
        }, true);

        // --- page d'un fichier : /file/d/ID/view (onglet) ou /preview (iframe intégrée) ---
        function checkView() {
          if (!on || !viewMatch || !document.body) return;
          const name = (document.title || '').replace(/\s+-\s+Google Drive\s*$/i, '').trim();
          if (!VIDEO.test(name)) return;
          show(viewMatch[1], name, isTop ? { top: 64, left: 16, right: 16, bottom: 16 } : { top: 0, left: 0, right: 0, bottom: 0 });
        }

        // --- aperçu ouvert depuis la liste de Drive ---
        function findHeader() {
          // un texte « xxx.mov » tout en haut de la fenêtre, hors des lignes de la liste
          const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
            acceptNode: (n) => (VIDEO.test(n.data.trim()) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP),
          });
          for (let n; (n = w.nextNode()); ) {
            const el = n.parentElement;
            if (!el || el.closest('[data-id], .heon-dmov') || !visible(el)) continue;
            const r = el.getBoundingClientRect();
            if (r.top >= 0 && r.top < 110 && r.height < 60) return { el, name: n.data.trim(), rect: r };
          }
          return null;
        }
        function resolveId(name) {
          if (lastItem && lastItem.el.isConnected && (lastItem.el.textContent || '').includes(name)) return lastItem.id;
          for (const it of document.querySelectorAll('[data-id]')) {
            const id = it.getAttribute('data-id');
            if (!ID.test(id)) continue;
            if ((it.getAttribute('aria-label') || '').includes(name) || (it.textContent || '').includes(name)) return id;
          }
          return null;
        }
        function scan() {
          if (!on || !document.body) return;
          const h = findHeader();
          if (!h) return;
          if (shown && shown.header === h.el && shown.name === h.name) return;
          const id = resolveId(h.name);
          if (id) show(id, h.name, { top: Math.max(56, Math.round(h.rect.bottom) + 12), left: 72, right: 72, bottom: 24 }, h.el);
        }
        let timers = [];
        const scanSoon = () => {
          timers.forEach(clearTimeout);
          timers = [150, 500, 1200, 2500, 4500].map((ms) => setTimeout(scan, ms));
        };
        if (isTop && !viewMatch) {
          const note = (e) => {
            if (!on || (e.target.closest && e.target.closest('.heon-dmov'))) return;
            const it = e.target.closest && e.target.closest('[data-id]');
            const id = it && it.getAttribute('data-id');
            if (id && ID.test(id)) lastItem = { id, el: it };
            scanSoon();
          };
          for (const t of ['pointerdown', 'dblclick', 'keydown']) window.addEventListener(t, note, true);
          // aperçu fermé (Échap, croix…) ou fichier suivant : on retire le lecteur et on regarde à nouveau
          setInterval(() => {
            if (shown && !(visible(shown.header) && (shown.header.textContent || '').trim() === shown.name)) {
              hide();
              scanSoon();
            }
          }, 400);
        }

        return {
          apply(c) {
            const want = !!c.driveMov;
            if (want === on) return;
            on = want;
            if (!on) return hide();
            if (viewMatch) {
              onReady(checkView);
              // le titre peut arriver après le chargement
              [800, 2000, 4000].forEach((ms) => setTimeout(checkView, ms));
            } else scanSoon();
          },
        };
      })()
    );

  // =====================================================================
  // 11. Mode sombre des sites : la page est inversée (couleurs), les images et vidéos remises
  //     à l'endroit. Un site déjà sombre n'est pas touché. Seulement dans la page principale
  //     (une iframe suit l'inversion de sa page).
  // =====================================================================
  if (isTop)
    modules.push(
      (() => {
        const CSS =
          'html{filter:invert(1) hue-rotate(180deg) contrast(.92)!important;background:#fff!important}' +
          'img,video,picture,canvas,embed,object,svg image,[style*="background-image"]{filter:invert(1) hue-rotate(180deg)!important}';
        let want = false;
        let native = null; // le site est-il déjà sombre ?
        const lum = (c) => {
          const m = /rgba?\(([\d.]+),\s*([\d.]+),\s*([\d.]+)(?:,\s*([\d.]+))?/.exec(c || '');
          if (!m || (m[4] !== undefined && +m[4] < 0.1)) return null;
          // clarté perçue (TSL) : un rouge vif reste « clair », un bleu nuit est « sombre »
          const v = [+m[1], +m[2], +m[3]];
          return (Math.max(...v) + Math.min(...v)) / 2 / 255;
        };
        const nativelyDark = () => {
          for (const el of [document.body, document.documentElement]) {
            if (!el) continue;
            const l = lum(getComputedStyle(el).backgroundColor);
            if (l != null) return l < 0.3;
          }
          return false;
        };
        const sync = () => setCSS('dark', want && native !== true, CSS);
        return {
          apply(c) {
            want = !!c.dark;
            sync(); // dès le début du chargement : pas d'éclair blanc
            if (want && native === null)
              onReady(() => {
                native = nativelyDark();
                sync();
              });
          },
        };
      })()
    );

  // =====================================================================
  // 12. Lecteur de la barre latérale : on garde les commandes que le site déclare pour son lecteur
  //     (Media Session : lecture, pause, morceau suivant…) pour pouvoir les déclencher depuis
  //     Héon, comme les touches multimédia du clavier. Rien d'autre n'est exposé.
  // =====================================================================
  pageFrame.executeJavaScript(
    `(() => { try {
      const MS = window.MediaSession && MediaSession.prototype;
      if (!MS || MS.__heon) return;
      const orig = MS.setActionHandler;
      const map = {};
      Object.defineProperty(window, '__heonMS', { value: map });
      Object.defineProperty(MS, '__heon', { value: true });
      MS.setActionHandler = function (action, handler) {
        map[action] = typeof handler === 'function' ? handler : null;
        return orig.call(this, action, handler);
      };
    } catch (_) {} })()`
  );


  // =====================================================================
  // 13. Menu contextuel : Héon a besoin de savoir quel lien est sous la souris (Peek, nouvel onglet…)
  //     Pré-chargement : le Ctrl+Tab et la sidebar n'en ont pas besoin. Frame : Héon s'en sert pour
  //     envoyer les mises à jour à chaque iframe.
  // =====================================================================
  window.addEventListener('contextmenu', (e) => {
    const a = e.composedPath().find((n) => n instanceof HTMLAnchorElement);
    const img = e.composedPath().find((n) => n instanceof HTMLImageElement);
    heonBridge.send('ctx', { link: a && /^https?:/i.test(a.href) ? a.href : '', text: a ? (a.textContent || '').trim().slice(0, 200) : '', image: img ? img.currentSrc || img.src : '', selection: String(getSelection() || '').slice(0, 500) });
  }, true);
  heonBridge.send('frame', isTop);

  // =====================================================================
  // 14. Expliquer / traduire la sélection : un petit bouton près du texte sélectionné, puis une bulle
  //     dont la réponse (IA réglée dans Héon) s'écrit au fil de l'eau. Jamais dans un champ de saisie.
  // =====================================================================
  modules.push(
    (() => {
      let on = false, host = null, root = null, pill = null, bubble = null, body = null, tabs = null, cur = null, timer = 0;
      const css = `
        :host { all: initial; }
        .pill { position: fixed; z-index: 2147483646; display: flex; gap: 2px; padding: 3px; border-radius: 10px;
          background: rgba(28,24,38,.94); box-shadow: 0 6px 22px rgba(0,0,0,.28); font: 12px -apple-system, sans-serif; opacity: 0;
          transform: translateY(4px); transition: opacity .12s, transform .12s; }
        .pill.show { opacity: 1; transform: none; }
        .pill button, .tabs button { border: 0; background: transparent; color: #ece9f4; font: inherit; padding: 5px 9px; border-radius: 7px; cursor: pointer; }
        .pill button:hover, .tabs button:hover { background: rgba(255,255,255,.12); }
        .bubble { position: fixed; z-index: 2147483647; width: 360px; max-width: calc(100vw - 24px); border-radius: 14px;
          background: #faf9fd; color: #1a1625; box-shadow: 0 14px 44px rgba(20,10,50,.28); border: 1px solid #e7e3f0;
          font: 13.5px/1.55 -apple-system, sans-serif; overflow: hidden; }
        @media (prefers-color-scheme: dark) { .bubble { background: #1e1b26; color: #ece9f4; border-color: #2b2836; } }
        .tabs { display: flex; align-items: center; gap: 2px; padding: 6px 6px 0; }
        .tabs button { color: inherit; opacity: .6; font-size: 12px; }
        .tabs button.on { opacity: 1; background: rgba(139,124,246,.16); }
        .tabs .x { margin-left: auto; opacity: .5; }
        .body { padding: 8px 14px 12px; white-space: pre-wrap; max-height: 300px; overflow: auto; }
        .body.wait::after { content: "✦"; color: #8b7cf6; animation: b 1s infinite; }
        @keyframes b { 50% { opacity: .2; } }
        .foot { display: flex; justify-content: space-between; padding: 0 14px 10px; font-size: 11px; opacity: .55; }
        .foot button { border: 0; background: none; color: inherit; font: inherit; cursor: pointer; padding: 0; }
        .err { color: #d9534f; }`;
      const ensure = () => {
        if (host && host.isConnected) return;
        host = mk('heon-explain'); root = host.attachShadow({ mode: 'closed' });
        root.appendChild(mk('style', { text: css }));
        (document.body || document.documentElement).appendChild(host);
      };
      const hideAll = () => { if (pill) pill.remove(); pill = null; if (bubble) bubble.remove(); bubble = null; cur = null; };
      const selInfo = () => {
        const sel = getSelection(); if (!sel || sel.isCollapsed || !sel.rangeCount) return null;
        const text = String(sel).trim(); if (text.length < 2 || text.length > 1500) return null;
        const a = sel.anchorNode && (sel.anchorNode.nodeType === 1 ? sel.anchorNode : sel.anchorNode.parentElement);
        if (a && (a.closest('input, textarea, [contenteditable=""], [contenteditable="true"]') || a.closest('heon-explain'))) return null;
        const r = sel.getRangeAt(0).getBoundingClientRect(); if (!r.width && !r.height) return null;
        const block = a && a.closest('p, li, td, blockquote, article, section, div');
        return { text, rect: r, context: block ? (block.innerText || '').slice(0, 1200) : '' };
      };
      function showPill(info) {
        ensure(); if (pill) pill.remove();
        pill = mk('div', { class: 'pill' });
        const b1 = mk('button', { text: '✦ ' + T('Expliquer') }), b2 = mk('button', { text: T('Traduire') });
        b1.onmousedown = b2.onmousedown = (e) => { e.preventDefault(); e.stopPropagation(); };
        b1.onclick = () => ask(info, 'explain'); b2.onclick = () => ask(info, 'translate');
        pill.append(b1, b2); root.appendChild(pill);
        const top = info.rect.top > 48 ? info.rect.top - 40 : info.rect.bottom + 8;
        pill.style.left = Math.max(8, Math.min(innerWidth - 200, info.rect.left + info.rect.width / 2 - 80)) + 'px';
        pill.style.top = top + 'px';
        requestAnimationFrame(() => pill && pill.classList.add('show'));
      }
      async function ask(info, mode) {
        if (pill) { pill.remove(); pill = null; }
        ensure();
        if (!bubble) {
          bubble = mk('div', { class: 'bubble' });
          tabs = mk('div', { class: 'tabs' });
          const te = mk('button', { text: '✦ ' + T('Expliquer') }), tt = mk('button', { text: T('Traduire') }), x = mk('button', { class: 'x', text: '✕' });
          te.onclick = () => ask(info, 'explain'); tt.onclick = () => ask(info, 'translate'); x.onclick = hideAll;
          tabs.append(te, tt, x);
          body = mk('div', { class: 'body' });
          const foot = mk('div', { class: 'foot' }), copy = mk('button', { text: T('Copier') });
          copy.onclick = () => navigator.clipboard.writeText(body.textContent || '');
          foot.append(mk('span', { text: T('IA de Héon') }), copy);
          bubble.append(tabs, body, foot); root.appendChild(bubble);
          const r = info.rect, below = innerHeight - r.bottom > 220;
          bubble.style.left = Math.max(12, Math.min(innerWidth - 372, r.left)) + 'px';
          bubble.style.top = (below ? r.bottom + 10 : Math.max(12, r.top - 250)) + 'px';
        }
        [...tabs.children].forEach((b, i) => b.classList.toggle('on', i === (mode === 'explain' ? 0 : 1)));
        const id = Math.random().toString(36).slice(2);
        cur = id; body.textContent = ''; body.className = 'body wait';
        const ok = await heonBridge.invoke('ai:explain', { id, mode, text: info.text, context: info.context, title: document.title }).catch(() => false);
        if (!ok && cur === id) { body.className = 'body err'; body.textContent = T('Active une IA dans Réglages › IA.'); }
      }
      Object.defineProperty(window, '__heonExplain', { value: (id, delta, done, err) => {
        if ((window.__HEON || {}).selftest && typeof window.__heonExplainTap === 'function') window.__heonExplainTap(id, delta, done, err);
        if (id !== cur || !body) return;
        if (err) { body.className = 'body err'; body.textContent = err; return; }
        body.textContent += delta.replace(/\*\*/g, '');
        if (done) body.className = 'body';
      } });
      const onUp = (e) => {
        if (!on || e.button !== 0 || typing(e)) return;
        if (host && e.composedPath().includes(host)) return;
        clearTimeout(timer);
        timer = setTimeout(() => { const i = selInfo(); if (i && !bubble) showPill(i); }, 220);
      };
      const onDown = (e) => { if (host && e.composedPath().includes(host)) return; hideAll(); };
      const onKey = (e) => { if (e.key === 'Escape' && (pill || bubble)) hideAll(); };
      const onScroll = () => { if (pill) { pill.remove(); pill = null; } };
      return {
        apply(c) {
          const want = !!c.explain && !!c.ai && window === window.top;
          if (want === on) return;
          on = want;
          const m = on ? 'addEventListener' : 'removeEventListener';
          document[m]('mouseup', onUp, true); document[m]('mousedown', onDown, true);
          window[m]('keydown', onKey, true); window[m]('scroll', onScroll, { capture: true, passive: true });
          if (!on) hideAll();
        },
      };
    })()
  );

  // =====================================================================
  // 15. Image dans l'image pour toutes les vidéos : un bouton au survol (coin en haut à droite),
  //     même quand le site l'a désactivée (attribut disablepictureinpicture retiré).
  // =====================================================================
  modules.push(
    (() => {
      let on = false, host = null, btn = null, target = null, hideT = 0;
      const css = `:host { all: initial; }
        button { position: fixed; z-index: 2147483646; display: flex; align-items: center; gap: 6px; border: 0; border-radius: 9px;
          padding: 6px 10px; background: rgba(20,16,30,.9); color: #fff; font: 12px -apple-system, sans-serif; cursor: pointer;
          opacity: 0; transition: opacity .15s; pointer-events: none; will-change: opacity; }
        button.show { opacity: 1; pointer-events: auto; } button:hover { background: rgba(139,124,246,.92); }
        svg { width: 15px; height: 15px; }`;
      const ensure = () => {
        const parent = document.fullscreenElement && !(document.fullscreenElement instanceof HTMLVideoElement) ? document.fullscreenElement : document.documentElement;
        if (host && host.isConnected && host.parentNode === parent) return;
        if (!host) {
          host = mk('heon-pip'); const root = host.attachShadow({ mode: 'closed' });
          root.appendChild(mk('style', { text: css }));
          btn = mk('button', { title: T('Image dans l’image') });
          const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg'); svg.setAttribute('viewBox', '0 0 24 24'); svg.setAttribute('fill', 'none');
          svg.setAttribute('stroke', 'currentColor'); svg.setAttribute('stroke-width', '2');
          const r1 = document.createElementNS('http://www.w3.org/2000/svg', 'rect'); [['x', 2], ['y', 4], ['width', 20], ['height', 16], ['rx', 3]].forEach(([k, v]) => r1.setAttribute(k, v));
          const r2 = document.createElementNS('http://www.w3.org/2000/svg', 'rect'); [['x', 12], ['y', 11], ['width', 8], ['height', 7], ['rx', 1.5]].forEach(([k, v]) => r2.setAttribute(k, v));
          r2.setAttribute('fill', 'currentColor'); svg.append(r1, r2);
          btn.append(svg, mk('span', { text: T('Image dans l’image') }));
          btn.onmousedown = (e) => { e.preventDefault(); e.stopPropagation(); };
          btn.onclick = (e) => { e.preventDefault(); e.stopPropagation(); toggle(target); };
          root.appendChild(btn);
        }
        parent.appendChild(host);
      };
      function toggle(v) {
        if (!v) return;
        try { v.disablePictureInPicture = false; v.removeAttribute('disablepictureinpicture'); } catch (_) {}
        if (v.webkitSupportsPresentationMode && v.webkitSupportsPresentationMode('picture-in-picture')) {
          v.webkitSetPresentationMode(v.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture');
        } else if (document.pictureInPictureElement) document.exitPictureInPicture();
        else if (v.requestPictureInPicture) v.requestPictureInPicture().catch(() => {});
      }
      const videoAt = (x, y) => {
        for (const v of document.querySelectorAll('video')) {
          const r = v.getBoundingClientRect();
          if (r.width >= 240 && r.height >= 135 && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom && v.readyState > 0) return v;
        }
        return null;
      };
      const onMove = (e) => {
        if (host && e.composedPath && e.composedPath().includes(host)) { clearTimeout(hideT); return; }
        const v = videoAt(e.clientX, e.clientY);
        if (!v) { if (btn) btn.classList.remove('show'); return; }
        target = v; ensure();
        const r = v.getBoundingClientRect();
        btn.style.left = Math.max(4, r.right - 168) + 'px'; btn.style.top = Math.max(4, r.top + 12) + 'px';
        btn.classList.add('show');
        clearTimeout(hideT); hideT = setTimeout(() => btn && btn.classList.remove('show'), 2200);
      };
      return {
        apply(c) {
          const want = !!c.pipButton;
          if (want === on) return;
          on = want;
          window[on ? 'addEventListener' : 'removeEventListener']('mousemove', onMove, { capture: true, passive: true });
          if (!on && host) host.remove();
        },
        _test: { toggle, videoAt },
      };
    })()
  );

  // =====================================================================
  // 16. Aperçu d'un lien : ⇧ appuyé sur un lien (sans cliquer) → une carte avec le résumé de la page,
  //     écrit par l'IA réglée dans Héon, sans ouvrir la page. ⇧+clic garde son rôle (Peek).
  // =====================================================================
  modules.push(
    (() => {
      let on = false, hovered = null, timer = 0, host = null, root = null, card = null, body = null, cur = null, cardFor = '', leaveT = 0;
      const css = `
        :host { all: initial; }
        .card { position: fixed; z-index: 2147483647; width: 340px; max-width: calc(100vw - 24px); border-radius: 14px;
          background: #faf9fd; color: #1a1625; border: 1px solid #e7e3f0; box-shadow: 0 14px 44px rgba(20,10,50,.26);
          font: 13px/1.5 -apple-system, sans-serif; overflow: hidden; opacity: 0; transform: translateY(4px); transition: opacity .14s, transform .14s; }
        .card.show { opacity: 1; transform: none; }
        @media (prefers-color-scheme: dark) { .card { background: #1e1b26; color: #ece9f4; border-color: #2b2836; } }
        .head { display: flex; align-items: center; gap: 8px; padding: 10px 14px 4px; font-size: 11.5px; opacity: .65; }
        .head img { width: 14px; height: 14px; border-radius: 3px; }
        .head span { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .body { padding: 2px 14px 12px; white-space: pre-wrap; max-height: 260px; overflow: auto; }
        .body.wait::after { content: "✦ " attr(data-wait); color: #8b7cf6; animation: b 1s infinite; }
        @keyframes b { 50% { opacity: .3; } }
        .err { color: #d9534f; }`;
      const linkOf = (path) => {
        const a = path.find((n) => n instanceof HTMLAnchorElement || (n instanceof Element && n.localName === 'area'));
        if (!a || !/^https?:/i.test(a.href || '')) return null;
        if (a.href.split('#')[0] === location.href.split('#')[0]) return null;
        return a;
      };
      const ensure = () => {
        if (host && host.isConnected) return;
        host = mk('heon-linkpreview'); root = host.attachShadow({ mode: 'closed' });
        root.appendChild(mk('style', { text: css }));
        (document.body || document.documentElement).appendChild(host);
        host.addEventListener('mouseenter', () => clearTimeout(leaveT));
        host.addEventListener('mouseleave', () => scheduleHide());
      };
      const hide = () => { clearTimeout(timer); if (card) card.remove(); card = null; cur = null; cardFor = ''; };
      const scheduleHide = () => { clearTimeout(leaveT); leaveT = setTimeout(hide, 350); };
      async function show(a) {
        if (cardFor === a.href) return;
        hide(); ensure();
        cardFor = a.href;
        let u; try { u = new URL(a.href); } catch (_) { return; }
        card = mk('div', { class: 'card' });
        const head = mk('div', { class: 'head' }, mk('span', { text: '✦ ' + u.hostname.replace(/^www\./, '') }));
        body = mk('div', { class: 'body wait', 'data-wait': T('Lecture de la page…') });
        card.append(head, body); root.appendChild(card);
        const r = a.getBoundingClientRect(), below = innerHeight - r.bottom > 200;
        card.style.left = Math.max(12, Math.min(innerWidth - 352, r.left)) + 'px';
        card.style.top = (below ? r.bottom + 8 : Math.max(12, r.top - 220)) + 'px';
        requestAnimationFrame(() => card && card.classList.add('show'));
        const id = Math.random().toString(36).slice(2);
        cur = id;
        const ok = await heonBridge.invoke('ai:link-summary', { id, href: a.href }).catch(() => false);
        if (!ok && cur === id && body) { body.className = 'body err'; body.textContent = T('Active une IA dans Réglages › IA.'); }
      }
      Object.defineProperty(window, '__heonLinkSum', { value: (id, delta, done, err) => {
        if (id !== cur || !body) return;
        if (err) { body.className = 'body err'; body.textContent = err; return; }
        if (delta) { body.classList.remove('wait'); body.textContent += delta.replace(/\*\*/g, ''); }
        if (done) body.className = 'body';
      } });
      const arm = () => { clearTimeout(timer); if (hovered) { const a = hovered; timer = setTimeout(() => { if (hovered === a) show(a); }, 380); } };
      const onOver = (e) => {
        const a = linkOf(e.composedPath());
        if (a !== hovered) { hovered = a; if (!a && card && !(host && e.composedPath().includes(host))) scheduleHide(); else clearTimeout(leaveT); }
        if (a && e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey) arm();
      };
      const onKey = (e) => {
        if (e.key === 'Escape' && card) { hide(); return; }
        if (e.key !== 'Shift' || e.repeat || e.metaKey || e.ctrlKey || e.altKey || typing(e)) return;
        arm();
      };
      const onKeyUp = (e) => { if (e.key === 'Shift') clearTimeout(timer); };
      const onDown = (e) => { if (card && !(host && e.composedPath().includes(host))) hide(); };
      const onScroll = (e) => { if (card && !(host && e.composedPath && e.composedPath().includes(host))) hide(); };
      return {
        apply(c) {
          const want = !!c.linkPreview && !!c.ai && window === window.top;
          if (want === on) return;
          on = want;
          const m = on ? 'addEventListener' : 'removeEventListener';
          document[m]('mouseover', onOver, { capture: true, passive: true });
          window[m]('keydown', onKey, true); window[m]('keyup', onKeyUp, true);
          document[m]('mousedown', onDown, true); window[m]('scroll', onScroll, { capture: true, passive: true });
          if (!on) hide();
        },
        _test: { show: (a) => show(a) },
      };
    })()
  );

  // =====================================================================
  // 17. Traduction de la page par l'IA réglée dans Héon (⌥⌘T) : seuls les textes sont remplacés,
  //     la mise en page reste. L'écran visible d'abord, puis le reste, puis ce qui apparaît ensuite.
  //     « Original » remet chaque texte tel qu'il était.
  // =====================================================================
  if (window === window.top)
    modules.push(
      (() => {
        const SKIP = 'script,style,noscript,code,pre,kbd,samp,var,textarea,input,select,option,svg,math,template,[contenteditable=""],[contenteditable="true"],[translate="no"],.notranslate';
        const orig = new Map();   // nœud texte → texte d'origine
        let done = new WeakSet();
        let state = 'off', gen = 0, total = 0, finished = 0, obs = null, newT = 0, queued = [];
        let host = null, root = null, pill = null, label = null, btn = null;
        const css = `
          :host { all: initial; }
          .pill { position: fixed; right: 16px; bottom: 16px; z-index: 2147483647; display: flex; gap: 10px; align-items: center;
            padding: 7px 8px 7px 13px; border-radius: 999px; background: #faf9fd; color: #1a1625; border: 1px solid #e7e3f0;
            box-shadow: 0 8px 28px rgba(20,10,50,.2); font: 500 12.5px/1.2 -apple-system, sans-serif; }
          @media (prefers-color-scheme: dark) { .pill { background: #1e1b26; color: #ece9f4; border-color: #2b2836; } }
          button { all: unset; cursor: pointer; padding: 5px 10px; border-radius: 999px; background: rgba(139,124,246,.16); color: #6d5ce8; font-weight: 600; }
          @media (prefers-color-scheme: dark) { button { color: #b3a8ff; } }
          .x { background: transparent; opacity: .55; padding: 5px 7px; }`;
        const target = () => (LANG === 'en' ? 'en' : 'fr');
        const usable = (n) => {
          const t = n.nodeValue;
          if (!t || t.trim().length < 2 || !/\p{L}/u.test(t) || done.has(n)) return false;
          const p = n.parentElement;
          return !!p && !p.closest(SKIP) && !p.closest('heon-translate');
        };
        const collect = (rootEl) => {
          const out = [];
          if (!rootEl) return out;
          if (rootEl.nodeType === 3) { if (usable(rootEl)) out.push(rootEl); return out; }
          const w = document.createTreeWalker(rootEl, NodeFilter.SHOW_TEXT);
          for (let n = w.nextNode(); n; n = w.nextNode()) if (usable(n)) out.push(n);
          return out;
        };
        const onScreen = (n) => {
          const r = n.parentElement.getBoundingClientRect();
          return r.bottom > -200 && r.top < innerHeight + 400 && r.width > 0;
        };
        function ui() {
          if (state === 'off') { if (host) host.remove(); host = null; return; }
          if (!host || !host.isConnected) {
            host = mk('heon-translate'); root = host.attachShadow({ mode: 'closed' });
            label = mk('span');
            btn = mk('button', { type: 'button' });
            const x = mk('button', { type: 'button', class: 'x', text: '✕', title: T('Fermer') });
            btn.addEventListener('click', () => (state === 'off' ? start() : restore()));
            x.addEventListener('click', () => { if (host) host.remove(); });
            pill = mk('div', { class: 'pill' }, label, btn, x);
            root.append(mk('style', { text: css }), pill);
            (document.body || document.documentElement).appendChild(host);
          }
          const pct = total ? Math.min(99, Math.round((finished / total) * 100)) : 0;
          label.textContent = state === 'running' ? '✦ ' + T('Traduction…') + (total ? ' ' + pct + ' %' : '') : '✦ ' + T('Traduit par l’IA');
          btn.textContent = T('Original');
        }
        async function send(nodes, g) {
          const texts = nodes.map((n) => n.nodeValue.trim());
          let res = null;
          try { res = await heonBridge.invoke('ai:translate', { texts, to: target() }); } catch (_) { res = null; }
          if (g !== gen) return false;
          if (!Array.isArray(res)) return false;
          nodes.forEach((n, i) => {
            const tr = res[i];
            if (typeof tr !== 'string' || !tr.trim() || !n.isConnected) return;
            const old = n.nodeValue, lead = old.match(/^\s*/)[0], trail = old.match(/\s*$/)[0];
            if (!orig.has(n)) orig.set(n, old);
            done.add(n);
            n.nodeValue = lead + tr.trim() + trail;
          });
          finished += nodes.length;
          ui();
          return true;
        }
        const batches = (nodes) => {
          const out = [];
          let cur = [], size = 0;
          for (const n of nodes) {
            const l = n.nodeValue.length;
            if (cur.length && (cur.length >= 40 || size + l > 2400)) { out.push(cur); cur = []; size = 0; }
            cur.push(n); size += l;
          }
          if (cur.length) out.push(cur);
          return out;
        };
        async function run(nodes) {
          const g = gen;
          nodes.forEach((n) => done.add(n));   // pas deux fois en même temps
          total += nodes.length;
          ui();
          const list = batches(nodes);
          let failed = 0;
          const worker = async () => { while (list.length && g === gen) if (!(await send(list.shift(), g))) failed++; };
          await Promise.all([worker(), worker()]);
          if (g !== gen) return;
          if (failed && !orig.size) { state = 'off'; ui(); toastErr(); return; }
          if (!queued.length) { state = 'on'; ui(); }
        }
        function toastErr() { heonBridge.send('translate:fallback'); }
        function onMut(muts) {
          if (state === 'off') return;
          for (const m of muts) for (const a of m.addedNodes) queued.push(a);
          clearTimeout(newT);
          newT = setTimeout(() => {
            const nodes = queued.flatMap((a) => (a.isConnected ? collect(a) : []));
            queued = [];
            if (nodes.length) { state = 'running'; run(nodes); }
          }, 600);
        }
        function start() {
          if (state !== 'off') return;
          state = 'running'; gen++; total = 0; finished = 0;
          const all = collect(document.body);
          const first = all.filter(onScreen), rest = all.filter((n) => !first.includes(n));
          if (!all.length) { state = 'off'; return; }
          run(first.concat(rest));
          obs = new MutationObserver(onMut);
          obs.observe(document.body, { childList: true, subtree: true });
        }
        function restore() {
          gen++; state = 'off';
          if (obs) obs.disconnect(); obs = null; queued = [];
          for (const [n, t] of orig) if (n.isConnected) n.nodeValue = t;
          done = new WeakSet();
          orig.clear();
          ui();
        }
        // appelé par Héon (menu, ⌥⌘T) : traduit, ou remet l'original si la page est déjà traduite
        Object.defineProperty(window, '__heonTranslate', { value: (cmd) => {
          if (cmd === 'state') return state;
          if (cmd === 'count') return collect(document.body).length;
          if (state === 'off') { start(); return state; }
          restore(); return state;
        } });
        return { apply() {}, _test: { collect, restore } };
      })()
    );

  // =====================================================================
  // 18. Son de la page, réglé par site (centre de contrôle) : volume jusqu'à 400 %, voix plus claire, basses.
  //     Web Audio sur chaque <video>/<audio>. Une vidéo d'un autre site servie sans CORS deviendrait muette
  //     une fois branchée : celles-là restent telles quelles (WebKit ne les laisse pas traiter).
  // =====================================================================
  modules.push(
    (() => {
      let ctx = null, chain = null, want = null, listening = false;
      const wired = new WeakSet();
      const usable = (m) => {
        if (m.srcObject) return true;
        const src = m.currentSrc || m.src || '';
        if (!src || /^(blob|data):/.test(src)) return true;
        try { return new URL(src, location.href).origin === location.origin || m.crossOrigin != null; } catch (_) { return false; }
      };
      function build() {
        ctx = new (window.AudioContext || window.webkitAudioContext)();
        const hp = ctx.createBiquadFilter(); hp.type = 'highpass'; hp.frequency.value = 20;
        const voice = ctx.createBiquadFilter(); voice.type = 'peaking'; voice.frequency.value = 2600; voice.Q.value = 0.9; voice.gain.value = 0;
        const bass = ctx.createBiquadFilter(); bass.type = 'lowshelf'; bass.frequency.value = 140; bass.gain.value = 0;
        const gain = ctx.createGain();
        // au-delà de 100 % : un limiteur évite que le son sature
        const lim = ctx.createDynamicsCompressor(); lim.threshold.value = 0; lim.knee.value = 0; lim.ratio.value = 1; lim.attack.value = 0.003; lim.release.value = 0.25;
        hp.connect(voice); voice.connect(bass); bass.connect(gain); gain.connect(lim); lim.connect(ctx.destination);
        chain = { input: hp, hp, voice, bass, gain, lim };
        const wake = () => ctx && ctx.state === 'suspended' && ctx.resume().catch(() => {});
        window.addEventListener('pointerdown', wake, true); window.addEventListener('keydown', wake, true);
      }
      function tune() {
        if (!chain) return;
        const w = want || {}, t = ctx.currentTime;
        const g = Math.max(0, Math.min(4, Number(w.gain) || 1));
        chain.gain.gain.setTargetAtTime(g, t, 0.05);
        chain.voice.gain.setTargetAtTime(w.voice ? 7 : 0, t, 0.05);
        chain.hp.frequency.setTargetAtTime(w.voice ? 110 : 20, t, 0.05);
        chain.bass.gain.setTargetAtTime(w.bass ? 8 : 0, t, 0.05);
        chain.lim.threshold.value = g > 1 || w.bass ? -3 : 0; chain.lim.ratio.value = g > 1 || w.bass ? 20 : 1;
      }
      function wire(m) {
        if (wired.has(m) || !usable(m)) return;
        if (!ctx) build();
        try { ctx.createMediaElementSource(m).connect(chain.input); wired.add(m); } catch (_) { return; }
        if (ctx.state === 'suspended') ctx.resume().catch(() => {});
        tune();
      }
      const onPlay = (e) => { if (want && (e.target instanceof HTMLMediaElement)) wire(e.target); };
      const active = (a) => a && ((Number(a.gain) || 1) !== 1 || a.voice || a.bass);
      if ((window.__HEON || {}).selftest)
        window.__heonAudio = () => ({ ctx: ctx ? ctx.state : 'none', gain: chain ? chain.gain.gain.value : 1, voice: chain ? chain.voice.gain.value : 0,
          wired: [...document.querySelectorAll('video, audio')].filter((m) => wired.has(m)).length });
      return {
        apply(c) {
          want = active(c.audio) ? c.audio : null;
          if (want && !listening) { listening = true; document.addEventListener('play', onPlay, true); }
          if (want) document.querySelectorAll('video, audio').forEach((m) => !m.paused && wire(m));
          tune();
        },
      };
    })()
  );

  // =====================================================================
  // 19. Pop-ups de pub : Héon doit savoir si le clic qui ouvre un onglet était sur une vidéo (ou sur un calque
  //     transparent posé dessus, la ruse des lecteurs de streaming). Il décide ensuite d'ouvrir ou non.
  // =====================================================================
  modules.push(
    (() => {
      let on = false;
      const onDown = (e) => {
        try {
          const under = document.elementsFromPoint(e.clientX, e.clientY);
          if (under.some((el) => el.tagName === 'VIDEO' || (el.tagName === 'IFRAME' && el.offsetWidth >= 240 && el.offsetHeight >= 135 && /player|embed|video|stream/i.test(el.src + el.id + el.className))))
            heonBridge.send('popup:video-press');
        } catch (_) {}
      };
      return {
        apply(c) {
          const want = c.popupGuard !== false;
          if (want === on) return;
          on = want;
          window[on ? 'addEventListener' : 'removeEventListener']('pointerdown', onDown, true);
        },
      };
    })()
  );

  // ---------- démarrage + mises à jour à chaud ----------
  const applyAll = () => modules.forEach((m) => m.apply(cfg));
  applyAll();
  heonBridge.on('arco-addons:update', (_e, c) => {
    cfg = Object.assign({}, cfg, c);
    applyAll();
  });
})();
