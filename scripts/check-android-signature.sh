#!/usr/bin/env bash
#
# Contrôle avant publication d'un APK : signature valide pour minSdk 26, signé
# par le certificat de release attendu (Android/release-signing-cert.sha256),
# aucun autre certificat que ceux qui y sont listés (anciens certificats
# admis seulement comme ancêtres d'une rotation), et jamais la clé de debug
# comme signataire actuel. Lecture seule : ne signe rien.
#
# Usage : scripts/check-android-signature.sh dist/AlphaNote-1.2.0.apk
# Environnement : ANDROID_HOME / ANDROID_SDK_ROOT (sinon ~/Library/Android/sdk),
#                 APKSIGNER (chemin explicite), EXPECTED_CERTS (autre fichier).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APK="${1:?usage : check-android-signature.sh <fichier.apk>}"
EXPECTED_CERTS="${EXPECTED_CERTS:-$ROOT/Android/release-signing-cert.sha256}"

fail() { echo "✗ $APK : $*" >&2; exit 1; }

[[ -f "$APK" ]] || fail "fichier introuvable"
[[ -f "$EXPECTED_CERTS" ]] || fail "$EXPECTED_CERTS introuvable"

# Empreintes attendues : la première est le certificat de release actuel.
CURRENT=""
ALLOWED=" "
while IFS= read -r raw || [[ -n "$raw" ]]; do
    raw="$(printf '%s' "${raw%%#*}" | tr -d ' \t\r')"
    [[ -z "$raw" ]] && continue
    line="$(printf '%s' "$raw" | tr -d ':' | tr 'A-F' 'a-f')"
    if [[ ! "$line" =~ ^[0-9a-f]{64}$ ]]; then
        fail "$EXPECTED_CERTS contient « $raw », pas une empreinte SHA-256 — clé de release pas encore configurée ? (docs/ANDROID-SIGNING.md)"
    fi
    [[ -z "$CURRENT" ]] && CURRENT="$line"
    ALLOWED+="$line "
done < "$EXPECTED_CERTS"
[[ -n "$CURRENT" ]] || fail "aucune empreinte dans $EXPECTED_CERTS"

if [[ -z "${APKSIGNER:-}" ]]; then
    SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
    BUILD_TOOLS="$(ls -1 "$SDK/build-tools" 2>/dev/null | sort -V | tail -1 || true)"
    APKSIGNER="$SDK/build-tools/$BUILD_TOOLS/apksigner"
fi
[[ -x "$APKSIGNER" ]] || fail "apksigner introuvable ($APKSIGNER) : ANDROID_HOME ou APKSIGNER"

REPORT="$("$APKSIGNER" verify --verbose --print-certs --min-sdk-version 26 "$APK" 2>&1)" \
    || fail "signature invalide : $REPORT"

# « <empreinte>\t<DN> » pour chaque signataire (v1/v2/v3, rotation comprise).
SIGNERS="$(awk '
    /certificate DN:/ { sub(/.*certificate DN: /, ""); dn = $0; next }
    /certificate SHA-256 digest:/ { print $NF "\t" dn }
' <<<"$REPORT" | sort -u)"
[[ -n "$SIGNERS" ]] || fail "aucun certificat lu par apksigner"

FOUND_CURRENT=0
while IFS=$'\t' read -r digest dn; do
    digest="$(printf '%s' "$digest" | tr 'A-F' 'a-f')"
    if [[ "$ALLOWED" != *" $digest "* ]]; then
        fail "signé par un certificat inattendu : $digest ($dn)"
    fi
    if [[ "$digest" == "$CURRENT" ]]; then
        FOUND_CURRENT=1
        if [[ "$dn" == *"CN=Android Debug"* ]]; then
            fail "le certificat de release attendu est une clé de debug ($dn)"
        fi
    fi
done <<<"$SIGNERS"
[[ "$FOUND_CURRENT" == 1 ]] || fail "pas signé par le certificat de release $CURRENT"

echo "✓ $APK : signé par le certificat de release ${CURRENT:0:16}…"
