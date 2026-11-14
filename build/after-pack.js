// Hook electron-builder (afterPack), exécuté avant la signature de code :
// 1. écrit Resources/arco-build.json (date de compilation + dossier source) pour les mises à jour
//    (src/updater.js : l'Héon installé repère une version plus récente compilée ici) ;
// 2. signature VMP de castlabs pour Widevine (Netflix & co), seulement si l'Electron castlabs est
//    installé et l'outil castlabs-evs configuré :
//      python3 -m pip install --upgrade castlabs-evs
//      python3 -m castlabs_evs.account signup     (compte gratuit, une seule fois)
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

exports.default = async function afterPack(context) {
  const appName = `${context.packager.appInfo.productFilename}.app`;
  const resources = path.join(context.appOutDir, appName, 'Contents', 'Resources');
  // canal « github » (version publique, scripts/release.js) : aucun chemin ni nom d'utilisateur dans l'app
  const github = process.env.HEON_CHANNEL === 'github';
  const info = github
    ? { builtAt: Date.now(), version: context.packager.appInfo.version, channel: 'github', repo: process.env.HEON_REPO || 'Andre27aj/heon-versions' }
    : { builtAt: Date.now(), version: context.packager.appInfo.version, channel: 'local', source: context.packager.projectDir };
  fs.writeFileSync(path.join(resources, 'arco-build.json'), JSON.stringify(info));

  // Nom affiché « Héon » (Finder, Dock, Spotlight, barre de menus). Le nom technique du paquet reste
  // « Heon » sans accent : un accent dans le nom du produit fait planter Electron au démarrage
  // (il ne retrouve plus ses sous-programmes « … Helper »).
  const strings = '"CFBundleDisplayName" = "Héon";\n"CFBundleName" = "Héon";\n';
  for (const lang of ['fr', 'en', 'Base']) {
    const dir = path.join(resources, `${lang}.lproj`);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'InfoPlist.strings'), strings, 'utf8');
  }
  console.log(`  • arco-build.json écrit (${new Date(info.builtAt).toLocaleString('fr-FR')})`);

  const electronVersion = require('electron/package.json').version || '';
  if (!/wvcus/.test(electronVersion)) return; // Electron standard : pas de Widevine, rien à signer
  try {
    execFileSync('python3', ['-c', 'import castlabs_evs'], { stdio: 'ignore' });
  } catch (_) {
    console.log('  • VMP : castlabs-evs non installé, signature ignorée (Netflix refusera la lecture)');
    return;
  }
  try {
    execFileSync('python3', ['-m', 'castlabs_evs.vmp', 'sign-pkg', context.appOutDir], { stdio: 'inherit' });
    console.log('  • VMP : application signée pour Widevine');
  } catch (e) {
    console.log('  • VMP : signature impossible (compte castlabs configuré ?) —', e.message);
  }
};
