#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
# Build the Apple-silicon Deskflow disk image into dist/.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build-deploy-stage/Deskflow.app"
DIST="$ROOT/dist"
OUTPUT="$DIST/Deskflow-macos-arm64.dmg"

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

case "${1:-}" in
  --reuse-build) [ -d "$APP" ] || die "there is no staged app to reuse" ;;
  "") "$ROOT/scripts/build-macos-app.sh" ;;
  *) die "usage: $0 [--reuse-build]" ;;
esac
[ -x "$APP/Contents/Helpers/deskflow-desk-control" ] || die "the staged app has no desk control inside"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT
VOLUME="$WORK/Deskflow"
mkdir -p "$VOLUME"

say "Assembling the disk image"
ditto "$APP" "$VOLUME/Deskflow.app"
cp "$ROOT/packaging/macos/install.sh" "$VOLUME/.install.sh"
cp "$ROOT/packaging/macos/Install Personal Mac.command" "$VOLUME/"
cp "$ROOT/packaging/macos/Install Work Mac.command" "$VOLUME/"
cp "$ROOT/packaging/macos/DMG-README.md" "$VOLUME/README.md"
cp "$ROOT/scripts/verify-macos.sh" "$VOLUME/verify-macos.sh"
chmod +x "$VOLUME/.install.sh" "$VOLUME"/*.command

mkdir -p "$DIST"
hdiutil create -quiet -volname "Deskflow" -srcfolder "$VOLUME" -ov -format UDZO "$OUTPUT"
(
  cd "$DIST"
  shasum -a 256 "$(basename "$OUTPUT")" >"$(basename "$OUTPUT").sha256"
)

say "Created $OUTPUT ($(du -h "$OUTPUT" | cut -f1 | tr -d ' '))"
