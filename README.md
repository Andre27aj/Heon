# Héon

<sub>**English** · [Français](README.fr.md)</sub>

An Arc-style browser, native on macOS: **Swift + WebKit**, no dependencies. About a 5 MB download, instant start, light on memory.
Installers and user guide: **[heon-versions](https://github.com/Andre27aj/heon-versions)**.

> Data: `~/Library/Application Support/Arco` (`state.json`, `addons.json`, `history.json`…, custom extensions in `modules/`). Passwords and cards live in the macOS keychain. (The folder keeps its historical internal name.)

## Build and run

```bash
npm test          # = swift test (pure logic: state, Arc import, rules, blocker, catalog, custom extensions, MCP protocol…)
npm run dist      # = scripts/build.sh → dist.noindex/mac-arm64/Heon.app (signed with the maintainer's certificate)
npm start         # build, then open the app
```

Without the maintainer's certificate: `HEON_IDENTITY=- npm run dist` (ad-hoc signature).
Xcode (or its command line tools) is enough: no Node at runtime, no `npm install`.
`HEON_DATA_DIR=/some/folder` runs Héon on a copy of the data (tests); `HEON_DEBUG=1` prints page messages.
`scripts/selftest.sh <scenario>` runs one self-test in an isolated copy (no argument: all of them, about 4 minutes).

The interface strings are written in French in the code (`T("…")`) and translated in `Resources/en.json`.

## Layout

| Folder | Role |
|---|---|
| `Sources/HeonCore/` | Pure, tested logic: JSON model, tree actions (pinned, folders, favorites), Arc / Chrome / Safari import, fuzzy search, per-site rules, blocker lists → WebKit rules, RSS, ICS calendar, sync, catalog (`Catalog`), custom extensions (`UserModules`), MCP protocol (`MCPProtocol`) |
| `Sources/Heon/` | The app: `AppDelegate`, `Store`, `WebEngine` (one WKWebView per tab, page bridge), `BrowserWindow` / `Sidebar` / `CommandBar`, `Panels` (settings), `UserModuleHost` (custom extensions), `ClaudeDesktop` (MCP socket), `Services`, `Blocker`, `Passwords`, `Extensions` (WebExtension), `SelfTest` |
| `Sources/HeonCLI/` | The `heon` tool (links / searches / spaces via `heon://`) and `heon mcp` (MCP server for Claude Desktop) |
| `Resources/` | `page.js` (built-in addons, isolated WebKit world), `modules/` (catalog extras), `site-rules.json`, `en.json` (English), `Heon.sdef`, `Readability.js` |

One state (`BrowserState`), changed by named actions (`moveTab`, `togglePin`, `archive`…); the interface only renders it.

## Custom extensions

An extension is a folder `modules/<id>/`: `module.json` (id, name, `matches`, `runAt`, `allFrames`), `main.js`, `style.css`.

- Each one runs in its own `WKContentWorld` (`heon-ext-<id>`), never in the `page.js` world: no `heon` bridge, no settings. Its only channel (`heonExt`) reports its errors.
- `http` / `https` patterns only, checked in Swift and again in the injected script; never in private browsing.
- New, changed or imported: paused. The approved code is kept with its SHA-256 fingerprint; if it changes on disk, the extension goes back to paused.
- "Create / Fix with AI" goes through `AI.shared.complete`; the answer must be strict JSON, validated before anything is written.

## Claude Desktop (MCP)

`Claude Desktop ⇄ (stdio) heon mcp ⇄ (Unix socket) Héon app`

- Off by default: no socket. On: `<data>/mcp.sock`, mode 0600, no network port.
- The app only accepts the same user and the `heon` binary shipped with Héon (same cdhash) or signed by the same team.
- Tools: `list_tabs` (never private tabs), `open_url` (http/https), `read_page` (per-site consent, text marked untrusted), `list_extensions`, `get_extension`, `create_extension` / `update_extension` (always paused), `get_extension_errors`. Nothing for passwords, cards, addresses, cookies, arbitrary JS or turning extensions on.
- Settings › AI › Claude Desktop › "Connect" builds a `.mcpb` bundle from the app's signed `heon` and opens it in Claude Desktop.
- `heon mcp` writes only the protocol to stdout; logs go to stderr.

## Shortcuts

| | |
|---|---|
| ⌘T / ⌘L | Command bar / edit the address |
| ⌘W / ⇧⌘T | Close / reopen |
| ⌘D | Pin / unpin |
| ⌘S | Sidebar |
| ⌃⇧= | Split view |
| ⌃Tab (hold ⌃) | Tab switcher with previews |
| ⌥⌘↑/↓, ⌘1…9 | Tabs |
| ⌥⌘←/→, ⌃1…9 | Spaces |
| ⌘Y | Library |
| ⇧⌘A | Addons & Security |
| ⇧⌘P / ⇧⌘N | Private space / private window |
| ⌥⌘P | Passwords |
| ⌥⌘R | Reader mode |
| ⇧⌘C | Copy the link (without tracking) |
| ⇧-click / ⌘-click | Peek / background tab |

## Releasing

Two public repositories: **Heon** (this code, MIT license) and **heon-versions** (installers + user guide).

```bash
npm run release -- 1.0.1 "Notes…"
```

`scripts/release.js`: bump the version → `swift test` → one targeted self-test (`HEON_TEST=<name>`; `all` = everything) → `scripts/build.sh --public` (no identity or Mac paths in the binary) → check that the app starts → `.zip` signed with Ed25519 using `~/.config/heon/release-key.pem` (**never on GitHub**) + `Heon-arm64.dmg` → release on heon-versions → commit + tag pushed here → rebuild the local copy (`dist.noindex/`).

Installed copies read `Contents/Resources/arco-build.json`, check the Ed25519 signature and the code signature, then offer "Restart".

Contributing: see [CONTRIBUTING.md](CONTRIBUTING.md) · security: [SECURITY.md](SECURITY.md) · third-party licenses: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Héon is not affiliated with The Browser Company or Arc.
