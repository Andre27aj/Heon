#!/usr/bin/env node
// État du moteur de Héon (Electron / Chromium) et mise à niveau.
//   npm run engine             → affiche l'état (à jour, correctif disponible, branche plus maintenue)
//   npm run engine -- update   → installe la version recommandée d'Electron, télécharge le binaire,
//                                aligne le script Widevine (castlabs) et lance les tests
// Ensuite : npm run dist (ta copie) et/ou npm run release (version publique).
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const status = require('../src/engine-status.js');

const ROOT = path.resolve(__dirname, '..');
const sh = (cmd, args) => execFileSync(cmd, args, { cwd: ROOT, stdio: 'inherit' });

async function getJson(url) {
  const r = await fetch(url, { headers: { 'user-agent': 'heon-engine-check', accept: 'application/json' } });
  if (!r.ok) throw new Error(`${url} : HTTP ${r.status}`);
  return r.json();
}

async function onNpm(version) {
  try {
    const r = await fetch(`https://registry.npmjs.org/electron/${encodeURIComponent(version)}`, { headers: { 'user-agent': 'heon-engine-check' } });
    return r.ok;
  } catch (_) {
    return true; // hors ligne : on garde l'avertissement
  }
}

const installed = () => JSON.parse(fs.readFileSync(path.join(ROOT, 'node_modules', 'electron', 'package.json'), 'utf8')).version.replace(/\+.*/, '');

// Electron.app (moteur servant à compiler Héon) rangé dans dist.noindex : invisible pour Spotlight / Alfred.
// « dist » reste un lien vers lui, là où le paquet electron et electron-builder le cherchent.
function hideElectron() {
  const base = path.join(ROOT, 'node_modules', 'electron');
  const dist = path.join(base, 'dist');
  const hidden = path.join(base, 'dist.noindex');
  try {
    if (fs.lstatSync(dist).isSymbolicLink()) return;
    fs.rmSync(hidden, { recursive: true, force: true });
    fs.renameSync(dist, hidden);
    fs.symlinkSync('dist.noindex', dist);
  } catch (_) {
    /* pas de binaire : rien à cacher */
  }
}

async function castlabsTag(major) {
  // dernière version castlabs (Widevine) stable de cette branche
  const list = await getJson('https://api.github.com/repos/castlabs/electron-releases/releases?per_page=60');
  const tags = list.map((r) => r.tag_name).filter((t) => new RegExp(`^v${major}\\.\\d+\\.\\d+\\+wvcus$`).test(t));
  tags.sort((a, b) => {
    const pa = status.parse(a.replace(/\+.*/, ''));
    const pb = status.parse(b.replace(/\+.*/, ''));
    return pb[0] - pa[0] || pb[1] - pa[1] || pb[2] - pa[2];
  });
  return tags[0] || null;
}

async function main() {
  const cmd = process.argv[2];
  const s = status.analyze(await getJson(status.FEED), installed());
  if (!s) throw new Error('Liste des versions illisible.');
  // Une version est annoncée sur releases.electronjs.org quelques heures avant d'être sur npm :
  // tant qu'on ne peut pas l'installer, ce n'est pas un retard (et la publication n'est pas bloquée).
  if (s.level === 'patch' && !(await onNpm(s.target))) {
    console.log(`✓ Electron ${s.current} à jour (${s.target} annoncé, pas encore disponible sur npm : rien à installer pour l'instant).`);
    return;
  }
  const icon = { ok: '✓', patch: '!', unsupported: '✗' }[s.level];
  console.log(`${icon} ${status.describe(s)}`);
  console.log(`  Electron ${s.current}${s.chrome ? ` (Chromium ${s.chrome})` : ''} · la plus récente : ${s.newest} (Chromium ${s.newestChrome})`);
  if (cmd !== 'update') {
    if (s.level !== 'ok') console.log(`\n→ npm run engine -- update   (installe Electron ${s.target})`);
    process.exitCode = s.level === 'ok' ? 0 : 1;
    return;
  }
  if (s.level === 'ok') return console.log('Rien à faire.');
  const major = status.parse(s.target)[0];
  if (major !== status.parse(s.current)[0]) console.log(`\n⚠︎ Changement de version majeure (${s.current} → ${s.target}) : relis les « breaking changes » d'Electron et teste l'app.`);
  console.log(`\n▸ Installation d'Electron ${s.target}`);
  // --legacy-peer-deps : sinon npm boucle sans fin sur le « peer electron » du bloqueur de pubs
  sh('npm', ['install', '--save-dev', '--save-exact', '--legacy-peer-deps', `electron@${s.target}`]);
  sh('npx', ['install-electron', '--no']); // depuis Electron 42, le binaire n'est plus téléchargé à l'installation
  hideElectron();
  const tag = await castlabsTag(major).catch(() => null);
  const pkgFile = path.join(ROOT, 'package.json');
  const pkg = JSON.parse(fs.readFileSync(pkgFile, 'utf8'));
  if (tag) {
    pkg.scripts.widevine = `npm install --save-dev "electron@github:castlabs/electron-releases#${tag}"`;
    fs.writeFileSync(pkgFile, JSON.stringify(pkg, null, 2) + '\n');
    console.log(`▸ Widevine : castlabs ${tag}`);
  } else console.log(`▸ Widevine : pas encore de version castlabs pour Electron ${major} (npm run widevine reste sur l'ancienne)`);
  console.log('▸ Tests');
  sh('npm', ['test']);
  console.log(`\n✓ Electron ${installed()} installé. Lance « npm start » pour vérifier, puis « npm run dist » ou « npm run release ».`);
}

main().catch((e) => {
  console.error('✗', e.message);
  process.exit(2);
});
