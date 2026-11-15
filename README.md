# Héon

Un navigateur à la Arc, pour quand Arc ferme (22 décembre 2026). **Natif macOS : Swift + WebKit**, sans dépendance.
L'app pèse ~6 Mo (contre ~250 Mo pour l'ancienne version Electron), démarre instantanément et consomme bien moins de mémoire.

> La version Electron (0.1 → 0.4.2) reste dans l'historique git : tag `electron-final`.
> Les données sont les mêmes (`~/Library/Application Support/Arco` : `state.json`, `history.json`, `passwords.json`…) :
> passer de l'une à l'autre ne perd rien. Les cookies de Chromium sont repris dans WebKit au premier lancement (tu restes connecté).

## Lancer / compiler

```bash
npm test          # = swift test (logique pure : état, import Arc, règles, bloqueur, ICS, synchro…)
npm run dist      # = scripts/build.sh → dist.noindex/mac-arm64/Heon.app (ta copie, signée avec ton certificat)
npm start         # compile puis ouvre l'app
```

Xcode (ou ses outils en ligne de commande) suffit : pas de Node à l'exécution, pas d'`npm install`.
`HEON_DATA_DIR=/un/dossier` lance Héon sur une copie des données (tests) ; `HEON_DEBUG=1` affiche les messages des pages.

## Structure

| Dossier | Rôle |
|---|---|
| `Sources/HeonCore/` | Logique pure, testée : modèle (même JSON qu'avant), actions sur l'arbre (épinglés, dossiers, favoris), import Arc / Chrome / Safari, recherche floue et autocomplétion, règles par site, conversion des listes du bloqueur en règles WebKit, flux RSS / Atom, agenda ICS (récurrences), fusion de synchro, raccourcis |
| `Sources/Heon/` | L'app : `AppDelegate` (menus, actions, liens externes, `heon://`, veille), `Store` (état unique + actions), `WebEngine` (une WKWebView par onglet, profils, navigation, pont avec les pages), `BrowserWindow` + `Sidebar` + `ContentViews` + `CommandBar` (interface SwiftUI / AppKit), `Panels` (réglages…), `Features` (capture, lecture, Peek, Little Héon, sons…), `Services` (import, synchro, IA, dossiers vivants, agenda, mises à jour), `Blocker`, `Passwords`, `Downloads`, `Extensions`, `Scripting` (AppleScript) |
| `Sources/HeonCLI/` | L'outil `heon` (ouvre des liens / recherches / espaces via `heon://`) |
| `Resources/` | `page.js` (addons dans les pages, monde isolé WebKit), `site-rules.json`, `en.json` (anglais), `Heon.sdef`, `Readability.js` |

Architecture inspirée de TCA (comme Arc) : un seul état (`BrowserState`), modifié par des actions nommées (`moveTab`, `togglePin`, `archive`…), l'interface ne fait que le rendre.

## Ce qu'il y a

- **Sidebar verticale** teintée par l'espace (couleur, dégradé fixe ou animé, fond image / GIF / vidéo, flou, assombrissement ; texte clair, sombre, auto ou **comme macOS**), redimensionnable, masquable (⌘S)
- **Espaces** (balayage à deux doigts sur la sidebar, ⌥⌘←/→, ⌃1…9), **favoris**, **onglets épinglés** avec **dossiers**, **onglets du jour** archivés automatiquement (bouton « Effacer » avec annulation)
- **Groupes d'onglets** dans les onglets du jour, **onglets renommés** (double-clic), **titres propres** automatiques (`site-rules.json` : « Ma vidéo » au lieu de « (3) Ma vidéo - YouTube »)
- **Barre de commande** ⌘T : onglets, historique dédoublonné, archive, actions (« > »), autocomplétion
- **Centre de contrôle du site** (bouton à gauche de l'adresse) : bloqueur, mode sombre, zoom, Boost, permissions, capture, partage, effacer les données du site
- **Lueur de chargement** à la couleur de l'espace, **page « onglet planté »** avec Recharger
- **Sélecteur ⌃Tab** avec aperçus, **split view**, **Peek** (⇧ clic), **Little Héon** (liens des autres apps) et règles « tel site → tel espace »
- **⌘ clic** : nouvel onglet en arrière-plan, médias en attente jusqu'à l'affichage
- **Veille** des onglets inactifs (jamais pour messageries, musique, agendas : `site-rules.json` + tes sites), délestage quand la mémoire manque
- **Image dans l'image automatique** réglée par site (jamais pour les appels visio)
- **Bloqueur** dans le moteur (WKContentRuleList) : pubs, traqueurs, **bandeaux de cookies**, listes régionales (**liste FR** cochée d'office en français), téléchargées depuis leurs sources officielles
- **Sécurité** : HTTPS uniquement, liens nettoyés, anti-hameçonnage (WebKit + phishing-filter / URLhaus), permissions site par site, téléchargements en quarantaine
- **Mots de passe** : même chiffrement qu'avant (clé « Arco Safe Storage » du trousseau), remplissage, mot de passe fort, Touch ID, import / export CSV
- **Mode lecture**, **mode sombre des sites**, **capture d'écran** (zone, page, page entière), **traduction**, **zoom par site**, **lecteur** dans la sidebar
- **Bibliothèque** (⌘Y) : archive, historique, captures, téléchargements au même endroit
- **Dossiers vivants** : pull requests GitHub, flux RSS, chaîne YouTube
- **Agenda en direct** : prochaine réunion en bas de la sidebar avec « Rejoindre » (lien ICS privé, sans compte)
- **Synchro iCloud chiffrée** (AES-GCM, phrase secrète) entre tes Macs, sans serveur
- **IA facultative** (clé Anthropic dans le trousseau) : ranger / renommer les onglets, résumer une page, questions dans ⌘T. Rien n'est envoyé sans activation
- **Extensions** WebExtension (macOS 15.4+), installation depuis le Chrome Web Store
- **AppleScript**, **`heon://`** et l'outil **`heon`** : `heon https://exemple.com --space Travail`
- **Sons** de l'interface (synthétisés), **astuces de raccourcis**, **page de bienvenue**, raccourcis personnalisables (`shortcuts.json`), français / anglais
- **Handoff**, Partager, impression, PDF, plusieurs fenêtres, fenêtre et espace privés, profil séparé par espace

## Raccourcis

| | |
|---|---|
| ⌘T / ⌘L | Barre de commande / modifier l'adresse |
| ⌘W / ⇧⌘T | Fermer / rouvrir |
| ⌘D | Épingler / désépingler |
| ⌘S | Sidebar |
| ⌃⇧= | Split view |
| ⌃Tab (⌃ tenu) | Sélecteur d'onglets avec aperçus |
| ⌥⌘↑/↓, ⌘1…9 | Onglets |
| ⌥⌘←/→, ⌃1…9 | Espaces |
| ⌘Y | Bibliothèque |
| ⇧⌘A | Addons et sécurité |
| ⇧⌘P / ⇧⌘N | Espace privé / fenêtre privée |
| ⌥⌘P | Mots de passe |
| ⌥⌘R | Mode lecture |
| ⌥⌘D | Mode sombre pour ce site |
| ⇧⌘2 | Capture d'écran |
| ⇧⌘C | Copier le lien |
| ⇧⌘⌫ | Effacer les données de navigation |
| ⌥⌘L | Téléchargements |
| ⌥⌘T | Traduire |
| ⇧ clic / ⌘ clic | Peek / onglet en arrière-plan |

## Publier une version

Deux dépôts : **Heon** (privé, ce code) et **heon-versions** (public : installeurs + mode d'emploi).

```bash
npm run release -- 1.0.1 "Notes…"
```

`scripts/release.js` : version ↑ → `swift test` → `scripts/build.sh --public` (signature anonyme : ni identité ni e-mail, chemins du Mac retirés du binaire) → vérifie que l'app démarre (sur un dossier de données vide) → `.zip` signé Ed25519 avec `~/.config/heon/release-key.pem` (**à garder, jamais sur GitHub**) + `Heon-arm64.dmg` → release sur heon-versions → commit + tag poussés ici → recompile ta copie (`dist.noindex/`).

Les Héon installés (y compris les anciennes versions Electron) lisent `Contents/Resources/arco-build.json`, vérifient la signature Ed25519 et la signature de code, puis proposent « Redémarrer ».
