const test = require('node:test');
const assert = require('node:assert');
const C = require('../src/core.js');

// Fixture qui imite la structure réelle de ~/Library/Application Support/Arc/StorableSidebar.json
const arcFixture = {
  sidebar: {
    containers: [
      { global: {} },
      {
        topAppsContainerIDs: [{ default: true }, 'TOP'],
        spaces: [
          'SP1',
          {
            id: 'SP1',
            title: 'Travail',
            customInfo: {
              iconType: { emoji_v2: '💼' },
              windowTheme: { primaryColorPalette: { midTone: { red: 0.2, green: 0.4, blue: 0.8, alpha: 1 } } },
            },
            newContainerIDs: [{ unpinned: { _0: { shared: {} } } }, 'UNP1', { pinned: { _0: { shared: {} } } }, 'PIN1'],
          },
          'SP2',
          {
            id: 'SP2',
            title: 'Perso',
            customInfo: { iconType: { emoji: 127968 } },
            containerIDs: ['unpinned', 'UNP2', 'pinned', 'PIN2'],
          },
        ],
        items: [
          'TOP',
          { id: 'TOP', data: { itemContainer: { containerType: { topApps: { _0: { default: true } } } } }, childrenIds: ['F1', 'F2'] },
          'F1',
          { id: 'F1', parentID: 'TOP', title: null, data: { tab: { savedURL: 'https://mail.google.com/', savedTitle: 'Gmail' } } },
          'F2',
          { id: 'F2', parentID: 'TOP', title: 'Cal', data: { tab: { savedURL: 'https://calendar.google.com/', savedTitle: 'Google Agenda' } } },
          'PIN1',
          { id: 'PIN1', data: { itemContainer: { containerType: { spaceItems: { _0: 'SP1' } } } }, childrenIds: ['DIR', 'P1', 'SPLIT'] },
          'DIR',
          { id: 'DIR', parentID: 'PIN1', title: 'Docs', data: { list: {} }, childrenIds: ['P2', 'P3'] },
          { id: 'P2', parentID: 'DIR', title: null, data: { tab: { savedURL: 'https://notion.so', savedTitle: 'Notion' } } },
          { id: 'P3', parentID: 'DIR', title: 'Mon Drive', data: { tab: { savedURL: 'https://drive.google.com', savedTitle: 'Drive' } } },
          { id: 'P1', parentID: 'PIN1', title: null, data: { tab: { savedURL: 'https://github.com', savedTitle: 'GitHub' } } },
          { id: 'SPLIT', parentID: 'PIN1', data: { splitView: {} }, childrenIds: ['S1', 'S2'] },
          { id: 'S1', parentID: 'SPLIT', data: { tab: { savedURL: 'https://a.com', savedTitle: 'A' } } },
          { id: 'S2', parentID: 'SPLIT', data: { tab: { savedURL: 'https://b.com', savedTitle: 'B' } } },
          { id: 'UNP1', data: { itemContainer: {} }, childrenIds: ['U1'] },
          { id: 'U1', parentID: 'UNP1', data: { tab: { savedURL: 'https://news.ycombinator.com', savedTitle: 'HN' } } },
          // PIN2 sans childrenIds : on retombe sur parentID
          { id: 'PIN2', data: { itemContainer: {} } },
          { id: 'Q1', parentID: 'PIN2', data: { tab: { savedURL: 'https://youtube.com', savedTitle: 'YouTube' } } },
          { id: 'EASEL', parentID: 'PIN2', title: 'Easel', data: { easel: {} } },
        ],
      },
    ],
  },
};

test('parseArcSidebar: espaces, dossiers, favoris', () => {
  const r = C.parseArcSidebar(arcFixture);
  assert.strictEqual(r.spaces.length, 2);
  const [w, p] = r.spaces;
  assert.strictEqual(w.name, 'Travail');
  assert.strictEqual(w.emoji, '💼');
  assert.strictEqual(w.color, '#3366CC');
  assert.strictEqual(w.pinned[0].type, 'folder');
  assert.strictEqual(w.pinned[0].name, 'Docs');
  assert.deepStrictEqual(w.pinned[0].children.map((c) => c.title), ['Notion', 'Mon Drive']);
  assert.strictEqual(w.pinned[1].url, 'https://github.com');
  // split view aplati
  assert.deepStrictEqual(w.pinned.slice(2).map((c) => c.url), ['https://a.com', 'https://b.com']);
  assert.deepStrictEqual(w.today.map((t) => t.title), ['HN']);
  assert.strictEqual(p.emoji, '🏠');
  assert.strictEqual(p.color, null);
  assert.deepStrictEqual(p.pinned.map((t) => t.title), ['YouTube']);
  assert.deepStrictEqual(r.favorites.map((f) => f.title), ['Gmail', 'Cal']);
});

test('parseArcSidebar: format inconnu → erreur claire', () => {
  assert.throws(() => C.parseArcSidebar({ foo: 1 }), /non reconnu/);
});

test('applyArcImport remplace un état vierge', () => {
  const s = C.defaultState();
  const res = C.applyArcImport(s, C.parseArcSidebar(arcFixture));
  assert.strictEqual(res.spaces, 2);
  assert.strictEqual(res.tabs, 9); // 2 favoris + 5 épinglés Travail + 1 today + 1 YouTube
  assert.strictEqual(s.spaces.length, 2);
  assert.strictEqual(s.favorites.length, 2);
  assert.strictEqual(s.activeSpaceId, s.spaces[0].id);
  const m = C.migrate(JSON.parse(JSON.stringify(s)));
  assert.strictEqual(C.allTabIds(m).length, Object.keys(m.tabs).length);
});

test('applyArcImport ajoute à un état existant', () => {
  const s = C.defaultState();
  const t = C.createTab('https://x.com');
  s.tabs[t.id] = t;
  s.spaces[0].today.push(t.id);
  C.applyArcImport(s, C.parseArcSidebar(arcFixture));
  assert.strictEqual(s.spaces.length, 3);
});

test('toUrl', () => {
  assert.deepStrictEqual(C.toUrl('github.com'), { url: 'https://github.com', search: false });
  assert.deepStrictEqual(C.toUrl('localhost:3000/x'), { url: 'http://localhost:3000/x', search: false });
  assert.deepStrictEqual(C.toUrl('https://a.b/c?d'), { url: 'https://a.b/c?d', search: false });
  assert.strictEqual(C.toUrl('comment faire des crêpes', 'google').search, true);
  assert.ok(C.toUrl('hello', 'duckduckgo').url.startsWith('https://duckduckgo.com/?q=hello'));
  assert.strictEqual(C.toUrl('192.168.1.10:8080').url, 'http://192.168.1.10:8080');
  assert.strictEqual(C.toUrl('  '), null);
});

function setup() {
  const s = C.defaultState();
  const sp = s.spaces[0];
  const mk = (u) => {
    const t = C.createTab(u);
    s.tabs[t.id] = t;
    return t.id;
  };
  const a = mk('https://a.com'), b = mk('https://b.com'), c = mk('https://c.com'), d = mk('https://d.com');
  sp.today.push(a, b, c);
  const f = C.createFolder('Dir');
  sp.pinned.push({ type: 'tab', id: d }, f);
  return { s, sp, a, b, c, d, f };
}

test('moveTab: réordonner dans today (index avant retrait)', () => {
  const { s, sp, a, b, c } = setup();
  C.moveTab(s, a, { zone: 'today', spaceId: sp.id, index: 3 }); // après c
  assert.deepStrictEqual(sp.today, [b, c, a]);
  C.moveTab(s, a, { zone: 'today', spaceId: sp.id, index: 0 });
  assert.deepStrictEqual(sp.today, [a, b, c]);
});

test('moveTab: today → dossier épinglé fixe pinnedUrl, retour today l’efface', () => {
  const { s, sp, b, f } = setup();
  C.moveTab(s, b, { zone: 'pinned', spaceId: sp.id, folderId: f.id, index: 0 });
  assert.strictEqual(f.children[0].id, b);
  assert.strictEqual(s.tabs[b].pinnedUrl, 'https://b.com');
  assert.strictEqual(C.locate(s, b).folderId, f.id);
  C.moveTab(s, b, { zone: 'today', spaceId: sp.id, index: 0 });
  assert.strictEqual(s.tabs[b].pinnedUrl, undefined);
  assert.strictEqual(f.children.length, 0);
});

test('moveTab: favoris', () => {
  const { s, a } = setup();
  C.moveTab(s, a, { zone: 'fav' });
  assert.deepStrictEqual(s.favorites, [a]);
  assert.strictEqual(C.locate(s, a).zone, 'fav');
});

test('moveFolder: pas dans lui-même', () => {
  const { s, sp, f } = setup();
  const g = C.createFolder('Sub');
  f.children.push(g);
  assert.strictEqual(C.moveFolder(s, f.id, { zone: 'pinned', spaceId: sp.id, folderId: g.id }), false);
  assert.strictEqual(C.moveFolder(s, g.id, { zone: 'pinned', spaceId: sp.id, index: 0 }), true);
  assert.strictEqual(sp.pinned[0].id, g.id);
});

test('moveTab vers un autre espace', () => {
  const { s, a } = setup();
  const sp2 = C.createSpace('B');
  s.spaces.push(sp2);
  C.moveTab(s, a, { zone: 'today', spaceId: sp2.id, index: 0 });
  assert.deepStrictEqual(sp2.today, [a]);
  assert.strictEqual(C.locate(s, a).spaceId, sp2.id);
});

test('visibleOrder respecte les dossiers fermés', () => {
  const { s, sp, a, b, c, d, f } = setup();
  const e = C.createTab('https://e.com');
  s.tabs[e.id] = e;
  f.children.push({ type: 'tab', id: e.id });
  f.open = false;
  assert.deepStrictEqual(C.visibleOrder(s), [d, a, b, c]);
  f.open = true;
  assert.deepStrictEqual(C.visibleOrder(s), [d, e.id, a, b, c]);
  assert.ok(sp);
});

test('migrate nettoie les références cassées et les doublons', () => {
  const { s, sp, a } = setup();
  sp.today.push('ghost', a);
  s.favorites.push('ghost2');
  s.tabs.orphan = { id: 'orphan', url: 'x' };
  s.split = { a, b: 'ghost' };
  const m = C.migrate(s);
  assert.ok(!m.spaces[0].today.includes('ghost'));
  assert.strictEqual(m.spaces[0].today.filter((x) => x === a).length, 1);
  assert.deepStrictEqual(m.favorites, []);
  assert.ok(!m.tabs.orphan);
  assert.strictEqual(m.split, null);
  assert.ok(C.migrate(null).spaces.length === 1);
});

test('score', () => {
  assert.ok(C.score('git', 'GitHub') > C.score('hub', 'GitHub'));
  assert.strictEqual(C.score('zzz', 'GitHub'), 0);
  assert.ok(C.score('google agenda', 'Google Agenda — semaine') > 0);
});

test('sameishUrl / isDark', () => {
  assert.ok(C.sameishUrl('https://www.github.com/', 'https://github.com'));
  assert.ok(!C.sameishUrl('https://github.com/a', 'https://github.com/b'));
  assert.ok(C.isDark('#2B2D42'));
  assert.ok(!C.isDark('#F2DE8A'));
});

test('persistable : les espaces privés et leurs onglets ne partent pas sur le disque', () => {
  const s = C.defaultState();
  const pub = s.spaces[0];
  const keep = C.createTab('https://garde.fr');
  s.tabs[keep.id] = keep;
  pub.today.push(keep.id);
  const priv = C.createSpace('Privé', '🕶️', '#333333');
  priv.private = true;
  const secret = C.createTab('https://secret.fr');
  const secretPinned = C.createTab('https://secret2.fr');
  s.tabs[secret.id] = secret;
  s.tabs[secretPinned.id] = secretPinned;
  priv.today.push(secret.id);
  priv.pinned.push({ type: 'folder', id: 'f1', name: 'x', open: true, children: [{ type: 'tab', id: secretPinned.id }] });
  s.spaces.push(priv);
  s.activeSpaceId = priv.id;
  s.activeTabBySpace[priv.id] = secret.id;
  s.split = { a: keep.id, b: secret.id, ratio: 0.5 };
  const out = C.persistable(s);
  assert.deepStrictEqual(out.spaces.map((x) => x.id), [pub.id]);
  assert.ok(out.tabs[keep.id] && !out.tabs[secret.id] && !out.tabs[secretPinned.id]);
  assert.strictEqual(out.activeSpaceId, pub.id);
  assert.ok(!(priv.id in out.activeTabBySpace));
  assert.strictEqual(out.split, null);
  // l'état en mémoire n'est pas modifié
  assert.strictEqual(s.spaces.length, 2);
  assert.ok(s.tabs[secret.id]);
  // sans espace privé : même objet
  const plain = C.defaultState();
  assert.strictEqual(C.persistable(plain), plain);
});

test('applyBookmarksImport : favoris d’un navigateur rangés dans un dossier épinglé', () => {
  const s = C.defaultState();
  const sp = s.spaces[0];
  const r = C.applyBookmarksImport(s, sp.id, 'Favoris Chrome', [
    { type: 'tab', title: 'A', url: 'https://a.fr/' },
    { type: 'folder', name: 'Dev', children: [{ type: 'tab', title: 'B', url: 'https://b.fr/' }, { type: 'folder', name: 'Vide', children: [] }] },
  ]);
  assert.strictEqual(r.tabs, 2);
  const folder = sp.pinned[sp.pinned.length - 1];
  assert.strictEqual(folder.name, 'Favoris Chrome');
  assert.strictEqual(folder.children.length, 2);
  assert.strictEqual(folder.children[1].children.length, 1); // dossier vide ignoré
  const tab = s.tabs[folder.children[0].id];
  assert.strictEqual(tab.url, 'https://a.fr/');
  assert.strictEqual(tab.pinnedUrl, 'https://a.fr/');
  // l'état reste valide après migration
  const m = C.migrate(JSON.parse(JSON.stringify(s)));
  assert.strictEqual(C.allTabIds(m).length, 2);
});

// ---------------------------------------------------------------------------
// mots de passe forts, mode lecture, moteur
// ---------------------------------------------------------------------------
const nodeCrypto = require('node:crypto');
const E = require('../src/engine-status.js');

test('strongPassword : format Safari, une majuscule, un chiffre', () => {
  for (let i = 0; i < 500; i++) {
    const p = C.strongPassword((n) => nodeCrypto.randomInt(n));
    assert.match(p, /^[a-zA-Z2-9]{6}-[a-zA-Z2-9]{6}-[a-zA-Z2-9]{6}$/);
    assert.strictEqual((p.match(/[A-Z]/g) || []).length, 1, p);
    assert.strictEqual((p.match(/\d/g) || []).length, 1, p);
  }
});

test('readerUrl : seulement http(s), images data: raster', () => {
  assert.strictEqual(C.readerUrl('/a.png', 'https://x.com/b/', true), 'https://x.com/a.png');
  assert.strictEqual(C.readerUrl('javascript:alert(1)', 'https://x.com'), null);
  assert.strictEqual(C.readerUrl(' JAVASCRIPT:alert(1)', 'https://x.com'), null);
  assert.strictEqual(C.readerUrl('data:text/html,<script>', 'https://x.com', true), null);
  assert.strictEqual(C.readerUrl('data:image/svg+xml;base64,PHN2Zz4=', 'https://x.com', true), null);
  assert.strictEqual(C.readerUrl('data:image/png;base64,iVBORw0KGgo=', 'https://x.com', true), 'data:image/png;base64,iVBORw0KGgo=');
  assert.strictEqual(C.readerUrl('data:image/png;base64,iVBORw0KGgo=', 'https://x.com', false), null);
  assert.strictEqual(C.readerUrl('file:///etc/passwd', 'https://x.com'), null);
  assert.strictEqual(C.readerUrl('', 'https://x.com'), null);
});

test('CSV au format Mots de passe d’Apple : aller-retour', () => {
  // passwords.js charge electron : on n'importe que ses fonctions pures via un faux module
  const Module = require('node:module');
  const orig = Module._load;
  Module._load = function (req, ...rest) {
    return req === 'electron' ? {} : orig.call(this, req, ...rest);
  };
  let P;
  try {
    P = require('../src/passwords.js');
  } finally {
    Module._load = orig;
  }
  const csv = P.toCsv([
    ['Title', 'URL', 'Username', 'Password', 'Notes', 'OTPAuth'],
    ['x.com (a)', 'https://x.com/', 'a@b.c', 'p,"q"\nr', '', ''],
  ]);
  const back = P.csvToEntries(csv);
  assert.deepStrictEqual(back, [{ origin: 'https://x.com', username: 'a@b.c', password: 'p,"q"\nr' }]);
});

test('engine-status : branche maintenue, correctif, branche abandonnée', () => {
  const feed = [
    { version: '47.0.0-nightly.20261113', date: '2026-11-13' },
    { version: '45.3.2', date: '2026-11-12', chrome: '156' },
    { version: '45.3.1', date: '2026-11-01', chrome: '156' },
    { version: '45.3.0', date: '2026-10-20', chrome: '156' },
    { version: '44.11.3', date: '2026-11-12', chrome: '152' },
    { version: '43.8.10', date: '2026-11-12', chrome: '150' },
    { version: '42.11.18', date: '2026-10-21', chrome: '148' },
    { version: '38.8.6', date: '2026-01-10', chrome: '140' },
  ];
  const now = Date.parse('2026-11-14');
  const ok = E.analyze(feed, '45.3.2', now);
  assert.strictEqual(ok.level, 'ok');
  assert.deepStrictEqual(ok.supportedMajors, [45, 44, 43]);
  const patch = E.analyze(feed, '45.3.0', now);
  assert.strictEqual(patch.level, 'patch');
  assert.strictEqual(patch.behind, 2);
  assert.strictEqual(patch.target, '45.3.2');
  assert.strictEqual(patch.lateDays, 13);
  const old = E.analyze(feed, '38.8.6', now);
  assert.strictEqual(old.level, 'unsupported');
  assert.strictEqual(old.target, '45.3.2');
  assert.match(E.describe(old), /plus maintenu/);
  assert.strictEqual(E.analyze(feed, 'garbage'), null);
});

test('autocomplete : complète vers un site visité au moins 2 fois', () => {
  const H = [
    { url: 'https://www.youtube.com/watch?v=1', visits: 3 },
    { url: 'https://github.com/', visits: 5 },
    { url: 'https://github.com/Andre27aj/Heon', visits: 3 },
    { url: 'https://gitlab.com/', visits: 1 },
  ];
  assert.strictEqual(C.autocomplete('you', H).rest, 'tube.com');
  assert.strictEqual(C.autocomplete('git', H).url, 'https://github.com/');
  assert.strictEqual(C.autocomplete('github.com/a', H).url, 'https://github.com/Andre27aj/Heon');
  assert.strictEqual(C.autocomplete('gitl', H), null); // 1 seule visite
  assert.strictEqual(C.autocomplete('github.com', H), null); // déjà complet
  assert.strictEqual(C.autocomplete('a b', H), null);
  assert.strictEqual(C.autocomplete('javascript:x', H), null);
});

test('apparence d’un espace : valeurs bornées, fichier de fond vérifié', () => {
  const d = C.sanitizeLook();
  assert.deepStrictEqual(d, { grad: '', anim: false, tint: 0.74, theme: 'auto', bg: null });
  const l = C.sanitizeLook({ grad: '#ff00aa', anim: true, tint: 9, theme: 'dark', bg: { file: '0123456789abcdef.webm', kind: 'video', blur: 99, dim: -1 } });
  assert.deepStrictEqual(l, { grad: '#FF00AA', anim: true, tint: 1, theme: 'dark', bg: { file: '0123456789abcdef.webm', kind: 'video', blur: 40, dim: 0 } });
  // jamais de chemin : seulement un nom aléatoire de userData/backgrounds
  for (const file of ['../state.json', '/etc/passwd', '0123456789abcdef.html', 'x.png', '0123456789ABCDEF.png'])
    assert.strictEqual(C.sanitizeLook({ bg: { file } }).bg, null, file);
  assert.strictEqual(C.sanitizeLook({ anim: true }).anim, false); // pas d'animation sans dégradé
  assert.strictEqual(C.sanitizeLook({ grad: 'red' }).grad, '');
});

test('apparence : texte clair ou sombre', () => {
  assert.strictEqual(C.lookDark('#B9A9F0', {}), false);
  assert.strictEqual(C.lookDark('#2B2D42', {}), true);
  assert.strictEqual(C.lookDark('#2B2D42', { theme: 'light' }), false);
  assert.strictEqual(C.lookDark('#B9A9F0', { theme: 'dark' }), true);
  assert.strictEqual(C.lookDark('#2B2D42', { grad: '#F2DE8A' }), false); // dégradé vers une couleur claire
  const bg = (dim) => ({ bg: { file: '0123456789abcdef.jpg', dim } });
  assert.strictEqual(C.lookDark('#B9A9F0', bg(0.5)), true); // fond bien assombri
  assert.strictEqual(C.lookDark('#B9A9F0', bg(0.1)), false);
  // l'état chargé reçoit toujours une apparence propre
  const st = C.migrate({ spaces: [{ id: 's1', name: 'A', color: '#B9A9F0', pinned: [], today: [], look: { tint: 'x', bg: { file: '../x' } } }], tabs: {} });
  assert.deepStrictEqual(st.spaces[0].look, C.sanitizeLook());
});

test('traduction : français par défaut, anglais avec variables', () => {
  const I = require('../src/i18n.js');
  const { T } = I;
  try {
    I.setLang('fr');
    assert.strictEqual(T('Nouvel onglet'), 'Nouvel onglet');
    assert.strictEqual(T`${3} onglets fermés`, '3 onglets fermés');
    I.setLang('en-GB');
    assert.strictEqual(I.lang(), 'en');
    assert.strictEqual(T('Nouvel onglet'), 'New tab');
    assert.strictEqual(T`${3} onglets fermés`, '3 tabs closed');
    // accord français ignoré en anglais ({2} = « s » de « archivés »)
    assert.strictEqual(T`${2} onglet${'s'} archivé${'s'}`, '2 tabs archived');
    // texte inconnu : gardé tel quel (y compris les gabarits)
    assert.strictEqual(T('Local State'), 'Local State');
    assert.strictEqual(T`calc(${50}% - 4px)`, 'calc(50% - 4px)');
    // toutes les traductions gardent les variables qu'elles utilisent
    for (const k of I.keys()) {
      const en = (I.setLang('en'), T(k));
      for (const m of en.match(/\{\d+\}/g) || []) assert.ok(k.includes(m), `${k} → ${en}`);
    }
  } finally {
    I.setLang('fr');
  }
});
