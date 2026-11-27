#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
# Build a self-contained Apple-silicon DMG for both Deskflow and Deskbridge.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build-deploy"
STAGE="$ROOT/build-deploy-stage"
DIST="$ROOT/dist"
OUTPUT="$DIST/Deskflow-Deskbridge-macos-arm64.dmg"
REUSE_BUILD=false

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

case "${1:-}" in
  --reuse-build) REUSE_BUILD=true ;;
  "") ;;
  *) die "usage: $0 [--reuse-build]" ;;
esac

[ "$(uname -s)" = "Darwin" ] || die "DMG packaging requires macOS"
[ "$(uname -m)" = "arm64" ] || die "this package target is Apple silicon"

if [ "$REUSE_BUILD" = false ] || [ ! -d "$STAGE/Deskflow.app" ]; then
  command -v cmake >/dev/null 2>&1 || die "cmake is required to build the package"
  command -v macdeployqt >/dev/null 2>&1 || die "Homebrew Qt with macdeployqt is required"
  say "Configuring Deskflow"
  cmake -S "$ROOT" -B "$BUILD" -G "Unix Makefiles" \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_INSTALLER=OFF -DBUILD_TESTS=OFF
  say "Building Deskflow"
  cmake --build "$BUILD" --parallel "$(sysctl -n hw.logicalcpu 2>/dev/null || echo 4)"
  cmake -E remove_directory "$STAGE"
  cmake --install "$BUILD" --prefix "$STAGE"
  macdeployqt "$STAGE/Deskflow.app" -always-overwrite -hardened-runtime -codesign=-
fi

[ -d "$STAGE/Deskflow.app" ] || die "the staged Deskflow app is missing"
codesign --force --deep --sign - "$STAGE/Deskflow.app"
codesign --verify --deep --strict "$STAGE/Deskflow.app"

DESKBRIDGE_BIN="$ROOT/integrations/deskbridge/.build/release/Deskbridge"
if [ "$REUSE_BUILD" = false ] || [ ! -x "$DESKBRIDGE_BIN" ]; then
  say "Building Deskbridge"
  swift build --package-path "$ROOT/integrations/deskbridge" -c release --disable-sandbox --skip-update
  DESKBRIDGE_BIN="$(swift build --package-path "$ROOT/integrations/deskbridge" -c release --disable-sandbox --show-bin-path)/Deskbridge"
else
  say "Reusing the release Deskbridge build"
fi
[ -x "$DESKBRIDGE_BIN" ] || die "the Deskbridge binary is missing"

PACKAGE_ROOT="$(mktemp -d)"
trap 'rm -rf "$PACKAGE_ROOT"' EXIT
VOLUME="$PACKAGE_ROOT/Deskflow + Deskbridge"
mkdir -p "$VOLUME/Deskbridge.app/Contents/MacOS" "$VOLUME/Deskbridge.app/Contents/Resources"

say "Assembling the disk image"
ditto "$STAGE/Deskflow.app" "$VOLUME/Deskflow.app"
cp "$DESKBRIDGE_BIN" "$VOLUME/Deskbridge.app/Contents/MacOS/Deskbridge"
cp "$ROOT/integrations/deskbridge/Resources/Info.plist" "$VOLUME/Deskbridge.app/Contents/Info.plist"
codesign --force --deep --sign - "$VOLUME/Deskbridge.app" >/dev/null

cp "$ROOT/packaging/macos/install-from-dmg.sh" "$VOLUME/.install.sh"
cp "$ROOT/integrations/deskbridge/install.sh" "$VOLUME/.deskbridge-install.sh"
cp "$ROOT/packaging/macos/Install Personal Mac.command" "$VOLUME/"
cp "$ROOT/packaging/macos/Install Work Mac.command" "$VOLUME/"
cp "$ROOT/packaging/macos/DMG-README.md" "$VOLUME/README.md"
chmod +x "$VOLUME/.install.sh" "$VOLUME/.deskbridge-install.sh" "$VOLUME"/*.command
ln -s /Applications "$VOLUME/Applications"

mkdir -p "$DIST"
rm -f "$OUTPUT"
hdiutil create -quiet -volname "Deskflow + Deskbridge" -srcfolder "$VOLUME" -ov -format UDZO "$OUTPUT"
(
  cd "$DIST"
  shasum -a 256 "$(basename "$OUTPUT")" > "$(basename "$OUTPUT").sha256"
)

say "Created $OUTPUT"
du -h "$OUTPUT"
