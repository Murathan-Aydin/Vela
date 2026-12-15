#!/bin/zsh
# Fabrique Vela.dmg à distribuer : compile en Release, signe avec le certificat « Developer ID Application »,
# fait notariser par Apple puis agrafe le ticket (le .dmg s'ouvre sans alerte sur n'importe quel Mac, même hors ligne).
#
# Une seule fois avant la première utilisation, enregistrer les identifiants de notarisation dans le trousseau
# (mot de passe d'app à créer sur https://account.apple.com → Connexion et sécurité → Mots de passe d'app) :
#   xcrun notarytool store-credentials vela --apple-id <ton identifiant Apple> --team-id L266993242
#
# Usage : scripts/dmg.sh            → dist/Vela-<version>.dmg notarisé
#         scripts/dmg.sh --no-notary → signé seulement (pour essayer sur ce Mac)
set -euo pipefail
cd "${0:A:h}/.."

profile=vela
notarize=true
[[ "${1:-}" == "--no-notary" ]] && notarize=false

identity=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)
if [[ -z "$identity" ]]; then
    echo "Aucun certificat « Developer ID Application » dans le trousseau." >&2
    exit 1
fi
team=$(security find-certificate -c "$identity" -p | openssl x509 -noout -subject -nameopt multiline \
    | sed -n 's/^ *organizationalUnitName *= *//p' | head -1)
echo "Signature : $identity"

if $notarize && ! xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1; then
    echo "Identifiants de notarisation absents. Lance une fois :" >&2
    echo "  xcrun notarytool store-credentials $profile --apple-id <ton identifiant Apple> --team-id $team" >&2
    echo "(ou scripts/dmg.sh --no-notary pour un .dmg seulement signé)" >&2
    exit 1
fi

# La notarisation exige un horodatage sécurisé et refuse le droit de débogage (get-task-allow).
xcodebuild -project Vela.xcodeproj -scheme Vela -configuration Release -derivedDataPath build.noindex \
    CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM="$team" \
    OTHER_CODE_SIGN_FLAGS="--timestamp" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    build -quiet

app=build.noindex/Build/Products/Release/Vela.app
codesign --verify --deep --strict "$app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")

# Contenu du .dmg : l'app et un raccourci vers Applications (glisser-déposer pour installer).
mkdir -p dist
dmg=dist/Vela-$version.dmg
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
ditto "$app" "$staging/Vela.app"
ln -s /Applications "$staging/Applications"
rm -f "$dmg"
hdiutil create -volname Vela -srcfolder "$staging" -fs APFS -format ULFO -quiet "$dmg"
codesign --sign "$identity" --timestamp "$dmg"

if $notarize; then
    echo "Notarisation (quelques minutes)…"
    xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
    xcrun stapler staple -q "$dmg"
    spctl --assess --type open --context context:primary-signature -v "$dmg"
fi
echo "Prêt : $dmg"
