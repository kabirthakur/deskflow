#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
set -u

failures=0
check() {
  label="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    printf '✓ %s\n' "$label"
  else
    printf '✗ %s\n' "$label"
    failures=$((failures + 1))
  fi
}

check "Deskflow app" test -d /Applications/Deskflow.app
check "Deskbridge app" test -x /Applications/Deskbridge.app/Contents/MacOS/Deskbridge
check "Deskbridge login agent" launchctl print "gui/$(id -u)/com.kabir.deskbridge"

if [ -x /Applications/Deskbridge.app/Contents/MacOS/Deskbridge ]; then
  echo
  /Applications/Deskbridge.app/Contents/MacOS/Deskbridge --status
fi

if [ "$failures" -ne 0 ]; then
  echo
  echo "$failures deployment check(s) failed."
  exit 1
fi
