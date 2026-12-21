#!/usr/bin/env bash
#
# Livraison Android : APK release signé par la clé de release d'AlphaNote ->
# contrôle du certificat (check-android-signature.sh, empreinte attendue dans
# Android/release-signing-cert.sha256) -> release GitHub v<version> (créée si
# besoin, voir publish-github.sh) -> appcast-android.json publié sur GitHub.
# Rien n'est tagué ni publié si l'APK n'est pas signé par ce certificat : jamais
# la clé de debug (le build Gradle de release échoue d'ailleurs sans clé).
#
# Usage :
#   scripts/release-android.sh 0.2.1 "Notes de version…"
# Requiert `gh` connecté au compte cobaltfilms.
#
# Rotation de clé (docs/ANDROID-SIGNING.md) : avec ALPHANOTE_SIGNING_LINEAGE,
# l'APK est re-signé par l'ancienne clé puis la nouvelle avec la preuve de
# rotation, pour que les installations existantes continuent de se mettre à
# jour. Variables : ALPHANOTE_OLD_KS / ALPHANOTE_OLD_KS_ALIAS (ancienne clé),
# ALPHANOTE_NEW_KS / ALPHANOTE_NEW_KS_ALIAS (clé de release) ; apksigner
# demande les mots de passe au terminal.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

VERSION="${1:?version requise (ex. 0.2.1)}"
NOTES="${2:-AlphaNote Android $VERSION}"
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"

GRADLE_VERSION="$(grep -E '^ *versionName = "' Android/app/build.gradle.kts | sed -E 's/.*"([^"]+)".*/\1/')"
if [[ "$GRADLE_VERSION" != "$VERSION" ]]; then
    echo "✗ build.gradle.kts dit $GRADLE_VERSION, pas $VERSION — mets versionName/versionCode à jour." >&2
    exit 1
fi
VERSION_CODE="$(grep -E '^ *versionCode = [0-9]' Android/app/build.gradle.kts | sed -E 's/.*= *([0-9]+).*/\1/')"

echo "› tests unitaires + APK release"
(cd Android && ./gradlew --no-daemon -q :app:testDebugUnitTest :app:assembleRelease)
# Jamais d'APK non signé : seul app-release.apk (signé par la clé de release).
APK_SRC="Android/app/build/outputs/apk/release/app-release.apk"
[[ -f "$APK_SRC" ]] || { echo "✗ $APK_SRC absent (APK de release non signé ?)" >&2; exit 1; }
mkdir -p dist
APK="dist/AlphaNote-$VERSION.apk"
rm -f "$APK"
if [[ -n "${ALPHANOTE_SIGNING_LINEAGE:-}" ]]; then
    SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
    APKSIGNER="${APKSIGNER:-$SDK/build-tools/$(ls -1 "$SDK/build-tools" | sort -V | tail -1)/apksigner}"
    echo "› re-signature avec la lignée de rotation $ALPHANOTE_SIGNING_LINEAGE"
    # Mots de passe : demandés au terminal, sauf si ALPHANOTE_OLD_KS_PASS /
    # ALPHANOTE_NEW_KS_PASS / ALPHANOTE_NEW_KEY_PASS sont dans l'environnement
    # (lus par apksigner sous la forme env:NOM, jamais en ligne de commande).
    OLD_PASS=(); NEW_PASS=()
    [[ -n "${ALPHANOTE_OLD_KS_PASS:-}" ]] && OLD_PASS=(--ks-pass env:ALPHANOTE_OLD_KS_PASS)
    [[ -n "${ALPHANOTE_NEW_KS_PASS:-}" ]] && NEW_PASS=(--ks-pass env:ALPHANOTE_NEW_KS_PASS)
    [[ -n "${ALPHANOTE_NEW_KEY_PASS:-}" ]] && NEW_PASS+=(--key-pass env:ALPHANOTE_NEW_KEY_PASS)
    "$APKSIGNER" sign \
        --ks "${ALPHANOTE_OLD_KS:?ancien keystore requis}" --ks-key-alias "${ALPHANOTE_OLD_KS_ALIAS:?}" ${OLD_PASS[@]+"${OLD_PASS[@]}"} \
        --next-signer \
        --ks "${ALPHANOTE_NEW_KS:?keystore de release requis}" --ks-key-alias "${ALPHANOTE_NEW_KS_ALIAS:?}" ${NEW_PASS[@]+"${NEW_PASS[@]}"} \
        --lineage "$ALPHANOTE_SIGNING_LINEAGE" --rotation-min-sdk-version 28 \
        --out "$APK" "$APK_SRC"
else
    cp "$APK_SRC" "$APK"
fi
echo "  $APK ($(du -h "$APK" | cut -f1))"

echo "› contrôle du certificat de signature"
bash scripts/check-android-signature.sh "$APK"

json_escape() { python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$1"; }
source scripts/publish-github.sh

echo "› tag v$VERSION (Gitea)"
git rev-parse "v$VERSION" >/dev/null 2>&1 || git tag -a "v$VERSION" -m "AlphaNote $VERSION"
git push origin "v$VERSION" 2>/dev/null || true

echo "› release GitHub v$VERSION + APK"
DL_URL="$(gh_release_asset "$VERSION" "$APK" "$NOTES")"
echo "  $DL_URL"

cat > appcast-android.json <<APPCAST
{
  "version": "$VERSION",
  "versionCode": $VERSION_CODE,
  "notes": $(json_escape "$NOTES"),
  "url": "$DL_URL",
  "minimumSdk": 26
}
APPCAST
echo "› appcast-android.json publié"
gh_publish_file appcast-android.json
echo "✓ v$VERSION livrée — committe appcast-android.json sur Gitea."
