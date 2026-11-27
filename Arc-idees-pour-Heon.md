# Ce qu'on peut reprendre d'Arc dans Héon

Analyse d'**Arc 1.173.1** (`/Applications/Arc.app`) faite le 15/11/2026.
Comparée avec le README de Héon (`~/Downloads/arco/README.md`).

**Méthode** : lecture des fichiers de l'app (ressources, réglages en JSON, dictionnaire AppleScript, Info.plist) et des textes contenus dans le binaire `Arc`.
Rien n'a été décompilé et Arc n'a pas été lancé.
Quand une ligne dit « vu », la preuve est dans un fichier précis (chemins en fin de document).
Quand elle dit « déduit », c'est une interprétation de noms ou de textes, pas un fonctionnement observé.

---

## 1. Comment Arc est construit

| Partie | Ce que c'est | Ce que Héon peut en tirer |
|---|---|---|
| `MacOS/Arc` (160 Mo, Swift) | L'interface native | — |
| `ArcCore.framework` (597 Mo) | Chromium intégré + `ADK` (leur couche autour du moteur, déduit) | Héon fait la même chose avec Electron |
| 144 modules `ARC_*.bundle` | **Un module par fonction** (barre de commande, Little Arc, Boosts, PiP, menus…) | Ranger `src/` en un dossier par fonction, comme `src/addons/` |
| Noms `…Reducer` / `…Feature` | Architecture **TCA** (Composable Architecture) : un état central, des actions, des « reducers » (déduit) | Un seul store dans le processus principal, des actions nommées (`tab:open`, `space:move`…), l'interface qui ne fait que rendre l'état. Héon a déjà `state:sync`, il faut aller jusqu'au bout |
| `web_content_behavior.json` | **Règles par site dans un fichier de données**, pas dans le code (vu) | Créer `src/site-rules.json` (voir §2) |
| LaunchDarkly | Fonctions activées à distance (feature flags, vu) | Pour Héon : un fichier de règles signé, téléchargé comme les listes du bloqueur |
| Firebase Firestore + CloudKit | Synchro (« Arc Sync is end-to-end encrypted », vu) | Voir §4, Synchro |
| Sentry + Datadog | Rapports de plantage et mesures | Option « envoyer les rapports de plantage », désactivée par défaut |
| Sparkle | Mises à jour | Héon a déjà son propre système signé Ed25519 ✓ |

---

## 2. Facile et utile : règles par site (vu dans `web_content_behavior.json`)

Arc a 5 listes de règles, chaque site étant repéré par une expression régulière (`urlRegex`).
On peut **reprendre le principe et le format**, mais il faut écrire nos propres règles.

### 2.1 Titres d'onglets propres (`tidyTitles`, 52 sites)
Pour chaque site, un nom court (`siteName`) et des règles du type « si l'URL a tel fragment, mettre tel titre ».
Exemple vu pour Gmail : `#inbox` → « Gmail », `#starred` → « Starred », `#sent` → « Sent », `#drafts` → « Drafts »…
Le même mécanisme existe pour Google Agenda, Docs, Sheets, Drive, Notion, Figma, Slack, LinkedIn, Wikipedia, Hacker News, Amazon, Google Search…

- **Dans Héon** : `src/tidy-titles.json` + une fonction `tidyTitle(url, title)` appelée au moment d'afficher le libellé dans la sidebar. Forme de règle : `match` (`fragmentEquals`, `pathPrefix`, `queryHas`…) → `title` (`always`, `stripSuffix`, `regex`).
- Le titre d'origine reste visible au survol.

### 2.2 Onglets à ne jamais mettre en veille (`keepaliveAllowList`, 21 sites)
Twitter, Slack, Gmail, Google Agenda, Notion, Dropbox, AWS, Spotify, Linear, Instagram, Messenger, Facebook, WhatsApp Web, Sentry, Figma, Google Docs, Outlook.
Ce sont des sites qui doivent rester actifs pour recevoir les messages et les notifications, ou garder la musique en route.

- **Dans Héon** : la mise en veille des onglets existe déjà. Il manque cette liste d'exceptions, à rendre réglable dans les Réglages.

### 2.3 Liste « ne pas suspendre » (`tabSuspensionBlocklist`)
Elle est séparée de la précédente et contient notamment Notion.
Arc distingue donc deux cas : garder l'onglet en vie, et ne jamais le décharger.

### 2.4 Image dans l'image réglée par site (`pipDisallowList`, `pipSiteConfigs`)
- **Pas de PiP automatique** sur Slack, Google (Meet) et Microsoft (Teams) : ce sont des appels, pas des vidéos.
- **Google Meet** : PiP sans bouton fermer (`disableCloseButton`).
- **YouTube** : PiP même si la vidéo est muette (`activatesWhenInaudible`).
- **Twitch** : sans lecture/pause ni avance (c'est du direct).
- **Spotify, Netflix** : sans avance ni barre de progression.
- **Dans Héon** : l'addon `autoPip` existe. Il suffit d'ajouter ces exceptions par site.

### 2.5 Barre de commande sans doublons (`command_bar_behavior.json`)
`dedupByTitleAndHostList` : pour Figma, Google Maps, Notion, Zoom, GitHub, Google Cloud Console…, l'historique est dédoublonné par **titre + domaine** plutôt que par URL.
Sur ces sites, l'URL change sans arrêt pour une même page, ce qui remplit l'historique de doublons.
- **Dans Héon** : dans le tri des résultats de ⌘T, regrouper par `host + title` pour ces domaines.

---

## 3. Bloqueur : le catalogue de listes d'Arc (vu dans `manifest.json`)

Arc propose 46 listes classées par type :

| Type | Listes |
|---|---|
| `generic` (pubs) | EasyList, AdGuard Ads, uBlock filters |
| `cookies` (bandeaux) | Cookie Monster, AdGuard Cookies |
| `privacy` (traqueurs) | EasyPrivacy, AdGuard Spyware, EasyList Social, AdGuard Social, Fanboy Third-Party |
| `regional` | ~35 pays, dont **fr** |

- **Dans Héon** (aujourd'hui EasyList + EasyPrivacy seulement) :
  - une page « Listes » dans Addons et sécurité, avec des cases à cocher par catégorie ;
  - **les bandeaux de cookies** : c'est le gain le plus visible ;
  - la **liste française** activée automatiquement si la langue est le français.
- Il faut télécharger les listes depuis leurs sources officielles (easylist.to, GitHub d'AdGuard). **Pas depuis le serveur miroir d'Arc/Dia.**

---

## 4. Fonctions qu'Arc a et que Héon n'a pas encore

Classées de la plus simple à la plus difficile. Le nom entre crochets est le module ou le type trouvé dans Arc.

### Facile
- **Thème de l'espace Clair / Sombre / Automatique** [`ARC_SpaceStyleEditor` : animations sun, moon, automatic]. Héon gère déjà la couleur du texte, il manque le mode suivant le système.
- **Indicateur de chargement « lueur »** [`ARC_GlowProgressLoadingIndicator`] : une lueur à la couleur de l'espace sur le bord de la page, au lieu d'une barre.
- **Page d'onglet planté** [`ARC_SadTab`] : une page maison avec « Recharger », sur l'événement `render-process-gone`.
- **Sons de l'interface** [`ARC_SoundEffects`, réglage « Play Arc sound effects »] : de petits sons pour une capture ou un événement, désactivables. **Utiliser nos propres sons.**
- **Apprentissage des raccourcis** [`KeyboardShortcutsEducationFeature`, déduit] : quand on fait à la souris une action qui a un raccourci, une bulle discrète l'indique.
- **Schéma d'URL de l'app** [Info.plist : `arcBrowser://`, vu] : `heon://` pour ouvrir un onglet dans un espace depuis Raccourcis, Raycast ou un script.
- **Page d'accueil** [`ARC_WelcomeToArcFeature`, `WelcomeTabFeature`] : un premier lancement qui montre les raccourcis principaux et propose l'import.

### Moyen
- **Centre de contrôle du site** [`ARC_SiteControlCenter`, vu : sections Boosts, Capture, Copier l'URL, Nouveau Boost] : un seul panneau ouvert depuis la barre d'URL, qui regroupe les permissions, le bloqueur pour ce site, les Boosts, la capture, la copie du lien et le zoom. Héon a toutes ces pièces, mais éparpillées.
- **Capture d'écran** [`ARC_Capture`, vu : « Capture a portion of this page », « Capture Full Page », « Capture in Portrait Mode »] : une zone ou la page entière. Electron : `webContents.capturePage()` pour une zone, et `Page.captureScreenshot` avec `captureBeyondViewport` (via `webContents.debugger`) pour la page entière.
- **Page « Bibliothèque »** [`ARC_HomeButton` : archive, captures, espaces, easels, téléchargements, Boosts] : un seul endroit pour l'archive, les captures, les téléchargements et les Boosts.
- **Groupes d'onglets** [`TabGroupsFeature`, vu : « Tab group header », « Tab group of miscellaneous tabs »] : des en-têtes de groupe dans les onglets du jour.
- **Renommer les onglets et les téléchargements** [`DownloadNamingFeature`, `AIRenameTabsFeature`, vu : « Auto-Renamed Tabs and Downloads »] : version simple avec des règles (§2.1), version IA en option (voir plus bas).
- **Dossiers vivants** [`LiveFoldersFeature`, vu : « GitHub automatic live folder », « Pull Request Update Failed »] : un dossier de la sidebar qui se remplit tout seul.
  - Pour Héon : les **pull requests GitHub** (API GitHub avec un jeton de l'utilisateur), les **flux RSS**, une **chaîne YouTube**.
- **Aperçus au survol des apps épinglées** [vu : aperçus Gmail, Outlook, Google Agenda, Notion, Figma, Linear, Confluence] : Arc passe par les API de chaque service avec une connexion OAuth. Pour Héon, plus simple : une petite webview d'aperçu de l'onglet épinglé au survol, sans API.
- **Agenda en direct** [`LiveCalendar`, vu : « Connect Calendar », « Disable Live Calendar »] : la prochaine réunion en bas de la sidebar avec un bouton « Rejoindre ». Le plus simple est un lien **ICS** privé (Google ou iCloud), sans OAuth.
- **Lecteur réduit** [`MiniPlayerFeature`] : Héon a déjà le lecteur dans la sidebar ✓. À comparer pour les finitions.
- **Commandes AppleScript** [`Arc.sdef`, vu] : objets `application`, `window` (onglet actif, espace actif, mode privé), `tab` (titre, URL, chargement en cours), `space` ; commandes `make`, `close`, `select`, `go back`, `go forward`, `reload`, `stop`, `execute` (JavaScript), `focus`.
  - C'est difficile en Electron : AppleScript demande des classes Cocoa. Il vaut mieux proposer `heon://` et un petit outil en ligne de commande `heon`, puis des actions pour l'app Raccourcis.

### Difficile
- **Synchro chiffrée** [Firebase + `ARC_SidebarSyncCloudKit`, vu : « Arc Sync is end-to-end encrypted »].
  - Pour Héon, sans serveur : écrire l'état de la sidebar **chiffré** (clé dans le trousseau, ou phrase secrète) dans un dossier **iCloud Drive** (`~/Library/Mobile Documents/…`), puis le fusionner au démarrage et quand le fichier change.
  - La vraie difficulté est la fusion des modifications faites en même temps sur deux Mac.
- **Easels et Notes** [`EaselFeature`, `ArcDocumentFeature`]. Arc a lui-même **abandonné les Notes** (vu : « Notes deprecation »). **Pas prioritaire.**
- **Fonctions IA « Arc Max »** [vu : « Tidy unpinned tabs », « Browse for Me », « Ask ChatGPT » dans la barre de commande, « Auto-Renamed Tabs and Downloads »]. Pour Héon, en option et avec la clé API de l'utilisateur :
  - ranger les onglets du jour en groupes ;
  - renommer les onglets et les fichiers téléchargés ;
  - « Demander à la page » (résumé, questions) ;
  - une IA comme moteur dans ⌘T.
  - **Rien n'est envoyé sans activation explicite.**

---

## 5. Déjà dans Héon (rien à faire)

Sidebar et espaces, favoris, onglets épinglés et dossiers, archivage automatique, barre de commande, split view, Peek, Little Héon et règles de liens (= l'« Air Traffic Control » d'Arc), Boosts, PiP automatique, import Arc/Chrome/Safari, mots de passe, profil par espace, espace et fenêtre privés, traduction, extensions, mode lecture, Handoff (Arc déclare aussi `NSUserActivityTypeBrowsingWeb`), gestes, Partager, mises à jour signées.

---

## 6. À ne pas reprendre

- **Le code** d'Arc : il est en Swift et ne s'utilise pas dans Electron, et c'est leur propriété.
- **Les fichiers graphiques et sonores** : `Assets.car`, animations Lottie (`*.json` dans `ARC_HomeButton`, `ARC_SpaceStyleEditor`…), `intro-music.mp3`, `capture.wav`, `event.m4a`, l'icône.
- **Les fichiers de règles tels quels** : reprendre le format et les idées, réécrire nos propres règles.
- **Le nom, les textes et le style de marque** (« Arc », « Arc Max », « Little Arc », « Easel »).
- **Leurs serveurs et leurs clés** : miroir des listes `dia-blocklists-release…`, `GoogleService-Info.plist`, Firebase, LaunchDarkly.
- **Ce qui exige une autorisation d'Apple** : les passkeys (voir la session du 13/11). Ça ne se contourne pas.

---

## 7. Ordre conseillé

1. `site-rules.json` : onglets toujours actifs (§2.2), PiP par site (§2.4), barre de commande sans doublons (§2.5).
2. Titres d'onglets propres (§2.1).
3. Bloqueur : bandeaux de cookies et liste FR (§3).
4. Centre de contrôle du site, puis capture d'écran (§4).
5. Thème automatique, lueur de chargement, page d'onglet planté, `heon://`.
6. Dossiers vivants (GitHub, RSS), agenda ICS.
7. Synchro iCloud chiffrée.
8. IA en option.

---

## 8. Pour aller plus loin avec REA

Ces points demandent de décompiler (Hopper doit être ouvert une fois, démo ou licence) :
- les délais exacts de Peek, de Little Arc et de l'archivage automatique ;
- comment Arc décide qu'un onglet est inactif ;
- comment il découpe les groupes d'onglets « Tidy ».

Il faut d'abord copier `Arc.app` dans un dossier de travail : Sparkle le met à jour tout seul.

## Sources (dans `/Applications/Arc.app/Contents/`)

- `Resources/ARC_WebContentBehaviorConfigurationClient.bundle/Contents/Resources/web_content_behavior.json`
- `Resources/ARC_CommandBar.bundle/Contents/Resources/command_bar_behavior.json`
- `Resources/ARCClients_BlockListClient.bundle/Contents/Resources/manifest.json`
- `Resources/Arc.sdef` et `Resources/README.md` (AppleScript)
- `Info.plist` (`CFBundleURLTypes`, `NSUserActivityTypes`)
- Liste des modules `Resources/ARC_*.bundle` et de leurs fichiers
- Textes du binaire `MacOS/Arc` (types `…Feature` / `…Reducer`, libellés de l'interface)
