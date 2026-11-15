// Little Héon — petite fenêtre pour les liens venus d'autres apps.
// « Ouvrir dans Héon » l'envoie dans un espace (menu) ; sinon on lit et on ferme.
(function () {
  const A = window.arco;
  const $ = (s) => document.querySelector(s);
  const start = new URLSearchParams(location.search).get('u') || 'about:blank';
  const safeUrl = /^(https?:|file:)/i.test(start) ? start : 'about:blank';
  const host = (u) => {
    try {
      return new URL(u).hostname.replace(/^www\./, '');
    } catch (_) {
      return '';
    }
  };
  const fav = (u) => (host(u) ? `https://www.google.com/s2/favicons?domain=${encodeURIComponent(host(u))}&sz=64` : '');

  const wv = document.createElement('webview');
  wv.setAttribute('allowpopups', '');
  wv.setAttribute('plugins', '');
  wv.setAttribute('src', safeUrl);
  $('#page').append(wv);

  $('#copy').append(window.icon('link'));
  $('#caret').append(window.icon('chevron'));
  $('#fav').src = fav(safeUrl);
  $('#host').textContent = host(safeUrl);
  $('#title').textContent = host(safeUrl) || T('Little Héon');

  const current = () => {
    try {
      return wv.getURL() || safeUrl;
    } catch (_) {
      return safeUrl;
    }
  };
  wv.addEventListener('page-title-updated', (e) => {
    $('#title').textContent = e.title;
    document.title = e.title;
  });
  wv.addEventListener('did-navigate', (e) => {
    $('#host').textContent = host(e.url);
    $('#fav').src = fav(e.url);
  });
  wv.addEventListener('did-start-loading', () => $('#progress').classList.add('on'));
  wv.addEventListener('did-stop-loading', () => $('#progress').classList.remove('on'));

  async function openIn() {
    const info = (await A.little.info().catch(() => null)) || { spaces: [] };
    if (info.spaces.length <= 1) return A.little.promote(current(), info.spaces[0] && info.spaces[0].id);
    const pick = await A.menu(info.spaces.map((s) => ({ id: s.id, label: `${s.emoji ? s.emoji + '  ' : ''}${s.name}` })));
    if (pick) A.little.promote(current(), pick);
  }
  $('#open').addEventListener('click', openIn);
  $('#copy').addEventListener('click', () => A.copy(current()));
  // ⌘O : ouvrir tout de suite dans l'espace actuel de la fenêtre principale (sans choisir)
  const openHere = () => A.little.promote(current(), null);
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) openIn();
    if (e.key.toLowerCase() === 'o' && (e.metaKey || e.ctrlKey)) {
      e.preventDefault();
      openHere();
    }
  });
  // commandes du menu de l'app quand cette fenêtre a le focus
  A.on('command', (cmd) => {
    if (cmd === 'close-tab') window.close();
    else if (cmd === 'reload') wv.reload();
    else if (cmd === 'back' && wv.canGoBack()) wv.goBack();
    else if (cmd === 'forward' && wv.canGoForward()) wv.goForward();
    else if (cmd === 'copy-url') A.copy(current());
    else if (cmd === 'new-tab' || cmd === 'location') openIn();
    else if (cmd === 'open-in-main') openHere();
  });
  wv.focus();
})();

// Textes fixes de little.html, dans la langue de Héon
for (const el of document.querySelectorAll('[title]')) el.title = T(el.title);
for (const el of document.querySelectorAll('#open > span:first-child')) el.textContent = T(el.textContent);
