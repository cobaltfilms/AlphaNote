#!/usr/bin/env bash
#
# Test de scripts/check-android-signature.sh, avec des clés jetables créées
# dans un dossier temporaire (aucune clé réelle n'est lue) : une ancienne clé
# « debug », une clé de release, la lignée de rotation de l'une à l'autre, et
# un APK factice signé de chaque façon possible.
#
# Usage : scripts/test-check-android-signature.sh
# Requiert keytool (JAVA_HOME, sinon le JBR d'Android Studio) et apksigner
# (ANDROID_HOME / ANDROID_SDK_ROOT, sinon ~/Library/Android/sdk). Sans eux, le
# test est sauté (code 0) : la CI macOS n'a pas le SDK Android.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="$ROOT/scripts/check-android-signature.sh"

JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
export JAVA_HOME
KEYTOOL="$JAVA_HOME/bin/keytool"
if [[ -z "${APKSIGNER:-}" ]]; then
    SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
    BUILD_TOOLS="$(ls -1 "$SDK/build-tools" 2>/dev/null | sort -V | tail -1 || true)"
    APKSIGNER="$SDK/build-tools/$BUILD_TOOLS/apksigner"
fi
export APKSIGNER
if [[ ! -x "$KEYTOOL" || ! -x "$APKSIGNER" ]]; then
    echo "– test sauté : keytool ($KEYTOOL) ou apksigner ($APKSIGNER) introuvable"
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"
PASS="pass:jetable-jetable"

newkey() { # <keystore> <alias> <dn>
    "$KEYTOOL" -genkeypair -storetype PKCS12 -keystore "$1" -alias "$2" -keyalg RSA -keysize 2048 \
        -validity 30 -dname "$3" -storepass "${PASS#pass:}" -keypass "${PASS#pass:}" >/dev/null 2>&1
}
newkey old.jks androiddebugkey "CN=Android Debug, O=Android, C=US"
newkey new.jks alphanote "CN=AlphaNote Test, O=Test, C=BE"
newkey other.jks other "CN=Someone Else, O=Test, C=BE"

mkdir src
printf '<manifest/>' > src/AndroidManifest.xml
printf 'dex' > src/classes.dex
(cd src && zip -q -0 ../unsigned.apk AndroidManifest.xml classes.dex)

sign() { "$APKSIGNER" sign --min-sdk-version 26 "$@" unsigned.apk; }
sign --ks old.jks --ks-key-alias androiddebugkey --ks-pass "$PASS" --out old-only.apk
sign --ks new.jks --ks-key-alias alphanote --ks-pass "$PASS" --out new-only.apk
sign --ks other.jks --ks-key-alias other --ks-pass "$PASS" --out other.apk
"$APKSIGNER" rotate --out old-to-new.lineage \
    --old-signer --ks old.jks --ks-key-alias androiddebugkey --ks-pass "$PASS" \
    --new-signer --ks new.jks --ks-key-alias alphanote --ks-pass "$PASS"
# Exactement la re-signature de scripts/release-android.sh.
sign --ks old.jks --ks-key-alias androiddebugkey --ks-pass "$PASS" \
    --next-signer --ks new.jks --ks-key-alias alphanote --ks-pass "$PASS" \
    --lineage old-to-new.lineage --rotation-min-sdk-version 28 --out rotated.apk

fingerprint() { # empreinte du signataire d'un APK signé par une seule clé
    "$APKSIGNER" verify --print-certs --min-sdk-version 28 "$1" | sed -n 's/.*certificate SHA-256 digest: //p' | head -1
}
OLD="$(fingerprint old-only.apk)"
NEW="$(fingerprint new-only.apk)"
[[ ${#OLD} == 64 && ${#NEW} == 64 && "$OLD" != "$NEW" ]] || { echo "✗ empreintes de test illisibles" >&2; exit 1; }

printf '# release seule (pas de rotation)\n%s\n' "$NEW" > release-only.sha256
printf '# release puis ancêtre\n%s\n%s\n' "$NEW" "$OLD" > rotation.sha256
printf 'A_REMPLACER\n' > placeholder.sha256

FAILURES=0
accepted() { # <fichier d'empreintes> <apk> <ce qui est vérifié>
    if OUT="$(EXPECTED_CERTS="$WORK/$1" bash "$CHECK" "$WORK/$2" 2>&1)"; then
        echo "  ✓ accepté : $3"
    else
        echo "  ✗ devait être accepté : $3 — $OUT"; FAILURES=$((FAILURES + 1))
    fi
}
refused() { # <fichier d'empreintes> <apk> <motif attendu dans le message> <ce qui est vérifié>
    if OUT="$(EXPECTED_CERTS="$WORK/$1" bash "$CHECK" "$WORK/$2" 2>&1)"; then
        echo "  ✗ devait être refusé : $4"; FAILURES=$((FAILURES + 1))
    elif ! grep -q "$3" <<<"$OUT"; then
        echo "  ✗ refusé pour une autre raison : $4 — $OUT"; FAILURES=$((FAILURES + 1))
    else
        echo "  ✓ refusé : $4"
    fi
}

echo "› check-android-signature.sh"
accepted release-only.sha256 new-only.apk "clé de release seule, aucun ancêtre listé"
accepted rotation.sha256 rotated.apk "ancienne clé + clé de release avec la lignée"
refused rotation.sha256 new-only.apk "aucune lignée de rotation" \
    "clé de release seule alors qu'un ancêtre est listé (lignée oubliée)"
refused rotation.sha256 old-only.apk "pas signé par le certificat de release" "ancienne clé seule"
refused release-only.sha256 old-only.apk "certificat inattendu" "ancienne clé non listée"
refused release-only.sha256 rotated.apk "certificat inattendu" \
    "APK à rotation dont l'ancienne clé (signataire v2, Android 8) n'est pas listée"
refused rotation.sha256 other.apk "certificat inattendu" "clé inconnue"
refused placeholder.sha256 new-only.apk "pas une empreinte SHA-256" "empreinte pas encore configurée"

if [[ "$FAILURES" != 0 ]]; then
    echo "✗ $FAILURES échec(s)" >&2
    exit 1
fi
echo "✓ check-android-signature.sh : 8 cas"
