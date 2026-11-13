// Hook electron-builder (afterPack), exécuté avant la signature de code :
// 1. écrit Resources/arco-build.json (date de compilation + dossier source) pour les mises à jour
//    (src/updater.js : l'Arco installé repère une version plus récente compilée ici) ;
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
  const info = { builtAt: Date.now(), version: context.packager.appInfo.version, source: context.packager.projectDir };
  fs.writeFileSync(path.join(resources, 'arco-build.json'), JSON.stringify(info));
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
