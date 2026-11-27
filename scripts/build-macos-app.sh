#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
# Build one self-contained Deskflow.app, with desk control inside it, into
# build-deploy-stage/. Compiler output goes to build-deploy/build.log.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build-deploy"
STAGE="$ROOT/build-deploy-stage"
LOG="$BUILD/build.log"
APP="$STAGE/Deskflow.app"
PACKAGE="$ROOT/integrations/deskbridge"
HELPER="$APP/Contents/Helpers/deskflow-desk-control"

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

# Run one build step quietly; show the end of the log only if it fails.
step() {
  say "$1"
  shift
  if ! "$@" >>"$LOG" 2>&1; then
    tail -n 60 "$LOG" >&2
    die "that step failed; the full log is $LOG"
  fi
}

[ "$(uname -s)" = "Darwin" ] || die "building requires macOS"
[ "$(uname -m)" = "arm64" ] || die "this build targets Apple silicon"

missing=()
for tool in cmake make swift macdeployqt; do
  command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
done
if [ "${#missing[@]}" -gt 0 ]; then
  die "missing: ${missing[*]}. Install Xcode, then run: brew install cmake qt openssl@3"
fi

mkdir -p "$BUILD"
: >"$LOG"
JOBS="$(sysctl -n hw.logicalcpu 2>/dev/null || echo 4)"

step "Configuring Deskflow" cmake -S "$ROOT" -B "$BUILD" -G "Unix Makefiles" \
  -DCMAKE_BUILD_TYPE=Release -DBUILD_INSTALLER=OFF -DBUILD_TESTS=OFF
step "Building Deskflow (this takes a few minutes)" cmake --build "$BUILD" --parallel "$JOBS"
rm -rf "${STAGE:?}"
step "Staging the app" cmake --install "$BUILD" --prefix "$STAGE"
[ -d "$APP" ] || die "Deskflow.app was not produced"
# Homebrew splits Qt into several packages, and some plugins only look for their
# framework in "lib" beside the staged app. Point that at Homebrew while bundling;
# otherwise macdeployqt leaves out QtSvg (every icon goes blank) and only logs it.
QT_LIBS="$(brew --prefix 2>/dev/null || echo /opt/homebrew)/lib"
[ -e "$QT_LIBS/QtSvg.framework" ] || die "QtSvg was not found in $QT_LIBS. Run: brew install qt"
ln -s "$QT_LIBS" "$STAGE/lib"
# macdeployqt only rewrites the main program unless the others are named, so the
# core would keep loading Qt from Homebrew and fail on a Mac that has none.
step "Bundling Qt" macdeployqt "$APP" -always-overwrite \
  -executable="$APP/Contents/MacOS/deskflow-core" -codesign=-
unlink "$STAGE/lib"
[ -e "$APP/Contents/Frameworks/QtSvg.framework/Versions/A/QtSvg" ] \
  || die "QtSvg was not bundled, so icons would be blank; see $LOG"

step "Building desk control" swift build --package-path "$PACKAGE" -c release --disable-sandbox
BIN_DIR="$(swift build --package-path "$PACKAGE" -c release --disable-sandbox --show-bin-path 2>>"$LOG")"
[ -x "$BIN_DIR/deskflow-desk-control" ] || die "the desk control binary is missing"
mkdir -p "$APP/Contents/Helpers"
cp "$BIN_DIR/deskflow-desk-control" "$HELPER"

step "Signing" codesign --force --deep --sign - "$APP"
step "Checking the signature" codesign --verify --deep --strict "$APP"

# The app must run on a Mac without Homebrew: no file in it may load from there.
say "Checking that the app is self-contained"
leaks=0
while IFS= read -r -d '' binary; do
  file -b "$binary" | grep -q 'Mach-O' || continue
  # A library's own install name is not something it loads.
  own="$(otool -D "$binary" | tail -n +2)"
  outside="$(otool -L "$binary" | tail -n +2 | awk '{print $1}' \
    | grep -E '^/(opt/homebrew|usr/local)/' | grep -vxF -e "${own:-none}" || true)"
  if [ -n "$outside" ]; then
    printf '%s loads from outside the app:\n%s\n' "${binary#"$STAGE/"}" "$outside" >&2
    leaks=$((leaks + 1))
  fi
done < <(find "$APP/Contents" -type f -print0)
[ "$leaks" -eq 0 ] || die "$leaks file(s) in the app depend on this Mac's Homebrew"
loaded="$(DYLD_PRINT_LIBRARIES=1 "$APP/Contents/MacOS/deskflow-core" --version 2>&1)" \
  || { printf '%s\n' "$loaded" >&2; die "the keyboard and mouse engine does not open"; }
if grep -E ' /(opt/homebrew|usr/local)/' <<<"$loaded" >&2; then
  die "the keyboard and mouse engine loaded libraries from Homebrew"
fi

# Use a throwaway folder so the test never touches the real keys.
SELFTEST_DIR="$(mktemp -d)"
trap 'rm -rf "${SELFTEST_DIR:?}"' EXIT
say "Testing the encrypted link"
DESKFLOW_DESK_DIR="$SELFTEST_DIR" "$HELPER" --tls-selftest || die "the TLS self-test failed"

say "Built $APP"
