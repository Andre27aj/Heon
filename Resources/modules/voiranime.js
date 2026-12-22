// Héon — module du catalogue « Voiranime+ » : thème sombre, grand lecteur, lecteur préféré, ⇧← / ⇧→.
// Injecté par Héon seulement si le module est actif (Réglages › Addons et sécurité › Mes extensions), après page.js,
// dans le même monde isolé « heon » : il s'enregistre auprès de page.js (__heonRegister), qui lui passe ses utilitaires.
'use strict';
(() => {
  if (typeof window.__heonRegister !== 'function') return;
  window.__heonRegister(({ isTop, host, setCSS, onReady, typing, mk, T }) => {
    if (!(isTop && /(^|\.)voiranime\./.test(host))) return null;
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
    return {
      apply(c) {
        const want = !!c.voiranime;
        setCSS('voiranime', want, CSS);
        if (want === on) return;
        on = want;
        window[on ? 'addEventListener' : 'removeEventListener']('keydown', onKey, true);
        if (on) onReady(enhance);
      },
    };
  });
})();
