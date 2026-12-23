#!/bin/bash
# Héon — auto-test de l'interface : compile une copie de test (identifiant à part, version 99 pour ne jamais se
# mettre à jour, sans le schéma heon://), la lance avec un dossier de données vide et HEON_SELFTEST=1.
# Sortie 0 = tous les scénarios passent. Appelé par scripts/release.js avant chaque publication.
# `scripts/selftest.sh pip` : un seul scénario ciblé (HEON_SELFTEST_ONLY), quelques secondes au lieu de 4 min.
ONLY="${1:-}"
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/heon-selftest.XXXXXX")"
mkdir -p "$WORK/app" "$WORK/data"
# données préremplies pour un scénario (ex. addons.json d'une ancienne version) : scripts/selftest-seed/<scénario>/
[ -n "$ONLY" ] && [ -d "$(dirname "$0")/selftest-seed/$ONLY" ] && cp -R "$(dirname "$0")/selftest-seed/$ONLY/." "$WORK/data/"
# ou une copie de vraies données, hors du dépôt (ex. HEON_SEED_DIR=/tmp/copie scripts/selftest.sh loadcheck)
if [ -n "${HEON_SEED_DIR:-}" ]; then cp -R "$HEON_SEED_DIR/." "$WORK/data/"; fi
HEON_NO_APPLE=1 "$ROOT/scripts/build.sh" --public "$WORK/app" > "$WORK/build.log" 2>&1 || { tail -20 "$WORK/build.log"; exit 1; }
APP="$WORK/app/Heon.app"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier dev.heon.selftest" -c "Set :CFBundleShortVersionString 99.0.0" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :CFBundleURLTypes" "$APP/Contents/Info.plist" 2>/dev/null || true
codesign --force -s - --entitlements "$ROOT/build/entitlements.native.plist" "$APP" 2>/dev/null
if [ "$ONLY" = pip ] || [ "$ONLY" = audio ] || [ "$ONLY" = features ]; then ffmpeg -loglevel error -y -f lavfi -i "testsrc2=size=1280x720:rate=30,eq=brightness='0.4*sin(t*3)'" -t 20 -pix_fmt yuv420p -c:v libx264 "$WORK/v.mp4"; export HEON_PIP_VIDEO="$WORK/v.mp4"; fi
set +e
HEON_DATA_DIR="$WORK/data" HEON_SELFTEST=1 HEON_DUCK_FAKE=1 HEON_BATTERY_FAKE=$([ "$ONLY" = battery ] || [ "$ONLY" = integrations ] && echo 18) HEON_SELFTEST_ONLY="$ONLY" "$APP/Contents/MacOS/Heon" > "$WORK/run.log" 2>&1 &
PID=$!
for _ in $(seq 1 240); do kill -0 $PID 2>/dev/null || break; sleep 1; done
if kill -0 $PID 2>/dev/null; then kill $PID; echo "✗ auto-test : délai dépassé (4 min)"; RC=1; else wait $PID; RC=$?; fi
if [ -n "$ONLY" ]; then grep -a "\[Héon\]" "$WORK/run.log"; else grep -a "✓\|✗\|⚠\|AUTO-TEST" "$WORK/run.log"; fi
exit $RC
