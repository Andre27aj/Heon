// Héon — surveillance du moteur (process principal)
// Une fois par jour, Héon compare sa version d'Electron à la liste officielle des versions. Si une
// version de correction est sortie, ou si la branche n'est plus maintenue, une alerte s'affiche
// (copie compilée sur ce Mac seulement : c'est là que l'on peut recompiler).
const { T } = require('./i18n.js');
const { app, ipcMain, net, Notification } = require('electron');
const path = require('path');
const fs = require('fs');
const status = require('./engine-status.js');

let isUi = () => false;
let broadcast = () => {};
let last = null;
let dataFile = null;

const readState = () => {
  try {
    return JSON.parse(fs.readFileSync(dataFile, 'utf8'));
  } catch (_) {
    return {};
  }
};
const writeState = (s) => {
  try {
    fs.writeFileSync(dataFile, JSON.stringify(s));
  } catch (_) {
    /* pas grave */
  }
};

async function check() {
  try {
    const r = await net.fetch(status.FEED, { cache: 'no-store' });
    if (!r.ok) throw new Error(T('HTTP ') + r.status);
    last = status.analyze(await r.json(), process.versions.electron);
  } catch (e) {
    console.warn('engine: check failed', e.message);
    return last;
  }
  if (!last) return null;
  last.checkedAt = Date.now();
  last.text = status.describe(last);
  broadcast('engine:status', last);
  // notification système une seule fois par version cible
  const st = readState();
  const key = `${last.level}:${last.target}`;
  if (last.level !== 'ok' && st.notified !== key) {
    st.notified = key;
    writeState(st);
    try {
      if (Notification.isSupported())
        new Notification({
          title: last.level === 'unsupported' ? T('Héon : moteur plus maintenu') : T('Héon : correctif de sécurité du moteur'),
          body: T`${last.text} Recompile avec « npm run engine -- update ».`,
        }).show();
    } catch (_) {
      /* notifications indisponibles */
    }
  }
  return last;
}

function init(opts) {
  isUi = opts.isUi;
  broadcast = opts.broadcast;
  dataFile = path.join(opts.userData, 'engine-status.json');
  ipcMain.handle('engine:status', (e, refresh) => (isUi(e) ? (refresh || !last ? check() : last) : null));
  // la version publique ne peut pas se recompiler elle-même : l'alerte est pour la copie du développeur
  if (opts.channel === 'github') return;
  setTimeout(check, 20e3).unref();
  setInterval(check, 12 * 3600e3).unref();
}

module.exports = { init, check };
