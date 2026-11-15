// Héon — état du moteur (Electron / Chromium), logique pure partagée par l'app, scripts/engine.js et les tests.
// Electron ne corrige que les 3 dernières versions majeures stables : au-delà, plus aucun correctif de sécurité.
// Les versions de correction (x.y.Z) d'une branche maintenue embarquent presque toujours des correctifs Chromium.
'use strict';
  // traduction (src/i18n.js) : globale dans l'interface, require ailleurs
  const T = typeof HeonI18n !== 'undefined' ? HeonI18n.T : require('./i18n.js').T;

const FEED = 'https://releases.electronjs.org/releases.json';
const SUPPORTED_MAJORS = 3;

const parse = (v) => {
  const m = /^v?(\d+)\.(\d+)\.(\d+)$/.exec(String(v || '').trim());
  return m ? [+m[1], +m[2], +m[3]] : null;
};
const cmp = (a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2];

// releases : contenu de FEED (tableau { version, date, chrome, … }) ; current : version d'Electron utilisée
function analyze(releases, current, now = Date.now()) {
  const cur = parse(current);
  if (!cur || !Array.isArray(releases)) return null;
  const stable = releases
    .map((r) => ({ v: parse(r && r.version), date: r && r.date, chrome: r && r.chrome }))
    .filter((r) => r.v)
    .sort((a, b) => cmp(b.v, a.v));
  if (!stable.length) return null;
  const majors = [...new Set(stable.map((r) => r.v[0]))].slice(0, SUPPORTED_MAJORS);
  const supported = majors.includes(cur[0]);
  const latestSameMajor = stable.find((r) => r.v[0] === cur[0]) || null;
  const newest = stable[0];
  const currentRel = stable.find((r) => cmp(r.v, cur) === 0) || null;
  // versions de correction publiées depuis la nôtre, sur la même branche
  const behind = stable.filter((r) => r.v[0] === cur[0] && cmp(r.v, cur) > 0);
  const firstNewer = behind.length ? behind[behind.length - 1] : null;
  const lateDays = firstNewer && firstNewer.date ? Math.max(0, Math.floor((now - Date.parse(firstNewer.date)) / 864e5)) : 0;
  const fmt = (r) => (r ? r.v.join('.') : null);
  let level = 'ok';
  if (!supported) level = 'unsupported';
  else if (behind.length) level = 'patch';
  // cible : dernière correction de notre branche si elle est maintenue, sinon la version la plus récente
  const target = supported ? fmt(latestSameMajor) : fmt(newest);
  return {
    level,
    current: cur.join('.'),
    chrome: currentRel ? currentRel.chrome : null,
    supportedMajors: majors,
    latestSameMajor: fmt(latestSameMajor),
    newest: fmt(newest),
    newestChrome: newest.chrome || null,
    behind: behind.length,
    lateDays,
    target,
  };
}

function describe(s) {
  if (!s) return T('État du moteur inconnu (pas de connexion ?).');
  if (s.level === 'unsupported')
    return T`Electron ${s.current} n’est plus maintenu : plus aucun correctif de sécurité. Branches maintenues : ${s.supportedMajors.join(', ')}. Passe à Electron ${s.target}.`;
  if (s.level === 'patch')
    return T`Electron ${s.latestSameMajor} est sorti (${s.behind} correctif${s.behind > 1 ? 's' : ''} de retard${s.lateDays ? T`, depuis ${s.lateDays} j` : ''}). Ces versions contiennent en général des correctifs de sécurité de Chromium.`;
  return T`Electron ${s.current} est à jour (branches maintenues : ${s.supportedMajors.join(', ')}).`;
}

module.exports = { FEED, analyze, describe, parse };
