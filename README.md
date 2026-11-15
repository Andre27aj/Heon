# Héon

Un navigateur à la Arc, pour quand Arc ferme (22 décembre 2026). Electron + Chromium ; une seule dépendance runtime (le bloqueur de pubs Ghostery).

## Lancer

```bash
npm install
npm start
```

Version `.app` (pour la mettre dans /Applications et en faire ton navigateur par défaut) :

```bash
npm run dist          # → dist.noindex/mac-arm64/Héon.app (ta copie, signée avec ton certificat ; « .noindex » : invisible pour Spotlight / Alfred)
```

## Ce qu'il y a

- **Sidebar verticale** teintée par la couleur de l'espace, redimensionnable, masquable (⌘S) avec apparition au bord gauche
- **Espaces** : nom, emoji, couleur ; swipe horizontal sur la sidebar ou ⌥⌘←/→, ⌃1…9
- **Langue** : français ou anglais (Réglages › Langue ; « Automatique » suit la langue du Mac). Les textes passent par `T('…')` / `` T`…` `` et le dictionnaire `src/i18n.js` (français → anglais) ; `src/addons/page.js` a son mini-dictionnaire (il tourne dans le bac à sable des pages)
- **Raccourcis personnalisables** (Réglages › Raccourcis clavier) : enregistrés dans `userData/shortcuts.json` ; un raccourci déjà pris est retiré de l'autre commande
- **Zoom mémorisé par site** (sauf en navigation privée) ; **lecteur dans la barre latérale** pour la musique / vidéo d'un autre onglet (commandes Media Session du site, ou les éléments vidéo/audio)
- **Apparence de l'espace** (double-clic sur l'espace, ou ⌘T › « Apparence ») : couleur, dégradé fixe ou animé, intensité de la teinte, **fond d'écran** image, GIF ou vidéo (flou, assombrissement), texte clair / sombre / auto. Les fonds sont copiés dans `userData/backgrounds` ; une vidéo de fond ne tourne que quand la fenêtre est visible, et jamais avec « Réduire les animations »
- **Favoris** (grille en haut, partagés entre espaces), **onglets épinglés** avec **dossiers**, **onglets du jour**
- Onglet épinglé qui a dérivé de son URL → bouton ↺ pour y revenir ; ⌘W le met en veille au lieu de le fermer
- **Archivage auto** des onglets du jour inactifs (12 h par défaut, réglable) + bouton « Effacer » avec annulation
- **Barre de commande** (⌘T) : onglets ouverts, historique, archive, actions (`>` pour n'afficher que les actions)
- ⌘L pour modifier l'URL de l'onglet courant
- **Split view** (⌃⇧=, clic droit, ou glisser un onglet sur la moitié droite de la page)
- Glisser-déposer : réordonner, ranger dans un dossier, ajouter aux favoris, déplacer vers un autre espace (sur sa pastille)
- Recherche dans la page (⌘F), zoom, son coupé par onglet, mise en veille des onglets inactifs
- **Import Arc** : lit `~/Library/Application Support/Arc/StorableSidebar.json` (espaces, couleurs, emojis, dossiers, épinglés, favoris, onglets du jour) et en garde une copie
- Permissions par site (caméra, micro, position…) avec mémorisation, téléchargements dans ~/Téléchargements
- Extensions Chrome décompressées (support partiel d'Electron)
- **Profil séparé par espace** (option dans « Modifier l’espace ») : cookies, comptes et cache propres à l’espace, effacés si l’espace est supprimé
- **Espace privé** (⇧⌘P) : session en mémoire, ni historique, ni cookies, ni onglets gardés ; disparaît à sa fermeture ou en quittant Héon
- **Peek** : ⇧ clic sur un lien (ou clic droit → « Ouvrir dans Peek ») l'ouvre dans une fenêtre flottante ; Échap ferme, ⌘↩ ou « Ouvrir en onglet » le garde
- **Image dans l’image automatique** : la vidéo d'un onglet qu'on quitte continue en petite fenêtre, et revient quand on y retourne (désactivable dans Addons)
- **Mots de passe** (⌥⌘P) : proposition d'enregistrement à la connexion, remplissage au clic dans le champ, chiffrés avec le trousseau macOS (`safeStorage`), Touch ID pour afficher/copier, import CSV (Chrome, Safari, Firefox, Bitwarden, 1Password)
- **Mot de passe fort** : dans un champ « nouveau mot de passe » (inscription, changement), Héon propose un mot de passe façon Safari (`kidfu7-xyqTep-mophaz`), remplit les deux champs et l'enregistre aussitôt. Aussi dans la barre de commande (copié)
- **App Mots de passe d'Apple** : import (Fichier › Exporter tous les mots de passe… dans Mots de passe, puis « Importer depuis Mots de passe… » dans Héon) et export au format d'Apple pour les retrouver sur l'iPhone ; Héon propose ensuite de mettre le fichier en clair à la corbeille
- **Vitesse** : complétion dans la barre de commande (« you » → youtube.com), pré-rendu du site choisi quand tu le visites souvent (Entrée l'affiche déjà chargé), connexions ouvertes à l'avance (sites les plus visités au démarrage, suggestion choisie, lien survolé ou pressé), onglets en veille réveillés au survol dans la sidebar (son coupé jusqu'à l'affichage)
- **Mode lecture** (⌥⌘R, clic droit ou barre de commande) : l'article seul, en serif, avec taille du texte, police et thèmes Clair / Sépia / Gris / Nuit (Readability de Mozilla)
- **Boosts** : ton CSS / JS sur n'importe quel site (clic droit → « Booster ce site… », ou ⌘T). Le CSS s'applique tout de suite, le JS à chaque chargement
- **Import Chrome / Brave / Edge / Vivaldi / Safari** : favoris (dans un dossier épinglé) + historique. Safari demande « Accès complet au disque » pour Héon
- **PDF** dans les onglets (lecteur intégré de Chromium) et **impression** (⌘P)
- **Téléchargements** (⌥⌘L, bouton en bas de la sidebar) : progression, pause, reprise, ouvrir, afficher dans le Finder ; les programmes demandent une confirmation avant de s'ouvrir
- **Plusieurs fenêtres** (⌘N) : mêmes espaces et onglets, chaque fenêtre affiche ce qu'elle veut
- **Fenêtre de navigation privée** (⇧⌘N) : session en mémoire propre à la fenêtre ; ni historique, ni cookies, ni mots de passe, rien d'écrit sur le disque ; tout est effacé à la fermeture
- **Little Héon** : un lien cliqué dans une autre app (Mail, Discord…) s'ouvre dans une petite fenêtre rapide, puis « Ouvrir dans Héon » dans l'espace choisi. **Règles** : tel site → tel espace directement (Réglages › Liens des autres apps)
- **Traduire la page** (⌥⌘T ou clic droit), via Google Traduction
- **Extensions** (bouton 🧩 en haut de la sidebar) : leur fenêtre s'ouvre comme dans Chrome ; installation depuis le **Chrome Web Store** (on colle le lien), avec la liste des permissions demandées avant d'installer
- **Mises à jour** : `npm run dist` compile une nouvelle version ; l'Héon installé la repère, vérifie qu'elle est signée par le même certificat, et propose « Redémarrer » pour l'installer

## Addons

Panneau **Addons** : ⇧⌘A, la barre de commande (« Addons ») ou Réglages. Tout s'active/désactive à chaud.

- **Bloqueur de pubs et traqueurs** — moteur Ghostery avec EasyList + EasyPrivacy (mises à jour tous les 3 jours, cache dans `adblock-engine.bin`). Clic droit sur une page → le couper/réactiver pour ce site.
- **Vitesse des vidéos** — pastille au survol de n'importe quelle vidéo (y compris dans les lecteurs intégrés en iframe) : − / + par 0,25, préréglages 1× · 1,5× · 2× · 3×. Clavier : **S** plus lent, **D** plus rapide, **R** 1× ↔ dernière vitesse. Vitesse mémorisée par site.
- **YouTube sans miniatures** — titres seuls, sans aperçus au survol ni écrans de fin.
- **YouTube sans Shorts** — retirés de l'accueil, la recherche, le menu et les chaînes ; un lien `/shorts/…` s'ouvre en vidéo normale.
- **Voiranime+** — thème sombre, en-tête compact, grand lecteur 16:9, lecteur (myTV, VOE…) préféré retenu d'un épisode à l'autre, ⇧← / ⇧→ pour l'épisode précédent / suivant.

Code : `src/addons/main.js` (process principal : config, bloqueur, sessions) et `src/addons/page.js` (préchargé dans chaque page et iframe, en monde isolé, rien n'est exposé aux sites).

## Raccourcis

| | |
|---|---|
| ⌘T | Barre de commande / nouvel onglet |
| ⌘L | Modifier l'adresse |
| ⌘W / ⇧⌘T | Fermer / rouvrir |
| ⌘D | Épingler / désépingler |
| ⌘S | Sidebar |
| ⌃⇧= | Split view |
| ⌃Tab (Ctrl tenu) | Sélecteur d'onglets avec aperçus, du plus récent au plus ancien ; relâcher Ctrl y va, Échap annule. Un ⌃Tab rapide revient à l'onglet précédent |
| ⌥⌘↑/↓ | Onglet suivant / précédent |
| ⌘1…9 | Aller à l'onglet n |
| ⌥⌘←/→, ⌃1…9 | Espaces |
| ⌘Y | Archive et historique |
| ⇧⌘A | Addons |
| ⇧⌘P | Espace privé |
| ⌥⌘P | Mots de passe |
| ⌥⌘R | Mode lecture |
| ⌘P | Imprimer |
| ⇧ clic | Ouvrir le lien dans Peek |
| ⇧⌘C (ou le petit lien au bout de l'adresse) | Copier le lien de la page |
| ⌥⌘D | Mode sombre pour ce site (⌘T › « Mode sombre pour tous les sites » pour tout le web) |
| ⇧⌘2 | Capture d'écran : glisser pour une zone, ou page visible / page entière ; copiée, « Enregistrer » la met dans Téléchargements |
| ⇧⌘⌫ | Effacer les données de navigation (historique, cookies et données des sites, cache) sur une période |
| ⌘ clic (ou clic molette) | Ouvrir le lien dans un nouvel onglet en arrière-plan, même sur les sites qui gèrent leurs liens en JavaScript. Ses vidéos et sons attendent qu'on aille sur l'onglet |
| ⇧⌘ clic | Ouvrir le lien dans un nouvel onglet et y aller |
| ⌘N | Nouvelle fenêtre |
| ⇧⌘N | Fenêtre de navigation privée |
| ⌃⌘N | Nouvel espace |
| ⌥⌘L | Téléchargements |
| ⌥⌘T | Traduire la page |
| ⌘F, ⌘±, ⌘0 | Recherche, zoom |
| ⌥⌘I | DevTools de la page |

## Sécurité

- **App signée** avec le certificat Apple de développement, **hardened runtime**, et « fuses » Electron verrouillés : pas de mode Node (`ELECTRON_RUN_AS_NODE`), pas de `NODE_OPTIONS` ni d'inspecteur, code chargé uniquement depuis l'archive de l'app, intégrité de l'archive vérifiée, **cookies chiffrés** sur le disque (trousseau macOS)
- **Bac à sable Chromium partout** (`app.enableSandbox()`), isolation de contexte, aucun accès Node pour les pages ; l'interface n'expose qu'un pont limité, et chaque appel est vérifié côté process principal (il doit venir de l'interface de Héon, pas d'une page web)
- **HTTPS uniquement** (avertissement si un site ne le propose pas), **DNS chiffré** (Cloudflare, Quad9), **liens nettoyés** (paramètres de pistage retirés), **anti-hameçonnage / malware** (listes phishing-filter et URLhaus, mises à jour tous les 2 jours), bloqueur de pubs et traqueurs
- **Permissions** : demandées site par site, refusées par défaut, jamais pour un site en http ; périphériques USB/HID/série refusés ; une page web doit demander avant d'ouvrir une autre app
- **Téléchargements** mis en quarantaine macOS (Gatekeeper vérifie avant ouverture), confirmation avant d'ouvrir un programme
- **Mots de passe** chiffrés (trousseau), Touch ID pour les afficher, jamais proposés sur une autre origine que la leur ; Touch ID aussi avant un export
- **Mode lecture** : l'article est reconstruit balise par balise avec une liste blanche (ni script, ni style, ni attribut de la page ; liens et images en http(s) seulement)
- **Moteur surveillé** : Héon compare chaque jour sa version d'Electron/Chromium aux versions maintenues et prévient (notification + barre de commande › « État du moteur ») si un correctif sort ou si la branche n'est plus maintenue. `npm run engine` affiche l'état, `npm run engine -- update` met Electron à niveau, et `npm run release` refuse de publier sur un moteur en retard
- Réglages dans **Addons et sécurité** (⇧⌘A)

## Netflix, Disney+, Prime Video (Widevine)

L'Electron standard n'a pas Widevine. Pour l'activer :

```bash
npm run widevine          # remplace Electron par la version castlabs (même version majeure, + Widevine)
python3 -m pip install --upgrade castlabs-evs
python3 -m castlabs_evs.account signup   # compte gratuit castlabs, une seule fois
npm run dist              # signe l'app pour Widevine (VMP) automatiquement (build/after-pack.js)
```

Sans la signature VMP, Widevine fonctionne mais Netflix refuse la lecture.

## Publier une version (GitHub)

Deux dépôts : **heon** (privé, ce code) et **heon-versions** (public : installeurs + mode d’emploi, sans le code).

```bash
npm run release                          # 0.2.0 → 0.2.1
npm run release -- minor "Nouveautés…"   # 0.2.1 → 0.3.0 avec ces notes
```

Le script compile la version publique (signature anonyme : ni e-mail ni chemin local dans l’app), fabrique le `.dmg` (installation) et le `.zip` (mises à jour), signe le `.zip` avec la clé Ed25519 `~/.config/heon/release-key.pem` — **à garder, jamais sur GitHub** (sans elle, plus de mise à jour possible) —, publie la release sur heon-versions, puis pousse le code et le tag sur heon. Les Héon installés depuis GitHub vérifient cette signature avant d’installer une mise à jour.

Pour finir, il recompile ta copie locale dans `dist.noindex/` (`npm run dist`) : ton Héon dans Applications suit ce dossier, pas GitHub, et te propose donc la même version.

## Mettre le moteur à jour

```bash
npm run engine              # état : à jour / correctif disponible / branche plus maintenue
npm run engine -- update    # installe la version recommandée d'Electron + aligne Widevine + tests
npm start                   # vérifier
npm run dist                # ta copie seule, ou : npm run release (tout le monde, ta copie comprise)
```

## Données

`~/Library/Application Support/Arco/` : `state.json` (espaces, onglets), `history.json`, `permissions.json`, `addons.json` (addons activés, vitesses par site, sites sans bloqueur, boosts), `passwords.json` (chiffré), `engine-status.json`, `downloads.json`, `security-lists.json`, `extensions/` (installées depuis le Chrome Web Store), `adblock-engine.bin`, `arc-backup-StorableSidebar.json`. Les profils séparés sont dans `Partitions/space-…`.

## Limites connues

- Pas de synchro entre appareils, pas de gestionnaire de mots de passe (utilise celui de macOS / ton gestionnaire habituel).
- Connexion Google : sur `accounts.google.com` uniquement, Héon se présente comme Firefox (en-têtes + `navigator`) car Google bloque les navigateurs Electron ; ni bloqueur ni addon ne touchent cette page. Les clés d'accès (passkeys) ne sont pas gérées : choisir « Essayer une autre méthode » → mot de passe.
- Extensions : seules celles compatibles avec l'API d'extensions d'Electron fonctionnent (pas de popup de barre d'outils).

## Tests

```bash
npm test              # logique (arbre d'onglets, import Arc, URLs)
```
