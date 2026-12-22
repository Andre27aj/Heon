#!/bin/bash
# Héon — compile et assemble Heon.app (Swift + WebKit).
#   scripts/build.sh                 → ta copie : dist.noindex/mac-arm64/Heon.app, signée avec ton certificat,
#                                      canal de mise à jour « local » (suit ce dossier)
#   scripts/build.sh --public <dir>  → version publique : signature anonyme (ni identité ni e-mail),
#                                      canal « github » (lit les releases de heon-versions)
# « .noindex » : le dossier n'est pas indexé par Spotlight / Alfred.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"

PUBLIC=0
OUT="$ROOT/dist.noindex/mac-arm64"
if [[ "${1:-}" == "--public" ]]; then PUBLIC=1; OUT="${2:?dossier de sortie}"; fi
REPO="${HEON_REPO:-Andre27aj/heon-versions}"
IDENTITY="${HEON_IDENTITY:-105B4E78D5324F6117C36F7BBACF6C57B2C33910}"
# signature Apple facultative (Developer ID, notarisation, passkeys) : ~/.config/heon/apple.env (voir build/apple.env.example)
APPLE_ENV="${HEON_APPLE_ENV:-$HOME/.config/heon/apple.env}"
HEON_DEVID=""; HEON_TEAM_ID=""; HEON_PROFILE=""
if [[ -z "${HEON_NO_APPLE:-}" && -f "$APPLE_ENV" ]]; then source "$APPLE_ENV"; fi
VERSION="$(/usr/bin/python3 -c 'import json;print(json.load(open("package.json"))["version"])')"
APP="$OUT/Heon.app"

echo "▸ Compilation (release)"
# chemins du Mac de compilation retirés du binaire (rien de personnel dans la version publique)
FLAGS=(-c release --arch arm64 -Xswiftc -file-prefix-map -Xswiftc "$ROOT=." -Xswiftc -debug-prefix-map -Xswiftc "$ROOT=.")
swift build "${FLAGS[@]}" --product Heon
swift build "${FLAGS[@]}" --product heon-cli
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)"

echo "▸ Assemblage de $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Heon" "$APP/Contents/MacOS/Heon"
cp "$BIN/heon-cli" "$APP/Contents/Resources/heon"
cp Resources/page.js Resources/Readability.js Resources/site-rules.json Resources/Heon.sdef Resources/ai.html "$APP/Contents/Resources/"
[[ -f Resources/en.json ]] && cp Resources/en.json "$APP/Contents/Resources/"
# modules du catalogue qui ont leur propre fichier (injectés seulement s'ils sont actifs)
mkdir -p "$APP/Contents/Resources/modules" && cp Resources/modules/*.js "$APP/Contents/Resources/modules/"

# icône
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# nom affiché « Héon » (le paquet reste « Heon »)
for l in fr en Base; do
  mkdir -p "$APP/Contents/Resources/$l.lproj"
  printf '"CFBundleDisplayName" = "Héon";\n"CFBundleName" = "Héon";\n' > "$APP/Contents/Resources/$l.lproj/InfoPlist.strings"
done

# canal de mise à jour (arco-build.json lu par les Héon installés)
NOW=$(($(date +%s) * 1000))
if [[ $PUBLIC == 1 ]]; then
  printf '{"builtAt":%s,"version":"%s","channel":"github","repo":"%s"}' "$NOW" "$VERSION" "$REPO" > "$APP/Contents/Resources/arco-build.json"
else
  printf '{"builtAt":%s,"version":"%s","channel":"local","source":"%s","repo":"%s"}' "$NOW" "$VERSION" "$ROOT" "$REPO" > "$APP/Contents/Resources/arco-build.json"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.andre.arco</string>
  <key>CFBundleExecutable</key><string>Heon</string>
  <key>CFBundleName</key><string>Heon</string>
  <key>CFBundleDisplayName</key><string>Héon</string>
  <key>LSHasLocalizedDisplayName</key><true/>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>CFBundleLocalizations</key><array><string>fr</string><string>en</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSAppleScriptEnabled</key><true/>
  <key>OSAScriptingDefinition</key><string>Heon.sdef</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict><key>CFBundleURLName</key><string>Web</string><key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array></dict>
    <dict><key>CFBundleURLName</key><string>Héon</string><key>CFBundleURLSchemes</key><array><string>heon</string></array></dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>HTML</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSItemContentTypes</key><array><string>public.html</string><string>public.xhtml</string><string>com.adobe.pdf</string></array>
      <key>LSHandlerRank</key><string>Alternate</string>
    </dict>
  </array>
  <key>NSUserActivityTypes</key><array><string>NSUserActivityTypeBrowsingWeb</string></array>
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Ouvrir dans Héon</string></dict>
      <key>NSMessage</key><string>openURLService</string>
      <key>NSPortName</key><string>Heon</string>
      <key>NSSendTypes</key><array><string>NSStringPboardType</string></array>
    </dict>
  </array>
  <key>NSCameraUsageDescription</key><string>Un site que tu visites (visio, appel…) veut utiliser la caméra. Héon te demande d’abord ton accord pour ce site.</string>
  <key>NSMicrophoneUsageDescription</key><string>Un site que tu visites (visio, appel, dictée…) veut utiliser le micro. Héon te demande d’abord ton accord pour ce site.</string>
  <key>NSLocationUsageDescription</key><string>Un site que tu visites veut connaître ta position. Héon te demande d’abord ton accord pour ce site.</string>
  <key>NSAppleEventsUsageDescription</key><string>Héon peut être piloté par AppleScript et Raccourcis.</string>
</dict>
</plist>
PLIST

echo "▸ Signature"
if [[ $PUBLIC == 1 ]]; then SIGN=-; else SIGN="$IDENTITY"; fi
ENT=build/entitlements.native.plist
TS=()
if [[ -n "$HEON_DEVID" ]]; then
  # Developer ID (compte Apple) : signature horodatée, prête pour la notarisation
  SIGN="$HEON_DEVID"; TS=(--timestamp)
  echo "  Developer ID : $HEON_DEVID"
  if [[ -n "$HEON_PROFILE" && -f "$HEON_PROFILE" && -n "$HEON_TEAM_ID" ]]; then
    # profil avec l'autorisation des passkeys (accordée par Apple aux navigateurs)
    cp "$HEON_PROFILE" "$APP/Contents/embedded.provisionprofile"
    ENT="$(mktemp -d)/entitlements.plist"
    cp build/entitlements.native.plist "$ENT"
    /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $HEON_TEAM_ID.com.andre.arco" \
      -c "Add :com.apple.developer.team-identifier string $HEON_TEAM_ID" \
      -c "Add :com.apple.developer.web-browser.public-key-credential bool true" "$ENT"
    echo "  passkeys : profil intégré"
  fi
fi
codesign --force --sign "$SIGN" ${TS[@]+"${TS[@]}"} --options runtime --entitlements build/entitlements.native.plist "$APP/Contents/Resources/heon"
codesign --force --sign "$SIGN" ${TS[@]+"${TS[@]}"} --options runtime --entitlements "$ENT" "$APP"
codesign --verify --deep --strict "$APP"
echo "✓ $APP ($(du -sh "$APP" | cut -f1))"
