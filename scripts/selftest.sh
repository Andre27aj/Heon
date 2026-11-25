#!/bin/bash
# Héon — auto-test de l'interface : compile une copie de test (identifiant à part, version 99 pour ne jamais se
# mettre à jour, sans le schéma heon://), la lance avec un dossier de données vide et HEON_SELFTEST=1.
# Sortie 0 = tous les scénarios passent. Appelé par scripts/release.js avant chaque publication.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/heon-selftest.XXXXXX")"
mkdir -p "$WORK/app" "$WORK/data"
HEON_NO_APPLE=1 "$ROOT/scripts/build.sh" --public "$WORK/app" > "$WORK/build.log" 2>&1 || { tail -20 "$WORK/build.log"; exit 1; }
APP="$WORK/app/Heon.app"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier dev.heon.selftest" -c "Set :CFBundleShortVersionString 99.0.0" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :CFBundleURLTypes" "$APP/Contents/Info.plist" 2>/dev/null || true
codesign --force -s - --entitlements "$ROOT/build/entitlements.native.plist" "$APP" 2>/dev/null
set +e
HEON_DATA_DIR="$WORK/data" HEON_SELFTEST=1 "$APP/Contents/MacOS/Heon" > "$WORK/run.log" 2>&1 &
PID=$!
for _ in $(seq 1 180); do kill -0 $PID 2>/dev/null || break; sleep 1; done
if kill -0 $PID 2>/dev/null; then kill $PID; echo "✗ auto-test : délai dépassé (3 min)"; RC=1; else wait $PID; RC=$?; fi
grep -a "✓\|✗\|⚠\|AUTO-TEST" "$WORK/run.log"
exit $RC
