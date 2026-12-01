#!/usr/bin/env bash
#
# Contrôle avant publication d'un APK : signature valide pour minSdk 26, signé
# par le certificat de release attendu (Android/release-signing-cert.sha256),
# aucun autre certificat que ceux qui y sont listés (anciens certificats
# admis seulement comme ancêtres d'une rotation), et jamais la clé de debug
# comme signataire actuel. Si le fichier liste des ancêtres, l'APK doit porter
# la lignée de rotation qui les relie au certificat actuel : sans elle, les
# installations signées par l'ancienne clé ne pourraient plus se mettre à jour.
# Lecture seule : ne signe rien.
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
ANCESTORS=""
ALLOWED=" "
while IFS= read -r raw || [[ -n "$raw" ]]; do
    raw="$(printf '%s' "${raw%%#*}" | tr -d ' \t\r')"
    [[ -z "$raw" ]] && continue
    line="$(printf '%s' "$raw" | tr -d ':' | tr 'A-F' 'a-f')"
    if [[ ! "$line" =~ ^[0-9a-f]{64}$ ]]; then
        fail "$EXPECTED_CERTS contient « $raw », pas une empreinte SHA-256 — clé de release pas encore configurée ? (docs/ANDROID-SIGNING.md)"
    fi
    if [[ -z "$CURRENT" ]]; then CURRENT="$line"; else ANCESTORS+="$line "; fi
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
# Android 8.0/8.1 (API 26-27) ne lit pas la signature v3 : apksigner n'affiche
# le signataire v2 qu'ils vérifient (l'ancienne clé, après une rotation) que si
# on borne la vérification à ces versions. À retirer quand minSdk passe à 28.
REPORT+=$'\n'"$("$APKSIGNER" verify --verbose --print-certs --min-sdk-version 26 --max-sdk-version 27 "$APK" 2>&1)" \
    || fail "signature invalide pour Android 8 (API 26-27) : $REPORT"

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

# Rotation : des ancêtres listés (lignes 2+) disent que des installations
# signées par une ancienne clé existent encore. L'APK doit alors contenir la
# preuve de rotation (apksigner sign --lineage) qui va de chaque ancêtre au
# certificat actuel. Un APK signé par la seule clé de release passerait les
# contrôles ci-dessus, mais Android le refuserait comme mise à jour sur ces
# téléphones : c'est ce que produit release-android.sh lancé sans
# ALPHANOTE_SIGNING_LINEAGE.
if [[ -n "$ANCESTORS" ]]; then
    LINEAGE="$("$APKSIGNER" lineage --in "$APK" --print-certs 2>&1)" \
        || fail "aucune lignée de rotation dans l'APK alors que $EXPECTED_CERTS liste un ancien certificat : les installations existantes ne pourraient plus se mettre à jour (ALPHANOTE_SIGNING_LINEAGE oublié ? docs/ANDROID-SIGNING.md)"
    LINEAGE_CERTS=" $(awk '/certificate SHA-256 digest:/ { print $NF }' <<<"$LINEAGE" | tr 'A-F' 'a-f' | tr '\n' ' ')"
    for ancestor in $ANCESTORS; do
        [[ "$LINEAGE_CERTS" == *" $ancestor "* ]] \
            || fail "la lignée de rotation de l'APK ne part pas de l'ancien certificat $ancestor"
    done
    [[ "$LINEAGE_CERTS" == *" $CURRENT " ]] \
        || fail "la lignée de rotation de l'APK n'aboutit pas au certificat de release $CURRENT"
fi

echo "✓ $APK : signé par le certificat de release ${CURRENT:0:16}…"
