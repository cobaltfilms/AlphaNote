#!/usr/bin/env bash
#
# Synchro Wi-Fi : interopérabilité réelle Mac ↔ Android, sans téléphone.
#
# Le vrai serveur Swift (LANSyncServer, sur 127.0.0.1, sans Bonjour ni
# trousseau) et le vrai client Android (LanSyncClient + OkHttp, sur la JVM)
# s'appairent et synchronisent une note dans chaque sens. À lancer après tout
# changement du protocole (docs/SYNC-LAN.md), en plus des vecteurs partagés.
#
# Usage : scripts/interop-lan.sh
# Requiert : Swift, un JDK 17 (JAVA_HOME) et le SDK Android (ANDROID_HOME).
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "› serveur Mac (swift test)"
swift build --build-tests >/dev/null
ALPHANOTE_LAN_INTEROP_DIR="$WORK" swift test --skip-build \
    --filter 'LANSyncServerTests/testLiveInteropWithTheAndroidClientWhenAsked' >"$WORK/swift.log" 2>&1 &
SERVER=$!

for _ in $(seq 1 300); do
    [[ -s "$WORK/server.txt" ]] && break
    kill -0 "$SERVER" 2>/dev/null || { cat "$WORK/swift.log"; echo "✗ le serveur n'a pas démarré" >&2; exit 1; }
    sleep 0.2
done
[[ -s "$WORK/server.txt" ]] || { echo "✗ le serveur n'a pas démarré" >&2; kill "$SERVER" 2>/dev/null || true; exit 1; }
read -r PORT CODE <"$WORK/server.txt"

echo "› client Android (Gradle, JVM) → 127.0.0.1:$PORT"
STATUS=0
(cd Android && ALPHANOTE_LAN_INTEROP_PORT="$PORT" ALPHANOTE_LAN_INTEROP_CODE="$CODE" \
    ./gradlew --no-daemon -q :app:cleanTestDebugUnitTest :app:testDebugUnitTest --tests '*LanInteropLiveTest*') || STATUS=$?
touch "$WORK/client-done"

wait "$SERVER" || STATUS=$?
grep -E "error:|Executed [0-9]+ tests?" "$WORK/swift.log" | tail -2 || true
if [[ "$STATUS" -ne 0 ]]; then
    echo "✗ interopérabilité Mac ↔ Android en échec" >&2
    exit "$STATUS"
fi
RESULT="Android/app/build/test-results/testDebugUnitTest/TEST-be.cobaltfilms.alphanote.sync.LanInteropLiveTest.xml"
if grep -q '<skipped' "$RESULT" 2>/dev/null; then
    echo "✗ le test Android a été ignoré" >&2
    exit 1
fi
echo "✓ Mac et Android parlent le même protocole"
