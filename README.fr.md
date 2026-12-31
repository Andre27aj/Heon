# Héon

<sub>[English](README.md) · **Français**</sub>

Un navigateur à la Arc, natif macOS : **Swift + WebKit**, sans dépendance. Environ 5 Mo à télécharger, démarrage instantané, peu de mémoire.
Installeurs et mode d’emploi : **[heon-versions](https://github.com/Andre27aj/heon-versions)**.

> Données : `~/Library/Application Support/Arco` (`state.json`, `addons.json`, `history.json`…, extensions perso dans `modules/`). Mots de passe et cartes dans le trousseau macOS. (Le dossier garde son ancien nom interne.)

## Lancer / compiler

```bash
npm test          # = swift test (logique pure : état, import Arc, règles, bloqueur, catalogue, extensions perso, protocole MCP…)
npm run dist      # = scripts/build.sh → dist.noindex/mac-arm64/Heon.app (copie signée avec le certificat d’André)
npm start         # compile puis ouvre l’app
```

Sans le certificat d’André : `HEON_IDENTITY=- npm run dist` (signature anonyme).
Xcode (ou ses outils en ligne de commande) suffit : pas de Node à l’exécution, pas d’`npm install`.
`HEON_DATA_DIR=/un/dossier` lance Héon sur une copie des données (tests) ; `HEON_DEBUG=1` affiche les messages des pages.
`scripts/selftest.sh <scénario>` lance un auto-test ciblé dans une copie isolée (sans argument : tous, ≈ 4 min).

Les textes de l’interface sont écrits en français dans le code (`T("…")`) et traduits dans `Resources/en.json`.

## Structure

| Dossier | Rôle |
|---|---|
| `Sources/HeonCore/` | Logique pure, testée : modèle JSON, actions sur l’arbre (épinglés, dossiers, favoris), import Arc / Chrome / Safari, recherche floue, règles par site, listes du bloqueur → règles WebKit, RSS, agenda ICS, synchro, catalogue (`Catalog`), extensions perso (`UserModules`), protocole MCP (`MCPProtocol`) |
| `Sources/Heon/` | L’app : `AppDelegate`, `Store`, `WebEngine` (une WKWebView par onglet, pont avec les pages), `BrowserWindow` / `Sidebar` / `CommandBar`, `Panels` (réglages), `UserModuleHost` (extensions perso), `ClaudeDesktop` (socket MCP), `Services`, `Blocker`, `Passwords`, `Extensions` (WebExtension), `SelfTest` |
| `Sources/HeonCLI/` | L’outil `heon` (liens / recherches / espaces via `heon://`) et `heon mcp` (serveur MCP pour Claude Desktop) |
| `Resources/` | `page.js` (addons intégrés, monde isolé WebKit), `modules/` (scripts des extras du catalogue), `site-rules.json`, `en.json` (anglais), `Heon.sdef`, `Readability.js` |

Un seul état (`BrowserState`), modifié par des actions nommées (`moveTab`, `togglePin`, `archive`…) ; l’interface ne fait que le rendre.

## Extensions perso

Une extension est un dossier `modules/<id>/` : `module.json` (id, nom, `matches`, `runAt`, `allFrames`), `main.js`, `style.css`.

- Chacune tourne dans son propre `WKContentWorld` (`heon-ext-<id>`), jamais dans celui de `page.js` : pas de pont `heon`, pas de config. Son seul canal (`heonExt`) remonte ses erreurs.
- Motifs `http` / `https` seulement, vérifiés côté Swift et à nouveau dans le script injecté ; jamais en navigation privée.
- Nouvelle, modifiée ou importée : en pause. Le code activé est gardé avec son empreinte SHA-256 ; s’il change sur le disque, l’extension repasse en pause.
- « Créer / Corriger avec l’IA » passe par `AI.shared.complete` ; la réponse doit être un JSON strict, validé avant d’être écrit.

## Claude Desktop (MCP)

`Claude Desktop ⇄ (stdio) heon mcp ⇄ (socket Unix) app Héon`

- Coupé par défaut : aucun socket. Activé : `<données>/mcp.sock` en 0600, aucun port réseau.
- L’app n’accepte que le même utilisateur et le binaire `heon` livré avec Héon (même cdhash) ou signé par la même équipe.
- Outils : `list_tabs` (jamais d’onglet privé), `open_url` (http/https), `read_page` (accord par site, texte marqué non fiable), `list_extensions`, `get_extension`, `create_extension` / `update_extension` (toujours en pause), `get_extension_errors`. Rien sur les mots de passe, cartes, adresses, cookies, ni JS libre, ni activation.
- Réglages › IA › Claude Desktop › « Connecter » construit un paquet `.mcpb` à partir du `heon` signé de l’app et l’ouvre dans Claude Desktop.
- Sur la sortie standard de `heon mcp` : seulement le protocole ; journaux sur la sortie d’erreur.

## Raccourcis

| | |
|---|---|
| ⌘T / ⌘L | Barre de commande / modifier l’adresse |
| ⌘W / ⇧⌘T | Fermer / rouvrir |
| ⌘D | Épingler / désépingler |
| ⌘S | Sidebar |
| ⌃⇧= | Split view |
| ⌃Tab (⌃ tenu) | Sélecteur d’onglets avec aperçus |
| ⌥⌘↑/↓, ⌘1…9 | Onglets |
| ⌥⌘←/→, ⌃1…9 | Espaces |
| ⌘Y | Bibliothèque |
| ⇧⌘A | Addons et sécurité |
| ⇧⌘P / ⇧⌘N | Espace privé / fenêtre privée |
| ⌥⌘P | Mots de passe |
| ⌥⌘R | Mode lecture |
| ⇧⌘C | Copier le lien (sans pistage) |
| ⇧ clic / ⌘ clic | Peek / onglet en arrière-plan |

## Publier une version

Deux dépôts publics : **Heon** (ce code, licence MIT) et **heon-versions** (installeurs + mode d’emploi).

```bash
npm run release -- 1.0.1 "Notes…"
```

`scripts/release.js` : version ↑ → `swift test` → test ciblé (`HEON_TEST=<nom>` ; `all` = tout) → `scripts/build.sh --public` (sans identité ni chemins du Mac dans le binaire) → vérifie que l’app démarre → `.zip` signé Ed25519 avec `~/.config/heon/release-key.pem` (**jamais sur GitHub**) + `Heon-arm64.dmg` → release sur heon-versions → commit + tag poussés ici → recompile la copie locale (`dist.noindex/`).

Les Héon installés lisent `Contents/Resources/arco-build.json`, vérifient la signature Ed25519 et la signature de code, puis proposent « Redémarrer ».

Contribuer : voir [CONTRIBUTING.md](CONTRIBUTING.md) · failles : [SECURITY.md](SECURITY.md) · licences tierces : [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Héon n’est affilié ni à The Browser Company ni à Arc.
