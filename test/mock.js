// Mock de l'API Electron (window.arco) + d'un <webview> pour tester l'UI dans Chrome
(() => {
  const listeners = {};
  window.__menuQueue = [];
  window.__saved = null;
  window.__copied = null;
  window.__initial = window.__initial || { state: null, history: [] };
  window.__emit = (ch, ...a) => (listeners[ch] || []).forEach((cb) => cb(...a));
  window.arco = {
    platform: 'darwin',
    load: async () => JSON.parse(JSON.stringify(window.__initial)),
    save: (s) => (window.__saved = JSON.parse(JSON.stringify(s))),
    saveSync: (s) => (window.__saved = JSON.parse(JSON.stringify(s))),
    saveHistory: () => {},
    menu: async (items) => {
      window.__lastMenu = items;
      return window.__menuQueue.shift() || null;
    },
    detectArc: async () => true,
    importArc: async () => ({ data: window.__arcData, file: '/fake' }),
    copy: (t) => (window.__copied = t),
    reveal: () => {},
    openExternal: () => {},
    emojiPanel: () => {},
    setTrafficLights: (v) => (window.__traffic = v),
    setDefaultBrowser: async () => ({ ok: true, packaged: false }),
    loadExtension: async () => ({ error: 'cancel' }),
    on: (ch, cb) => (listeners[ch] = listeners[ch] || []).push(cb),
  };

  const palette = ['#f6f7fb', '#fff8f0', '#f2fbf6', '#f7f2ff', '#fff'];
  class FakeWebview extends HTMLElement {
    connectedCallback() {
      if (this._init) return;
      this._init = true;
      this._hist = [];
      this._i = -1;
      this._go(this.getAttribute('src'));
    }
    _ev(name, props) {
      const e = new Event(name);
      Object.assign(e, props || {});
      this.dispatchEvent(e);
    }
    _go(url, push = true) {
      if (push) {
        this._hist = this._hist.slice(0, this._i + 1);
        this._hist.push(url);
        this._i = this._hist.length - 1;
      }
      let host = url;
      try { host = new URL(url).hostname.replace(/^www\./, ''); } catch (_) {}
      const title = host.split('.')[0].replace(/^./, (c) => c.toUpperCase()) + ' — page de démo';
      const bg = palette[host.length % palette.length];
      this.style.background = bg;
      this.innerHTML = `<div style="font:15px -apple-system,system-ui;padding:48px 56px;color:#222;height:100%;box-sizing:border-box">
        <div style="font-size:28px;font-weight:700;margin-bottom:10px">${title}</div>
        <div style="opacity:.5;margin-bottom:28px">${url}</div>
        <div style="display:grid;grid-template-columns:repeat(3,1fr);gap:16px">${'<div style="height:120px;border-radius:12px;background:rgba(0,0,0,.05)"></div>'.repeat(6)}</div></div>`;
      setTimeout(() => this._ev('did-start-loading'), 5);
      setTimeout(() => {
        this._ready = true;
        this._ev('dom-ready');
        this._ev('did-navigate', { url });
        this._ev('page-title-updated', { title });
      }, 30);
      setTimeout(() => this._ev('did-stop-loading'), 60);
    }
    _check() { if (!this._ready) throw new Error('not ready'); }
    canGoBack() { this._check(); return this._i > 0; }
    canGoForward() { this._check(); return this._i < this._hist.length - 1; }
    goBack() { this._i--; this._go(this._hist[this._i], false); }
    goForward() { this._i++; this._go(this._hist[this._i], false); }
    loadURL(u) { this._go(u); return Promise.resolve(); }
    reload() { this._go(this._hist[this._i], false); }
    reloadIgnoringCache() { this.reload(); }
    stop() {}
    setAudioMuted(m) { this._muted = m; }
    getZoomLevel() { return this._zoom || 0; }
    setZoomLevel(z) { this._zoom = z; this.style.zoom = Math.pow(1.2, z); }
    findInPage(t, o) { window.__find = { t, o }; setTimeout(() => this._ev('found-in-page', { result: { activeMatchOrdinal: 1, matches: 3 } }), 5); return 1; }
    stopFindInPage() {}
    isDevToolsOpened() { return false; }
    openDevTools() {}
    closeDevTools() {}
    focus() { window.__focused = this.closest('.pane') && this.closest('.pane').dataset.id; }
  }
  // « webview » n'est pas un nom de custom element valide : on substitue
  customElements.define('fake-webview', FakeWebview);
  const orig = Document.prototype.createElement;
  Document.prototype.createElement = function (tag, o) {
    return String(tag).toLowerCase() === 'webview' ? orig.call(this, 'fake-webview', o) : orig.call(this, tag, o);
  };
  const st = orig.call(document, 'style');
  st.textContent = '.pane fake-webview{position:absolute;inset:0;display:block;overflow:hidden}body.resizing .pane fake-webview,body.overlay-open .pane fake-webview{pointer-events:none}';
  document.addEventListener('DOMContentLoaded', () => document.head.append(st));
})();
