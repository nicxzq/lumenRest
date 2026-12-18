#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

app="dist/LumenRest.app"
dmg="dist/LumenRest.dmg"

./scripts/build.sh release

rm -rf "$app"
rm -f "$dmg"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/LumenApp "$app/Contents/MacOS/LumenApp"
chmod +x "$app/Contents/MacOS/LumenApp"
cp packaging/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
swift scripts/generate_icon.swift "$app/Contents/Resources/AppIcon.icns"
printf '%s' 'APPL????' > "$app/Contents/PkgInfo"

codesign --force --deep --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"

staging="$(mktemp -d "${TMPDIR:-/tmp}/lumenrest-dmg.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
ditto "$app" "$staging/LumenRest.app"
ln -s /Applications "$staging/Applications"
hdiutil create -volname "LumenRest" -srcfolder "$staging" -ov -format UDZO "$dmg"
rm -rf "$staging"
trap - EXIT HUP INT TERM

hdiutil verify "$dmg"
