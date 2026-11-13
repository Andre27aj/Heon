// Arco — mises à jour (process principal)
// Arco est compilé sur ce Mac (npm run dist). Chaque compilation écrit arco-build.json dans l'app
// (build/after-pack.js). Arco installé surveille le dossier du projet : dès qu'une version plus récente
// y est compilée — et signée par le même certificat que lui — il propose de redémarrer pour l'installer.
const { app, ipcMain } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');
const { execFile, spawn } = require('child_process');

let isUi = () => false;
let broadcast = () => {};
let ready = null; // { app, builtAt, version }

const readInfo = (appPath) => {
  try {
    return JSON.parse(fs.readFileSync(path.join(appPath, 'Contents', 'Resources', 'arco-build.json'), 'utf8'));
  } catch (_) {
    return null;
  }
};
const bundlePath = () => path.resolve(process.execPath, '..', '..', '..'); // …/Arco.app
const ownInfo = () => readInfo(bundlePath());

function codesignInfo(appPath) {
  return new Promise((resolve) => {
    execFile('/usr/bin/codesign', ['-dv', '--verbose=2', appPath], (err, _out, stderr) => {
      const team = /TeamIdentifier=(\S+)/.exec(stderr || '');
      const auth = /Authority=(.+)/.exec(stderr || '');
      resolve({ signed: !err && !!auth, team: team && team[1] !== 'not' ? team[1] : null, authority: auth ? auth[1].trim() : null });
    });
  });
}
const verify = (appPath) => new Promise((resolve) => execFile('/usr/bin/codesign', ['--verify', '--deep', '--strict', appPath], (err) => resolve(!err)));

async function check() {
  if (!app.isPackaged || process.platform !== 'darwin') return null;
  const own = ownInfo();
  if (!own || !own.source) return null;
  const candidate = path.join(own.source, 'dist', process.arch === 'arm64' ? 'mac-arm64' : 'mac', 'Arco.app');
  const info = readInfo(candidate);
  if (!info || !(info.builtAt > own.builtAt) || path.resolve(candidate) === bundlePath()) return null;
  // même signataire que l'app installée, et signature intacte
  const [mine, theirs] = await Promise.all([codesignInfo(bundlePath()), codesignInfo(candidate)]);
  if (mine.signed) {
    if (!theirs.signed || theirs.authority !== mine.authority || theirs.team !== mine.team || !(await verify(candidate))) {
      console.warn('updater: signature de la nouvelle version refusée');
      return null;
    }
  }
  ready = { app: candidate, builtAt: info.builtAt, version: info.version };
  broadcast('update:ready', { builtAt: info.builtAt, version: info.version });
  return ready;
}

// Remplace l'app après la fermeture d'Arco, puis la relance (script détaché)
function apply() {
  if (!ready) return false;
  const dest = bundlePath();
  const staging = `${dest}.update`;
  const backup = path.join(os.tmpdir(), `Arco-ancienne-${Date.now()}.app`);
  const script = `
while kill -0 ${process.pid} 2>/dev/null; do sleep 0.3; done
rm -rf "${staging}"
/usr/bin/ditto "${ready.app}" "${staging}" || exit 1
mv "${dest}" "${backup}" || exit 1
if mv "${staging}" "${dest}"; then
  /usr/bin/xattr -dr com.apple.quarantine "${dest}" 2>/dev/null
  /usr/bin/open "${dest}"
  rm -rf "${backup}"
else
  mv "${backup}" "${dest}"; /usr/bin/open "${dest}"
fi
`;
  const child = spawn('/bin/sh', ['-c', script], { detached: true, stdio: 'ignore' });
  child.unref();
  setTimeout(() => app.quit(), 100);
  return true;
}

function init(opts) {
  isUi = opts.isUi;
  broadcast = opts.broadcast;
  ipcMain.handle('update:check', (e) => (isUi(e) ? check().then((r) => (r ? { builtAt: r.builtAt } : null)) : null));
  ipcMain.handle('update:apply', (e) => (isUi(e) ? apply() : false));
  ipcMain.handle('update:info', (e) => (isUi(e) ? { own: ownInfo(), packaged: app.isPackaged } : null));
  setTimeout(check, 15e3);
  setInterval(check, 10 * 60e3).unref();
}

module.exports = { init, check };
