#!/usr/bin/env bash
#
# Emballe le binaire SPM d'AlphaNote en AlphaNote.app (Info.plist, icône,
# signature sous runtime renforcé), seul format que l'updater sait remplacer.
#
# Usage:
#   scripts/build-app.sh                            # version 0.1.0, ad hoc
#   scripts/build-app.sh 1.2.0                      # version explicite
#   scripts/build-app.sh 1.2.0 --zip                # + AlphaNote-1.2.0.zip
#   scripts/build-app.sh 1.2.0 --zip --release      # build publiable (voir plus bas)
#
# Sans --release : signature ad hoc ("-") sauf CODESIGN_IDENTITY. Bon pour
# tester en local, jamais pour publier : l'updater n'installe qu'une app signée
# Developer ID par la même équipe et notarisée.
#
# --release : identité « Developer ID Application » obligatoire (CODESIGN_IDENTITY,
# sinon celle de l'équipe TEAM_ID trouvée dans le trousseau), runtime renforcé,
# horodatage, code imbriqué signé d'abord (jamais --deep), notarisation
# (profil notarytool NOTARY_PROFILE) et agrafage, puis contrôle complet par
# scripts/check-macos-signature.sh. Toute étape qui échoue arrête le build :
# une release ad hoc ou non notarisée ne sort jamais d'ici.
#
# Environnement : CODESIGN_IDENTITY, TEAM_ID (58NDAKGRPT), NOTARY_PROFILE
# (AlphaSub-notary : un seul profil pour toute la suite, comme AlphaDCP).
set -euo pipefail

VERSION="0.1.0"
MAKE_ZIP=0
RELEASE=0
for arg in "$@"; do
    case "$arg" in
        --zip) MAKE_ZIP=1 ;;
        --release) RELEASE=1 ;;
        -*) echo "✗ option inconnue : $arg" >&2; exit 2 ;;
        *) VERSION="$arg" ;;
    esac
done

APP_NAME="AlphaNote"
BUNDLE_ID="be.cobaltfilms.alphanote"
MIN_MACOS="14.0"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
ENTITLEMENTS="$ROOT/scripts/AlphaNote.entitlements"
TEAM_ID="${TEAM_ID:-58NDAKGRPT}"
NOTARY_PROFILE="${NOTARY_PROFILE:-AlphaSub-notary}"

# Identité de signature, vérifiée AVANT de compiler : une release sans
# Developer ID s'arrête tout de suite.
if [[ "$RELEASE" == 1 ]]; then
    if [[ -z "${CODESIGN_IDENTITY:-}" ]]; then
        CODESIGN_IDENTITY="$(security find-identity -v -p codesigning \
            | sed -n "s/.*\"\(Developer ID Application: .* ($TEAM_ID)\)\"\$/\1/p" | head -1)"
    fi
    if [[ "${CODESIGN_IDENTITY:-}" != "Developer ID Application: "* ]]; then
        echo "✗ --release exige une identité « Developer ID Application » (équipe $TEAM_ID) :" >&2
        echo "  CODESIGN_IDENTITY=\"Developer ID Application: … ($TEAM_ID)\", ou le certificat dans le trousseau." >&2
        echo "  Une release n'est jamais signée ad hoc." >&2
        exit 1
    fi
else
    CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
fi

echo "› swift build -c release"
swift build -c release
BIN="$(swift build -c release --show-bin-path)"

if [[ ! -x "$BIN/$APP_NAME" ]]; then
    echo "✗ binaire introuvable dans $BIN" >&2
    exit 1
fi

echo "› assemblage de $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"

# Bundle de ressources SPM (docs d'aide, etc.) — BundleModule le cherche à
# côté de l'exécutable.
for bundle in "$BIN"/*_"$APP_NAME".bundle; do
    [[ -e "$bundle" ]] || continue
    cp -R "$bundle" "$APP/Contents/Resources/"
done

# Licences des bibliothèques embarquées : leur texte doit suivre le binaire.
cp "$ROOT/NOTICE" "$ROOT/LICENSE" "$APP/Contents/Resources/"

# Icône : AppIcon.icns construit depuis l'appiconset (sans lui, le Finder
# affiche l'icône générique).
ICONSET_SRC="$ROOT/Sources/AlphaNote/Resources/Assets.xcassets/AppIcon.appiconset"
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
cp "$ICONSET_SRC"/icon_*.png "$ICONSET/"
[[ -e "$ICONSET/icon_512x512@2x.png" ]] || cp "$ICONSET_SRC/icon_1024x1024.png" "$ICONSET/icon_512x512@2x.png"
rm -f "$ICONSET/icon_1024x1024.png"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>     <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>      <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>      <string>$BUNDLE_ID</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleIconFile</key>        <string>AppIcon</string>
    <key>CFBundleShortVersionString</key> <string>$VERSION</string>
    <key>CFBundleVersion</key>         <string>$VERSION</string>
    <key>CFBundleInfoDictionaryVersion</key> <string>6.0</string>
    <key>LSMinimumSystemVersion</key>  <string>$MIN_MACOS</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>NSPrincipalClass</key>        <string>NSApplication</string>
    <key>LSApplicationCategoryType</key> <string>public.app-category.productivity</string>
    <key>NSMicrophoneUsageDescription</key> <string>AlphaNote utilise le microphone pour la dictée, les notes vocales et les réunions que vous enregistrez.</string>
    <key>NSSpeechRecognitionUsageDescription</key> <string>AlphaNote transcrit votre voix : demandes dictées, notes vocales et réunions.</string>
    <key>NSAudioCaptureUsageDescription</key> <string>AlphaNote enregistre le son du Mac pendant une réunion que vous lancez, pour garder ce que disent les autres participants.</string>
    <key>NSAppleEventsUsageDescription</key> <string>AlphaNote lit vos notes Apple Notes pour les importer.</string>
    <key>NSLocalNetworkUsageDescription</key> <string>AlphaNote annonce ce Mac sur le Wi-Fi pour que votre téléphone appairé y synchronise ses notes (chiffrées), et joint votre serveur JEV s'il est sur ce réseau.</string>
    <key>NSBonjourServices</key>       <array><string>_alphanote._tcp</string></array>
    <key>LSUIElement</key>            <false/>
    <!-- Note glissée sur un rayon : type interne, jamais écrit dans un fichier. -->
    <key>UTExportedTypeDeclarations</key>
    <array><dict>
        <key>UTTypeIdentifier</key>   <string>be.cobaltfilms.alphanote.note</string>
        <key>UTTypeDescription</key>  <string>Note AlphaNote</string>
        <key>UTTypeConformsTo</key>   <array><string>public.data</string></array>
    </dict></array>
</dict>
</plist>
PLIST

# Signature : une seule signature par code, de l'intérieur vers l'extérieur,
# jamais --deep, toujours sous runtime renforcé, aucune exception de
# validation des bibliothèques. Ad hoc ("-") hors release : pas d'horodatage.
sign() {
    local args=(--force --sign "$CODESIGN_IDENTITY" --options runtime)
    if [[ "$CODESIGN_IDENTITY" != "-" ]]; then args+=(--timestamp); fi
    codesign "${args[@]}" "$@"
}

# Ordre de profondeur décroissante (les chemins n'ont pas de saut de ligne).
deepest_first() { awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f2-; }

echo "› signature (${CODESIGN_IDENTITY})"
# 1. Mach-O isolés (dylibs, outils) hors exécutable principal.
while IFS= read -r path; do
    [[ "$path" == "$APP/Contents/MacOS/$APP_NAME" ]] && continue
    if file -b "$path" | grep -q '^Mach-O'; then sign "$path"; fi
done < <(find "$APP/Contents" -type f | deepest_first)
# 2. Bundles de code imbriqués (frameworks, XPC, extensions, apps auxiliaires).
while IFS= read -r path; do
    sign "$path"
done < <(find "$APP/Contents" -mindepth 1 -type d \
    \( -name '*.framework' -o -name '*.xpc' -o -name '*.appex' -o -name '*.app' \) | deepest_first)
# 3. L'app elle-même, avec ses seuls entitlements (micro, Apple Events).
sign --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --strict --deep --verbose=1 "$APP"
echo "  signature OK"

if [[ "$RELEASE" == 1 ]]; then
    echo "› notarisation (profil notarytool « $NOTARY_PROFILE »)"
    # Abandon plutôt que saut : une release non notarisée a l'air normale et
    # l'updater la refuserait chez tout le monde (leçon d'AlphaDCP).
    if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
        echo "✗ profil notarytool « $NOTARY_PROFILE » illisible (trousseau verrouillé ?)." >&2
        echo "  Déverrouiller : security unlock-keychain ~/Library/Keychains/login.keychain-db" >&2
        echo "  Créer le profil (Terminal, une fois) : xcrun notarytool store-credentials \"$NOTARY_PROFILE\" --team-id $TEAM_ID --apple-id <identifiant Apple>" >&2
        exit 1
    fi
    NOTARY_DIR="$(mktemp -d)"
    ditto -c -k --keepParent "$APP" "$NOTARY_DIR/$APP_NAME.zip"
    NOTARY_RESULT="$(xcrun notarytool submit "$NOTARY_DIR/$APP_NAME.zip" \
        --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
    rm -rf "$NOTARY_DIR"
    if ! python3 -c 'import json,sys; sys.exit(json.loads(sys.argv[1]).get("status") != "Accepted")' "$NOTARY_RESULT"; then
        echo "✗ notarisation refusée : $NOTARY_RESULT" >&2
        echo "  Détail : xcrun notarytool log <id> --keychain-profile \"$NOTARY_PROFILE\"" >&2
        exit 1
    fi
    echo "› agrafage du ticket"
    xcrun stapler staple "$APP"
    bash "$ROOT/scripts/check-macos-signature.sh" "$APP"
fi

echo "✓ $APP (v$VERSION)"

if [[ "$MAKE_ZIP" == 1 ]]; then
    ZIP="$DIST/$APP_NAME-$VERSION.zip"
    echo "› zip de release : $ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    cat <<APPCAST
Copie ce contenu dans ton appcast.json :
{
  "version": "$VERSION",
  "notes": "Notes de version…",
  "url": "https://…/AlphaNote-$VERSION.zip",
  "minimumSystemVersion": "$MIN_MACOS"
}
APPCAST
fi
