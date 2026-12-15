#!/bin/zsh
# Compile Vela en Release et l'installe dans /Applications.
# Signature : le certificat « Developer ID Application » s'il est dans le trousseau (compte développeur payant,
# exigé par 1Password pour relier son extension), sinon le certificat « Apple Development » de project.yml.
set -euo pipefail
cd "${0:A:h}/.."

signing=()
identity=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)
if [[ -n "$identity" ]]; then
    # L'équipe est l'unité d'organisation (OU) du certificat.
    team=$(security find-certificate -c "$identity" -p | openssl x509 -noout -subject -nameopt multiline \
        | sed -n 's/^ *organizationalUnitName *= *//p' | head -1)
    echo "Signature : $identity (équipe $team)"
    signing=(CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM="$team")
else
    echo "Signature : Apple Development (aucun certificat Developer ID dans le trousseau)"
fi

xcodebuild -project Vela.xcodeproj -scheme Vela -configuration Release -derivedDataPath build.noindex \
    "${signing[@]}" build -quiet

app=build.noindex/Build/Products/Release/Vela.app
codesign --verify --strict "$app"
codesign -dvv "$app" 2>&1 | grep -E "^Authority=(Developer ID Application|Apple Development)|^TeamIdentifier"

# Vela doit être fermée pour être remplacée.
if pgrep -xq Vela; then
    osascript -e 'tell application "Vela" to quit'
    while pgrep -xq Vela; do sleep 0.5; done
fi
ditto "$app" /Applications/Vela.app
open /Applications/Vela.app
echo "Installée dans /Applications/Vela.app"
