#!/usr/bin/env node
// Publie une nouvelle version publique de Héon.
//   npm run release                       → version suivante (0.2.0 → 0.2.1)
//   npm run release -- minor "Nouveautés…" → 0.2.1 → 0.3.0, avec ces notes
//   npm run release -- 1.0.0               → version précise
// Héon est en Swift (WebKit) : la compilation passe par scripts/build.sh.
// Étapes : version ↑ → tests (swift test) → compilation publique (signature anonyme, sans e-mail ni chemin local) →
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
// signature Apple facultative : ~/.config/heon/apple.env (voir build/apple.env.example)
function appleEnv() {
  const f = process.env.HEON_APPLE_ENV || path.join(os.homedir(), '.config', 'heon', 'apple.env');
  if (!fs.existsSync(f)) return {};
  const out = {};
  for (const line of fs.readFileSync(f, 'utf8').split('\n')) {
    const m = line.match(/^\s*(HEON_[A-Z_]+)=["']?(.*?)["']?\s*$/);
    if (m) out[m[1]] = m[2].replace(/\$HOME/g, os.homedir());
  }
  return out;
}
const APPLE = appleEnv();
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
  // garde-fou : on ne publie que depuis master, sans modifications en cours (sinon une branche d'essai
  // — ex. « chromium » — partirait chez tout le monde)
  const branch = shOut('git', ['branch', '--show-current']).trim();
  if (branch !== 'master') throw new Error(`Publication refusée : branche « ${branch} » (seulement depuis master).`);
  if (shOut('git', ['status', '--porcelain', '--untracked-files=no']).trim()) throw new Error('Publication refusée : modifications non commitées.');

  const pkgFile = path.join(ROOT, 'package.json');
  const pkg = JSON.parse(fs.readFileSync(pkgFile, 'utf8'));
  const version = bump(pkg.version, how);
  const arch = process.arch === 'arm64' ? 'arm64' : 'x64';
  const base = `Heon-${version}-${arch}`;

  // tests avant de toucher à quoi que ce soit : un échec n'abîme rien
  step('Tests');
  sh('npm', ['test', '--silent']);
  // HEON_TEST=<nom> : seulement le scénario de la fonction modifiée (ex. pip) ; HEON_TEST=all : tout (≈ 4 min) ;
  // HEON_TEST=none : pas d'auto-test d'interface. Sans HEON_TEST : tout.
  const only = process.env.HEON_TEST || 'all';
  if (only !== 'none') {
    step(only === 'all' ? 'Auto-test complet de l’interface' : `Auto-test ciblé : ${only}`);
    sh(path.join(ROOT, 'scripts', 'selftest.sh'), only === 'all' ? [] : [only]);
  }

  step(`Version ${pkg.version} → ${version}`);
  pkg.version = version;
  fs.writeFileSync(pkgFile, JSON.stringify(pkg, null, 2) + '\n');

  step(APPLE.HEON_DEVID ? 'Compilation de la version publique (Developer ID)' : 'Compilation de la version publique (signature anonyme)');
  fs.rmSync(OUT, { recursive: true, force: true });
  sh('scripts/build.sh', ['--public', OUT], { env: { ...process.env, HEON_REPO: PUBLIC_REPO } });
  const appName = 'Heon.app';
  const app = path.join(OUT, appName);
  let info = '';
  try {
    info = execFileSync('/usr/bin/codesign', ['-dv', '--verbose=2', app], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  } catch (e) {
    info = String(e.stderr || '');
  }
  if (APPLE.HEON_DEVID) {
    // mode Apple choisi : seule l'identité Developer ID est permise (jamais un certificat personnel ni un e-mail)
    if (/@/.test(info) || !info.includes(`Authority=${APPLE.HEON_DEVID}`)) throw new Error('Signature inattendue (pas le Developer ID) : arrêt.');
  } else if (/@|Authority=/.test(info)) throw new Error('La signature contient une identité : arrêt.');
  const build = JSON.parse(fs.readFileSync(path.join(app, 'Contents', 'Resources', 'arco-build.json'), 'utf8'));
  if (build.source || build.channel !== 'github') throw new Error('arco-build.json contient un chemin local : arrêt.');
  if (/\/Users\//.test(fs.readFileSync(path.join(app, 'Contents', 'MacOS', 'Heon')).toString('latin1')))
    console.log('  (note : chemins de compilation dans le binaire — pas d’e-mail)');

  step('Vérification : l’app démarre');
  {
    const { spawnSync } = require('child_process');
    // Démarre l'app 8 s. Un plantage (signal, code ≠ 0) arrête tout. Si une autre instance tourne déjà,
    // celle-ci lui passe la main et quitte avec le code 0 : c'est aussi un démarrage réussi.
    const exe = path.join(app, 'Contents', 'MacOS', 'Heon');
    const tmpData = fs.mkdtempSync(path.join(os.tmpdir(), 'heon-check-'));
    const r = spawnSync('/bin/sh', ['-c', `"${exe}" >/dev/null 2>&1 & P=$!; sleep 8; if kill -0 $P 2>/dev/null; then kill $P; exit 0; fi; wait $P; exit $?`], { env: { ...process.env, HEON_DATA_DIR: tmpData } });
    fs.rmSync(tmpData, { recursive: true, force: true });
    if (r.status !== 0) throw new Error(`L’app plante au démarrage (code ${r.status}) : rien n’est publié.`);
    console.log('  ✓ démarre correctement');
  }

  if (APPLE.HEON_DEVID && APPLE.HEON_NOTARY) {
    step('Notarisation Apple (quelques minutes)');
    const nz = path.join(OUT, 'notarize.zip');
    sh('/usr/bin/ditto', ['-c', '-k', '--keepParent', app, nz]);
    sh('/usr/bin/xcrun', ['notarytool', 'submit', nz, '--keychain-profile', APPLE.HEON_NOTARY, '--wait']);
    sh('/usr/bin/xcrun', ['stapler', 'staple', app]);
    fs.rmSync(nz, { force: true });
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
  if (APPLE.HEON_DEVID && APPLE.HEON_NOTARY) {
    // l'image disque aussi : ouverte sans alerte depuis le téléchargement
    sh('/usr/bin/codesign', ['--force', '--sign', APPLE.HEON_DEVID, '--timestamp', dmg]);
    sh('/usr/bin/xcrun', ['notarytool', 'submit', dmg, '--keychain-profile', APPLE.HEON_NOTARY, '--wait']);
    sh('/usr/bin/xcrun', ['stapler', 'staple', dmg]);
  }

  step('Publication sur GitHub (installeurs seulement)');
  const notes =
    notesArg ||
    `Héon ${version}\n\n**Installer** : télécharge \`Heon-${arch}.dmg\`, ouvre-le et glisse Héon dans Applications (voir le mode d’emploi du dépôt pour le premier lancement).\nLes versions déjà installées se mettent à jour toutes seules.`;
  // connexion lente : GitHub coupe parfois l'envoi (HTTP 408) — jusqu'à 3 essais
  let existed = false;
  try { shOut('gh', ['release', 'view', `v${version}`, '--repo', PUBLIC_REPO]); existed = true; } catch (_) { /* nouvelle version */ }
  if (existed) throw new Error(`v${version} existe déjà sur ${PUBLIC_REPO} : publication arrêtée.`);
  for (let attempt = 1; ; attempt++) {
    try {
      sh('gh', ['release', 'create', `v${version}`, '--repo', PUBLIC_REPO, '--title', `Héon ${version}`, '--notes', notes, dmg, zip, `${zip}.sig`]);
      break;
    } catch (e) {
      if (attempt >= 3) throw e;
      // version déjà publiée : on s'arrête (ne jamais supprimer une release existante)
      if (attempt === 1 && existed) throw new Error(`v${version} existe déjà sur ${PUBLIC_REPO} : publication arrêtée.`);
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
    sh('git', ['push']);
    sh('git', ['push', 'origin', `v${version}`]); // tag léger : --follow-tags ne l'enverrait pas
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
