import { chromium } from '/opt/npm-tools/node_modules/playwright/index.mjs';
import path from 'path';
import { createRequire } from 'module';
const require = createRequire(import.meta.url);
const arcData = require('./arc-sample.js');
const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..');
const out = process.argv[2] || '/tmp/arco-shots';
require('fs').mkdirSync(out, { recursive: true });

const browser = await chromium.launch({ executablePath: '/usr/bin/google-chrome', args: ['--no-sandbox'] });
const ctx = await browser.newContext({ viewport: { width: 1360, height: 840 }, deviceScaleFactor: 2, colorScheme: 'light' });
const page = await ctx.newPage();
const errors = [];
page.on('pageerror', (e) => { errors.push('pageerror: ' + e.message); console.log('PAGEERROR', e.stack); });
page.on('console', (m) => m.type() === 'error' && !/favicons|ERR_|net::/.test(m.text()) && errors.push('console: ' + m.text()));
await page.addInitScript((d) => { window.__arcData = d; }, arcData);
await page.addInitScript({ path: path.join(root, 'test/mock.js') });
await page.goto('file://' + path.join(root, 'src/index.html'));
await page.waitForTimeout(300);

const shot = async (n) => page.screenshot({ path: `${out}/${n}.png` });
const emit = (ch, ...a) => page.evaluate(([c, a]) => window.__emit(c, ...a), [ch, a]);
const ok = (cond, msg) => { if (!cond) { errors.push('ASSERT: ' + msg); console.log('✗', msg); } else console.log('✓', msg); };

// 1. Accueil
ok(await page.isVisible('.welcome'), 'écran d’accueil affiché');
await shot('01-welcome');

// 2. Import Arc
await page.click('.welcome .btn.primary');
await page.waitForTimeout(200);
ok((await page.$$('.space-dot')).length === 3, '3 espaces importés');
ok((await page.$$('.fav')).length === 8, '8 favoris');
ok(await page.isVisible('text=Projets'), 'dossier Projets présent');
await shot('02-imported');

// 3. Barre de commande + nouvel onglet
await emit('command', 'new-tab');
await page.waitForTimeout(80);
ok(await page.isVisible('.cmd'), 'barre de commande ouverte');
await shot('03-cmd-empty');
await page.keyboard.type('hack');
await page.waitForTimeout(60);
await shot('04-cmd-query');
const firstKind = await page.textContent('.cmd-item.sel .kind');
ok(/Onglet/.test(firstKind), 'meilleur résultat = onglet existant (' + firstKind + ')');
await page.keyboard.press('Escape');
await emit('command', 'new-tab');
await page.keyboard.type('linear.app');
await page.keyboard.press('Enter');
await page.waitForTimeout(450);
const st = await page.evaluate(() => window.__saved);
const sp0 = st.spaces[0];
ok(st.tabs[sp0.today[0]].url === 'https://linear.app', 'nouvel onglet en haut de Aujourd’hui');
ok(await page.isVisible('.row.tab.active'), 'onglet actif surligné');
await shot('05-tab-open');

// 4. Ouvrir un épinglé dans le dossier + split view par menu
await page.click('.row.folder >> text=Projets');
await page.waitForTimeout(60);
await page.click('.row.tab >> text=Cloudflare');
await page.waitForTimeout(150);
await page.evaluate(() => window.__menuQueue.push('split'));
await page.click('.row.tab >> text=Hacker News', { button: 'right' });
await page.waitForTimeout(200);
ok((await page.$$('.pane:not(.hidden)')).length === 2, 'split view : 2 panneaux visibles');
await shot('06-split');
await emit('command', 'split'); // quitter
await page.waitForTimeout(80);
ok((await page.$$('.pane:not(.hidden)')).length === 1, 'quitter le split');

// 5. Épingler/désépingler (⌘D)
const before = await page.evaluate(() => window.__saved.spaces[0].pinned.length);
await page.click('.row.tab >> text=Le Monde');
await emit('command', 'pin');
await page.waitForTimeout(400);
const after = await page.evaluate(() => window.__saved.spaces[0].pinned.length);
ok(after === before + 1, 'onglet épinglé (⌘D)');

// 6. Glisser-déposer : today → dossier
await page.click('.row.folder >> text=Projets'); // referme
await page.waitForTimeout(60);
const src = page.locator('.row.tab').filter({ hasText: 'Linear' });
const dst = page.locator('.row.folder').filter({ hasText: 'Projets' });
await src.dragTo(dst, { targetPosition: { x: 60, y: 17 } });
await page.waitForTimeout(500);
const inFolder = await page.evaluate(() => {
  const s = window.__saved; const f = s.spaces[0].pinned.find((n) => n.type === 'folder');
  return f.children.some((c) => s.tabs[c.id] && s.tabs[c.id].url === 'https://linear.app');
});
ok(inFolder, 'drag & drop dans un dossier');

// 7. Changer d'espace (thème)
await page.click('.space-dot >> nth=2');
await page.waitForTimeout(300);
ok(await page.evaluate(() => document.body.classList.contains('dark')), 'espace sombre → thème sombre');
await page.click('.row.tab >> text=Programmes clients');
await page.waitForTimeout(200);
await shot('07-space-dark');
await page.click('.space-dot >> nth=1');
await page.waitForTimeout(300);
await shot('08-space-empty');

// 8. Modale espace
await emit('command', 'new-space');
await page.waitForTimeout(80);
await page.fill('.modal input[type=text] >> nth=0', 'Montage');
await page.fill('.modal input.emoji', '🎬');
await page.click('.swatch >> nth=4');
await shot('09-new-space');
await page.click('.modal .btn.primary');
await page.waitForTimeout(250);
ok((await page.$$('.space-dot')).length === 4, 'nouvel espace créé');

// 9. Archive / réglages
await page.click('.space-dot >> nth=0');
await page.waitForTimeout(200);
await page.click('.divider .clear', { force: true });
await page.waitForTimeout(200);
await emit('command', 'archive');
await page.waitForTimeout(100);
ok((await page.$$('.modal .li')).length >= 1, 'archive contient les onglets effacés');
await shot('10-archive');
await page.keyboard.press('Escape');
await emit('command', 'settings');
await page.waitForTimeout(80);
await shot('11-settings');
await page.keyboard.press('Escape');

// 10. Sidebar masquée + peek
await emit('command', 'toggle-sidebar');
await page.waitForTimeout(250);
await shot('12-sidebar-hidden');
await page.mouse.move(3, 400);
await page.waitForTimeout(300);
ok(await page.evaluate(() => document.body.classList.contains('sb-peek')), 'sidebar apparaît au bord gauche');
await shot('13-peek');
await emit('command', 'toggle-sidebar');

// 11. Recherche dans la page + fermeture d'onglet
await page.click('.fav >> nth=0');
await page.waitForTimeout(150);
await emit('command', 'find');
await page.waitForTimeout(50);
await page.keyboard.type('test');
await page.waitForTimeout(80);
ok((await page.textContent('.findbar .count')) === '1/3', 'barre de recherche dans la page');
await shot('14-find');
await page.keyboard.press('Escape');
const nToday = await page.evaluate(() => window.__saved.spaces[0].today.length);
await emit('command', 'new-tab'); await page.keyboard.type('example.com'); await page.keyboard.press('Enter');
await page.waitForTimeout(150);
await emit('command', 'close-tab');
await page.waitForTimeout(400);
ok((await page.evaluate(() => window.__saved.spaces[0].today.length)) === nToday, '⌘W ferme l’onglet du jour');
await emit('command', 'reopen');
await page.waitForTimeout(400);
ok((await page.evaluate(() => window.__saved.spaces[0].today.length)) === nToday + 1, '⇧⌘T rouvre l’onglet');

// 12. Mode sombre système pour la barre de commande
await page.emulateMedia({ colorScheme: 'dark' });
await emit('command', 'new-tab');
await page.keyboard.type('>sp');
await page.waitForTimeout(80);
await shot('15-cmd-actions-dark');
await page.keyboard.press('Escape');

console.log('\nErreurs:', errors.length ? errors : 'aucune');
await browser.close();
process.exit(errors.length ? 1 : 0);
