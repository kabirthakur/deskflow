#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
# Install the newest Deskflow that GitHub built from feat/deskbridge-production.
# Nothing is compiled. The first run on a Mac needs --personal or --work; later
# runs remember it. Add --force to reinstall the same build.
set -euo pipefail

REPO="kabirthakur/deskflow"
BASE="https://github.com/$REPO/releases/download/macos-latest"
NAME="Deskflow-macos-arm64.dmg"
SUPPORT="$HOME/.deskbridge"
STAMP="$SUPPORT/installed-build"
APP="/Applications/Deskflow.app"
HELPER="$APP/Contents/Helpers/deskflow-desk-control"

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

ROLE=""
FORCE=false
for argument in "$@"; do
  case "$argument" in
    --personal | --work) ROLE="$argument" ;;
    --force) FORCE=true ;;
    *) die "usage: $0 [--personal | --work] [--force]" ;;
  esac
done
if [ -z "$ROLE" ] && [ -s "$SUPPORT/role" ]; then ROLE="--$(cat "$SUPPORT/role")"; fi
case "$ROLE" in
  --personal | --work) ;;
  *) die "say which Mac this is: --personal or --work" ;;
esac
[ "$(uname -s)" = "Darwin" ] || die "this installs on macOS only"

WORK="$(mktemp -d)"
MOUNT="$WORK/mount"
MOUNTED=false
cleanup() {
  if [ "$MOUNTED" = true ] && ! hdiutil detach "$MOUNT" -quiet; then
    echo "Eject the Deskflow disk image by hand." >&2
    return
  fi
  rm -rf "${WORK:?}"
}
trap cleanup EXIT

fetch() {
  curl --proto '=https' --retry 3 -fsSL -o "$WORK/$1" "$BASE/$1" \
    || die "could not download $1. Check for a finished build at https://github.com/$REPO/releases"
}

say "Checking for the newest build"
fetch "$NAME.sha256"
if [ "$FORCE" = false ] && [ -d "$APP" ] && cmp -s "$WORK/$NAME.sha256" "$STAMP"; then
  say "Deskflow is already up to date"
  exit 0
fi

say "Downloading Deskflow"
fetch "$NAME"
(cd "$WORK" && shasum -a 256 -c "$NAME.sha256") \
  || die "the download does not match its checksum; try again in a minute"

mkdir -p "$MOUNT"
hdiutil attach "$WORK/$NAME" -nobrowse -readonly -quiet -mountpoint "$MOUNT"
MOUNTED=true
bash "$MOUNT/.install.sh" "$ROLE"
cp "$WORK/$NAME.sha256" "$STAMP"

echo
say "Waiting up to 3 minutes for Deskflow to be turned on under Accessibility"
for _ in $(seq 1 36); do
  pgrep -f "$HELPER --embedded" >/dev/null 2>&1 && break
  sleep 5
done
sleep 3
bash "$MOUNT/verify-macos.sh"
