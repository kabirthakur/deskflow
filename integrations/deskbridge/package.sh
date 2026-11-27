#!/bin/bash
# Build a universal Deskbridge.app and zip it up with the source and installer, ready
# to carry to the other Mac. Lands in ~/Downloads/Deskbridge.zip.
#
# The prebuilt app is included so the zip still installs on a Mac with no Xcode.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STAGE="$(mktemp -d)/Deskbridge"
ZIP="$HOME/Downloads/Deskbridge.zip"

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
trap 'rm -rf "$(dirname "$STAGE")"' EXIT

say "Building a universal binary"
cd "$REPO"
swift build -c release --disable-sandbox --arch arm64 --arch x86_64
BINARY="$(swift build -c release --disable-sandbox --arch arm64 --arch x86_64 --show-bin-path)/Deskbridge"

say "Assembling the app bundle"
APP="$STAGE/Deskbridge.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/Deskbridge"
cp "$REPO/Resources/Info.plist" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || say "ad-hoc signing failed; continuing"

say "Copying the source and installer"
cp "$REPO/install.sh" "$REPO/package.sh" "$REPO/README.md" "$REPO/Package.swift" "$STAGE/"
mkdir -p "$STAGE/Sources" "$STAGE/Resources"
cp -R "$REPO/Sources/Deskbridge" "$STAGE/Sources/"
cp "$REPO/Resources/Info.plist" "$STAGE/Resources/"
[ -d "$REPO/reference" ] && cp -R "$REPO/reference" "$STAGE/"

say "Zipping"
mkdir -p "$HOME/Downloads"
rm -f "$ZIP"
# ditto keeps the code signature and resource forks intact; plain zip can mangle them.
ditto -c -k --sequesterRsrc --keepParent "$STAGE" "$ZIP"

echo
say "$ZIP"
echo "   $(lipo -archs "$APP/Contents/MacOS/Deskbridge") · $(du -h "$ZIP" | cut -f1)"
echo
echo "On the other Mac: unzip, then run ./install.sh from the Deskbridge folder."
echo "It has no secrets in it; the installer pairs with the M70 over the LAN."
