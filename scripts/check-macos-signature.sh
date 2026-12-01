#!/usr/bin/env bash
#
# Contrôle avant publication d'un AlphaNote.app (ou du zip de release qui le
# contient) : signé « Developer ID Application » par l'équipe attendue, runtime
# renforcé, horodatage sécurisé, aucun entitlement de relâchement, notarisé avec
# ticket agrafé, accepté par Gatekeeper, et conforme à l'exigence que l'updater
# impose à une mise à jour (Sources/AlphaNote/Services/Update/UpdateVerifier.swift).
# Refuse toute signature ad hoc. Lecture seule : ne signe rien, n'envoie rien.
#
# Usage :
#   scripts/check-macos-signature.sh dist/AlphaNote.app
#   scripts/check-macos-signature.sh dist/AlphaNote-1.2.0.zip
# Environnement : TEAM_ID (58NDAKGRPT), BUNDLE_ID (be.cobaltfilms.alphanote).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET="${1:?usage : check-macos-signature.sh <AlphaNote.app | AlphaNote-x.y.z.zip>}"
TEAM_ID="${TEAM_ID:-58NDAKGRPT}"
BUNDLE_ID="${BUNDLE_ID:-be.cobaltfilms.alphanote}"

fail() { echo "✗ $TARGET : $*" >&2; exit 1; }

WORK=""
cleanup() { if [[ -n "$WORK" ]]; then rm -rf "$WORK"; fi; }
trap cleanup EXIT

case "$TARGET" in
    *.zip)
        WORK="$(mktemp -d)"
        ditto -x -k "$TARGET" "$WORK"
        APP="$WORK/AlphaNote.app"
        ;;
    *)
        APP="$TARGET"
        ;;
esac
[[ -d "$APP" ]] || fail "AlphaNote.app introuvable"

INFO="$(codesign -dvvv "$APP" 2>&1)" || fail "aucune signature lisible"
if grep -q '^Signature=adhoc' <<<"$INFO"; then
    fail "signature ad hoc — jamais pour une release (CODESIGN_IDENTITY Developer ID requis)"
fi
grep -q "^Identifier=$BUNDLE_ID\$" <<<"$INFO" || fail "identifiant de signature autre que $BUNDLE_ID"
grep -q "^TeamIdentifier=$TEAM_ID\$" <<<"$INFO" || fail "équipe autre que $TEAM_ID"
grep -q '^Authority=Developer ID Application: ' <<<"$INFO" || fail "certificat autre que « Developer ID Application »"
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$INFO" || fail "runtime renforcé absent (--options runtime)"
grep -q '^Timestamp=' <<<"$INFO" || fail "horodatage sécurisé absent (--timestamp)"

# Entitlements : lus ou échec (jamais « vide donc sans relâchement »), puis
# exactement les clés de scripts/AlphaNote.entitlements, ni plus ni moins.
plist_keys() {
    python3 -I -c 'import plistlib, sys
d = plistlib.loads(sys.stdin.buffer.read())
if not isinstance(d, dict) or not d: sys.exit(1)
print("\n".join(sorted(d)))' 2>/dev/null
}
SIGNED_KEYS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plist_keys)" \
    || fail "entitlements illisibles ou absents (codesign -d --entitlements)"
EXPECTED_KEYS="$(plist_keys < "$ROOT/scripts/AlphaNote.entitlements")" \
    || fail "scripts/AlphaNote.entitlements illisible"
for relaxed in \
    com.apple.security.cs.disable-library-validation \
    com.apple.security.cs.allow-dyld-environment-variables \
    com.apple.security.cs.allow-unsigned-executable-memory \
    com.apple.security.cs.allow-jit \
    com.apple.security.cs.disable-executable-page-protection \
    com.apple.security.get-task-allow; do
    if grep -qx "$relaxed" <<<"$SIGNED_KEYS"; then
        fail "entitlement de relâchement interdit : $relaxed"
    fi
done
if [[ "$SIGNED_KEYS" != "$EXPECTED_KEYS" ]]; then
    fail "entitlements signés différents de scripts/AlphaNote.entitlements : $(tr '\n' ' ' <<<"$SIGNED_KEYS")"
fi

# Exactement l'exigence de l'updater (UpdateSignature.requirementText).
REQUIREMENT="anchor apple generic"
REQUIREMENT+=" and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
REQUIREMENT+=" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
REQUIREMENT+=" and identifier \"$BUNDLE_ID\""
REQUIREMENT+=" and certificate leaf[subject.OU] = \"$TEAM_ID\""
REQUIREMENT+=" and notarized"
codesign --verify --strict --deep -R "=$REQUIREMENT" "$APP" \
    || fail "l'updater refuserait cette app (exigence Developer ID + équipe + notarisation)"

xcrun stapler validate "$APP" >/dev/null 2>&1 || fail "ticket de notarisation non agrafé (xcrun stapler staple)"

ASSESSMENT="$(spctl --assess --type execute -vv "$APP" 2>&1)" || fail "refusée par Gatekeeper : $ASSESSMENT"
grep -q 'source=Notarized Developer ID' <<<"$ASSESSMENT" || fail "Gatekeeper ne la voit pas notarisée : $ASSESSMENT"

echo "✓ $TARGET : Developer ID ($TEAM_ID), runtime renforcé, horodatée, notarisée et agrafée"
