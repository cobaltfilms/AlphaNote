#!/usr/bin/env bash
#
# Livraison d'une version :
#   validation -> AlphaNote.app signé Developer ID, notarisé, agrafé + zip
#   (build-app.sh --release) -> contrôle du zip (check-macos-signature.sh) ->
#   tag git -> release GitHub (zip en asset, voir publish-github.sh) ->
#   appcast.json publié sur GitHub.
#
# Rien n'est tagué ni publié si le zip n'est pas Developer ID + notarisé : une
# release ad hoc est refusée (l'updater refuserait de l'installer, et elle
# n'authentifie rien). Variables : CODESIGN_IDENTITY, TEAM_ID, NOTARY_PROFILE
# (voir build-app.sh).
#
# L'updater d'AlphaNote lit cet appcast (Réglages > Updates) et propose la mise
# à jour. Le zip est hébergé sur GitHub, comme pour AlphaSUB/AlphaDCP (Gitea
# exige une connexion, même pour un dépôt public).
#
# Usage :
#   scripts/release.sh 1.0.0 "Notes de version…"   (requiert `gh` connecté)
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

VERSION="${1:?version requise (ex. 1.0.0)}"
NOTES="${2:-AlphaNote $VERSION}"
ZIP="dist/AlphaNote-$VERSION.zip"

source scripts/publish-github.sh
json_escape() { python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$1"; }

echo "› validation"
bash scripts/validate.sh "$VERSION"

echo "› build de release : Developer ID + notarisation + agrafage"
rm -f "$ZIP"   # validate.sh vient d'y laisser un zip ad hoc
bash scripts/build-app.sh "$VERSION" --zip --release

echo "› contrôle du zip publié"
bash scripts/check-macos-signature.sh "$ZIP"

echo "› tag v$VERSION"
# Le tag peut déjà exister : Mac et Android partagent la release v<version>.
git rev-parse "v$VERSION" >/dev/null 2>&1 || git tag -a "v$VERSION" -m "AlphaNote $VERSION"
git push origin "v$VERSION" 2>/dev/null || true

echo "› release GitHub v$VERSION + zip"
DL_URL="$(gh_release_asset "$VERSION" "$ZIP" "$NOTES")"
echo "  $DL_URL"
# L'updater n'accepte que cette forme d'adresse (UpdateSource.isAllowedDownload).
if [[ "$DL_URL" != "https://github.com/cobaltfilms/AlphaNote/releases/download/v$VERSION/AlphaNote-$VERSION.zip" ]]; then
    echo "✗ URL de téléchargement inattendue : $DL_URL" >&2
    exit 1
fi

echo "› appcast.json"
cat > appcast.json <<APPCAST
{
  "version": "$VERSION",
  "notes": $(json_escape "$NOTES"),
  "url": "$DL_URL",
  "minimumSystemVersion": "14.0"
}
APPCAST

gh_publish_file appcast.json
echo "✓ livré v$VERSION — committe appcast.json sur Gitea."
