#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
# Build and install this Deskflow branch plus its Deskbridge companion.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build-deploy"
STAGE="$ROOT/build-deploy-stage"
ROLE=""

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

case "${1:-}" in
  --personal) ROLE="personal" ;;
  --work) ROLE="work" ;;
  "")
    case "$(scutil --get LocalHostName 2>/dev/null || hostname)" in
      *AI-US-MAC-KT*) ROLE="work" ;;
      *) ROLE="personal" ;;
    esac
    ;;
  *) die "usage: $0 [--personal|--work]" ;;
esac

[ "$(uname -s)" = "Darwin" ] || die "this installer is for macOS"
say "Deploying the ${ROLE} Mac from $(git -C "$ROOT" rev-parse --short HEAD)"

missing=()
for tool in cmake make swift; do
  command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
done
command -v qtpaths6 >/dev/null 2>&1 || missing+=("qt")

if [ "${#missing[@]}" -gt 0 ]; then
  command -v brew >/dev/null 2>&1 || die "missing ${missing[*]}; install Xcode and Homebrew, then rerun"
  say "Installing build dependencies with Homebrew"
  brew install cmake qt openssl@3
fi

say "Configuring Deskflow"
cmake -S "$ROOT" -B "$BUILD" -G "Unix Makefiles" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_INSTALLER=OFF \
  -DBUILD_TESTS=OFF

say "Building Deskflow"
cmake --build "$BUILD" --parallel "$(sysctl -n hw.logicalcpu 2>/dev/null || echo 4)"

say "Bundling Deskflow and its Qt libraries"
cmake -E remove_directory "$STAGE"
cmake --install "$BUILD" --prefix "$STAGE"
[ -d "$STAGE/Deskflow.app" ] || die "the Deskflow app bundle was not produced"
QT_DEPLOY="$(command -v macdeployqt || true)"
[ -x "$QT_DEPLOY" ] || die "macdeployqt was not found; install Homebrew qt"
"$QT_DEPLOY" "$STAGE/Deskflow.app" -always-overwrite -hardened-runtime -codesign=-
codesign --force --deep --sign - "$STAGE/Deskflow.app"
codesign --verify --deep --strict "$STAGE/Deskflow.app"

say "Installing Deskflow to /Applications"
pkill -x Deskflow 2>/dev/null || true
pkill -x deskflow-core 2>/dev/null || true
if [ -w /Applications ]; then
  cmake -E remove_directory /Applications/Deskflow.app
  ditto "$STAGE/Deskflow.app" /Applications/Deskflow.app
else
  sudo cmake -E remove_directory /Applications/Deskflow.app
  sudo ditto "$STAGE/Deskflow.app" /Applications/Deskflow.app
fi
codesign --force --deep --sign - /Applications/Deskflow.app >/dev/null 2>&1 || true
xattr -dr com.apple.quarantine /Applications/Deskflow.app 2>/dev/null || true

say "Installing encrypted monitor handoff"
"$ROOT/integrations/deskbridge/install.sh" "--$ROLE"

open -a /Applications/Deskflow.app

echo
say "Deployment complete"
echo "Run: $ROOT/scripts/verify-macos.sh"
if [ "$ROLE" = "personal" ]; then
  echo "Phone control: /Applications/Deskbridge.app/Contents/MacOS/Deskbridge --control-url"
fi
echo "If macOS prompts, allow Accessibility and Local Network access."
