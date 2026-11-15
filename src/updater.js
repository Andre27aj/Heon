// Héon — mises à jour (process principal)
// Deux canaux, indiqués dans Resources/arco-build.json (écrit par build/after-pack.js) :
// - « local » (ta copie, compilée sur ce Mac par npm run dist) : Héon surveille le dossier du projet ;
//   une version plus récente compilée là — et signée par le même certificat — est proposée.
// - « github » (version publique) : Héon lit la dernière version publiée sur GitHub, télécharge le .zip,
//   vérifie sa signature Ed25519 (clé privée gardée hors de GitHub, sur le Mac du développeur) puis la
//   signature de code de l'app, et propose de redémarrer.
const { T } = require('./i18n.js');
const { app, ipcMain, net } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');
const crypto = require('crypto');
const { execFile, spawn } = require('child_process');

// Clé publique des versions officielles (la clé privée n'est jamais publiée)
const RELEASE_PUBLIC_KEY = `-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEAqHzaS4Rem+VvA3v6EhZzjDT7uCBTgh1xZoD1Dmf31eA=
-----END PUBLIC KEY-----`;

let isUi = () => false;
let broadcast = () => {};
let ready = null; // { app, version, builtAt, notes }
let checking = null;

const readInfo = (appPath) => {
  try {
    return JSON.parse(fs.readFileSync(path.join(appPath, 'Contents', 'Resources', 'arco-build.json'), 'utf8'));
  } catch (_) {
    return null;
  }
};
const bundlePath = () => path.resolve(process.execPath, '..', '..', '..'); // …/Héon.app
const ownInfo = () => readInfo(bundlePath());
const run = (cmd, args) => new Promise((resolve) => execFile(cmd, args, { maxBuffer: 1 << 26 }, (err, out, errOut) => resolve({ ok: !err, out: String(out || ''), err: String(errOut || '') })));

function codesignInfo(appPath) {
  return run('/usr/bin/codesign', ['-dv', '--verbose=2', appPath]).then(({ ok, err }) => {
    const team = /TeamIdentifier=(\S+)/.exec(err);
    const auth = /Authority=(.+)/.exec(err);
    return { ok, signed: ok && !!auth, team: team && team[1] !== 'not' ? team[1] : null, authority: auth ? auth[1].trim() : null };
  });
}
const verifyCode = (appPath) => run('/usr/bin/codesign', ['--verify', '--deep', '--strict', appPath]).then((r) => r.ok);

// « 1.2.10 » > « 1.2.9 »
function newer(a, b) {
  const pa = String(a).replace(/^v/, '').split('.').map(Number);
  const pb = String(b).replace(/^v/, '').split('.').map(Number);
  for (let i = 0; i < 3; i++) if ((pa[i] || 0) !== (pb[i] || 0)) return (pa[i] || 0) > (pb[i] || 0);
  return false;
}

// ---------- canal local ----------
async function checkLocal(own) {
  if (!own.source) return null;
  // dist.noindex (pas indexé par Spotlight / Alfred) ; « dist » reste un lien vers lui pour les anciennes versions
  const sub = process.arch === 'arm64' ? 'mac-arm64' : 'mac';
  const distDir = [path.join(own.source, 'dist.noindex', sub), path.join(own.source, 'dist', sub)].find((d) => fs.existsSync(d)) || path.join(own.source, 'dist.noindex', sub);
  let candidate = path.join(distDir, path.basename(bundlePath()));
  if (!fs.existsSync(candidate)) {
    const any = (fs.existsSync(distDir) ? fs.readdirSync(distDir) : []).find((n) => n.endsWith('.app'));
    if (!any) return null;
    candidate = path.join(distDir, any);
  }
  const info = readInfo(candidate);
  if (!info || !(info.builtAt > own.builtAt) || path.resolve(candidate) === bundlePath()) return null;
  const [mine, theirs] = await Promise.all([codesignInfo(bundlePath()), codesignInfo(candidate)]);
  if (mine.signed && (!theirs.signed || theirs.authority !== mine.authority || theirs.team !== mine.team || !(await verifyCode(candidate)))) {
    console.warn('updater: signature de la nouvelle version refusée');
    return null;
  }
  return { app: candidate, builtAt: info.builtAt, version: info.version };
}

// ---------- canal GitHub ----------
async function fetchBuffer(url) {
  const r = await net.fetch(url, { headers: { 'User-Agent': T('Heon-Updater'), Accept: 'application/octet-stream' } });
  if (!r.ok) throw new Error(`${r.status} ${url}`);
  return Buffer.from(await r.arrayBuffer());
}
async function checkGithub(own) {
  if (!/^[\w.-]+\/[\w.-]+$/.test(own.repo || '')) return null;
  const r = await net.fetch(`https://api.github.com/repos/${own.repo}/releases/latest`, { headers: { 'User-Agent': T('Heon-Updater'), Accept: 'application/vnd.github+json' } });
  if (!r.ok) return null;
  const rel = await r.json();
  const version = String(rel.tag_name || '').replace(/^v/, '');
  if (!version || !newer(version, app.getVersion())) return null;
  const arch = process.arch === 'arm64' ? 'arm64' : 'x64';
  const zipAsset = (rel.assets || []).find((a) => a.name === `Heon-${version}-${arch}.zip`);
  const sigAsset = (rel.assets || []).find((a) => a.name === `Heon-${version}-${arch}.zip.sig`);
  if (!zipAsset || !sigAsset) return null;
  const [zip, sig] = await Promise.all([fetchBuffer(zipAsset.browser_download_url), fetchBuffer(sigAsset.browser_download_url)]);
  // 1. signature Ed25519 du .zip : prouve que c'est une version officielle, même si GitHub était compromis
  if (!crypto.verify(null, zip, RELEASE_PUBLIC_KEY, Buffer.from(sig.toString('utf8').trim(), 'base64'))) {
    console.warn('updater: signature Ed25519 invalide, mise à jour refusée');
    return null;
  }
  // 2. décompression et vérification de la signature de code
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'heon-update-'));
  const zipFile = path.join(dir, 'update.zip');
  fs.writeFileSync(zipFile, zip);
  const ux = await run('/usr/bin/ditto', ['-x', '-k', zipFile, dir]);
  const appDir = fs.readdirSync(dir).find((n) => n.endsWith('.app'));
  if (!ux.ok || !appDir) return null;
  const candidate = path.join(dir, appDir);
  const info = readInfo(candidate);
  if (!info || info.version !== version || !(await verifyCode(candidate))) {
    console.warn('updater: application téléchargée invalide');
    return null;
  }
  return { app: candidate, version, builtAt: info.builtAt, notes: String(rel.body || '').slice(0, 2000) };
}

async function check() {
  if (!app.isPackaged || process.platform !== 'darwin') return null;
  if (ready) return ready;
  if (checking) return checking;
  const own = ownInfo();
  if (!own) return null;
  checking = (own.channel === 'github' ? checkGithub(own) : checkLocal(own))
    .then((r) => {
      if (r) {
        ready = r;
        broadcast('update:ready', { version: r.version, builtAt: r.builtAt, notes: r.notes || '' });
      }
      return r;
    })
    .catch((e) => {
      console.warn('updater:', e.message);
      return null;
    })
    .finally(() => (checking = null));
  return checking;
}

// Remplace l'app après la fermeture de Héon, puis la relance (script détaché)
function apply() {
  if (!ready) return false;
  const dest = bundlePath();
  const staging = `${dest}.update`;
  const backup = path.join(os.tmpdir(), `Heon-ancienne-${Date.now()}.app`);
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
  ipcMain.handle('update:check', (e) => (isUi(e) ? check().then((r) => (r ? { version: r.version, builtAt: r.builtAt } : null)) : null));
  ipcMain.handle('update:apply', (e) => (isUi(e) ? apply() : false));
  ipcMain.handle('update:info', (e) => (isUi(e) ? { own: ownInfo(), version: app.getVersion(), packaged: app.isPackaged } : null));
  setTimeout(check, 15e3);
  // GitHub : toutes les heures ; local : toutes les 10 minutes
  setInterval(check, (ownInfo() || {}).channel === 'github' ? 3600e3 : 10 * 60e3).unref();
}

const channel = () => (ownInfo() || {}).channel || (app.isPackaged ? 'local' : 'dev');

module.exports = { init, check, newer, channel, RELEASE_PUBLIC_KEY };
