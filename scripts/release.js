#!/usr/bin/env node
// Publie une nouvelle version publique de Héon.
//   npm run release                       → version suivante (0.2.0 → 0.2.1)
//   npm run release -- minor "Nouveautés…" → 0.2.1 → 0.3.0, avec ces notes
//   npm run release -- 1.0.0               → version précise
// Étapes : version ↑ → compilation publique (signature anonyme, sans e-mail ni chemin local) →
// .zip signé Ed25519 (clé privée : ~/.config/heon/release-key.pem, jamais publiée) + .dmg →
// release GitHub sur le dépôt public (installeurs seulement) → commit + tag poussés sur le dépôt du code →
// compilation locale dans dist.noindex/ (ta copie dans Applications se met à jour depuis là).
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const os = require('os');
const crypto = require('crypto');

const ROOT = path.resolve(__dirname, '..');
const PUBLIC_REPO = 'Andre27aj/heon-versions';
const KEY = path.join(os.homedir(), '.config', 'heon', 'release-key.pem');
const OUT = path.join(ROOT, 'dist-public.noindex'); // .noindex : jamais indexé par Spotlight / Alfred
const sh = (cmd, args, opts = {}) => execFileSync(cmd, args, { cwd: ROOT, stdio: 'inherit', ...opts });
const shOut = (cmd, args) => execFileSync(cmd, args, { cwd: ROOT, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
const step = (s) => console.log(`\n▸ ${s}`);

function bump(v, how) {
  if (/^\d+\.\d+\.\d+$/.test(how || '')) return how;
  const [a, b, c] = v.split('.').map(Number);
  if (how === 'major') return `${a + 1}.0.0`;
  if (how === 'minor') return `${a}.${b + 1}.0`;
  return `${a}.${b}.${c + 1}`;
}

function main() {
  const [how = 'patch', notesArg] = process.argv.slice(2);
  if (!fs.existsSync(KEY)) throw new Error(`Clé de signature introuvable : ${KEY}`);

  // pas de version publique sur un moteur en retard de correctifs de sécurité
  step('Moteur (Electron / Chromium)');
  try {
    sh('node', ['scripts/engine.js']);
  } catch (e) {
    if (e.status === 1 && !process.env.HEON_ALLOW_OLD_ENGINE)
      throw new Error('Electron n’est pas à jour : lance « npm run engine -- update », teste, puis relance la publication (HEON_ALLOW_OLD_ENGINE=1 pour forcer).');
    if (e.status !== 1) console.log('  (vérification impossible, on continue)');
  }
  const pkgFile = path.join(ROOT, 'package.json');
  const pkg = JSON.parse(fs.readFileSync(pkgFile, 'utf8'));
  const version = bump(pkg.version, how);
  const arch = process.arch === 'arm64' ? 'arm64' : 'x64';
  const base = `Heon-${version}-${arch}`;

  step(`Version ${pkg.version} → ${version}`);
  pkg.version = version;
  fs.writeFileSync(pkgFile, JSON.stringify(pkg, null, 2) + '\n');

  step('Tests');
  sh('npm', ['test', '--silent']);

  step('Compilation de la version publique');
  fs.rmSync(OUT, { recursive: true, force: true });
  sh('npx', ['electron-builder', '--mac', 'dir', '-c.mac.identity=null', `-c.directories.output=${path.basename(OUT)}`], {
    env: { ...process.env, HEON_CHANNEL: 'github', HEON_REPO: PUBLIC_REPO, CSC_IDENTITY_AUTO_DISCOVERY: 'false' },
  });
  const macDir = path.join(OUT, arch === 'arm64' ? 'mac-arm64' : 'mac');
  // Paquet « Heon.app » (sans accent : obligatoire pour Electron) ; macOS affiche « Héon »
  // grâce au nom localisé écrit par build/after-pack.js.
  const appName = fs.readdirSync(macDir).find((n) => n.endsWith('.app'));
  if (!appName) throw new Error('Application compilée introuvable.');
  const app = path.join(macDir, appName);

  step('Signature anonyme (hardened runtime, sans identité ni e-mail)');
  sh('/usr/bin/codesign', ['--force', '--deep', '--sign', '-', '--options', 'runtime', '--entitlements', 'build/entitlements.mac.plist', app]);
  sh('/usr/bin/codesign', ['--verify', '--deep', '--strict', app]);
  let info = '';
  try {
    info = execFileSync('/usr/bin/codesign', ['-dv', '--verbose=2', app], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  } catch (e) {
    info = String(e.stderr || '');
  }
  if (/@|Authority=/.test(info)) throw new Error('La signature contient une identité : arrêt.');
  const build = JSON.parse(fs.readFileSync(path.join(app, 'Contents', 'Resources', 'arco-build.json'), 'utf8'));
  if (build.source || build.channel !== 'github') throw new Error('arco-build.json contient un chemin local : arrêt.');

  step('Vérification : l’app démarre');
  {
    const { spawnSync } = require('child_process');
    // Démarre l'app 8 s. Un plantage (signal, code ≠ 0) arrête tout. Si une autre instance tourne déjà,
    // celle-ci lui passe la main et quitte avec le code 0 : c'est aussi un démarrage réussi.
    const exe = path.join(app, 'Contents', 'MacOS', fs.readdirSync(path.join(app, 'Contents', 'MacOS'))[0]);
    const r = spawnSync('/bin/sh', ['-c', `"${exe}" >/dev/null 2>&1 & P=$!; sleep 8; if kill -0 $P 2>/dev/null; then kill $P; exit 0; fi; wait $P; exit $?`]);
    if (r.status !== 0) throw new Error(`L’app plante au démarrage (code ${r.status}) : rien n’est publié.`);
    console.log('  ✓ démarre correctement');
  }

  step('Archives');
  const zip = path.join(OUT, `${base}.zip`);
  sh('/usr/bin/ditto', ['-c', '-k', '--sequesterRsrc', '--keepParent', app, zip]);
  const signature = crypto.sign(null, fs.readFileSync(zip), fs.readFileSync(KEY)).toString('base64');
  fs.writeFileSync(`${zip}.sig`, signature + '\n');
  const stage = fs.mkdtempSync(path.join(os.tmpdir(), 'heon-dmg-'));
  sh('/usr/bin/ditto', [app, path.join(stage, appName)]);
  fs.symlinkSync('/Applications', path.join(stage, 'Applications'));
  // un seul .dmg, à nom fixe : le bouton « Télécharger » du dépôt pointe toujours vers
  // releases/latest/download/Heon-arm64.dmg (la mise à jour, elle, utilise le .zip versionné)
  const dmg = path.join(OUT, `Heon-${arch}.dmg`);
  sh('/usr/bin/hdiutil', ['create', '-volname', 'Héon', '-srcfolder', stage, '-ov', '-format', 'UDZO', dmg]);
  fs.rmSync(stage, { recursive: true, force: true });

  step('Publication sur GitHub (installeurs seulement)');
  const notes =
    notesArg ||
    `Héon ${version}\n\n**Installer** : télécharge \`Heon-${arch}.dmg\`, ouvre-le et glisse Héon dans Applications (voir le mode d’emploi du dépôt pour le premier lancement).\nLes versions déjà installées se mettent à jour toutes seules.`;
  // connexion lente : GitHub coupe parfois l'envoi (HTTP 408) — jusqu'à 3 essais
  for (let attempt = 1; ; attempt++) {
    try {
      sh('gh', ['release', 'create', `v${version}`, '--repo', PUBLIC_REPO, '--title', `Héon ${version}`, '--notes', notes, dmg, zip, `${zip}.sig`]);
      break;
    } catch (e) {
      if (attempt >= 3) throw e;
      console.warn(`  envoi interrompu (essai ${attempt}/3), nouvel essai…`);
      try {
        shOut('gh', ['release', 'delete', `v${version}`, '--repo', PUBLIC_REPO, '--yes', '--cleanup-tag']);
      } catch (_) {
        /* rien à nettoyer */
      }
    }
  }

  step('Code : commit + tag sur le dépôt privé');
  try {
    shOut('git', ['rev-parse', '--is-inside-work-tree']);
    sh('git', ['add', '-A']);
    sh('git', ['commit', '-m', `Version ${version}\n\nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`]);
    sh('git', ['tag', `v${version}`]);
    sh('git', ['push', '--follow-tags']);
  } catch (e) {
    console.warn('  (code non poussé :', String(e.message).split('\n')[0], ')');
  }

  // Ta propre copie (/Applications) suit le canal local : elle se met à jour depuis dist.noindex/,
  // pas depuis GitHub. Sans cette étape, elle resterait sur l'ancienne version.
  step('Ta copie : compilation locale dans dist.noindex/ (proposée par la mise à jour de Héon)');
  try {
    sh('npm', ['run', 'dist', '--silent']);
    console.log('  ✓ Héon te proposera de redémarrer pour passer en ' + version);
  } catch (e) {
    console.warn('  (compilation locale ratée, la version publique est bien en ligne — relance `npm run dist` :', String(e.message).split('\n')[0], ')');
  }
  console.log(`\n✓ Héon ${version} publiée : https://github.com/${PUBLIC_REPO}/releases/tag/v${version}`);
}

try {
  main();
} catch (e) {
  console.error('\n✗', e.message);
  process.exit(1);
}
