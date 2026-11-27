#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
# Check an installed Deskflow. Prints no secrets.
set -u

APP="/Applications/Deskflow.app"
HELPER="$APP/Contents/Helpers/deskflow-desk-control"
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
absent() { [ ! -e "$1" ]; }
not_loaded() { ! launchctl print "gui/$(id -u)/$1" >/dev/null 2>&1; }

check "Deskflow.app installed" test -d "$APP"
check "Desk control is inside Deskflow.app" test -x "$HELPER"
check "Code signature" codesign --verify --deep --strict "$APP"
check "No separate Deskbridge.app" absent /Applications/Deskbridge.app
check "No old Deskbridge login agent" not_loaded com.kabir.deskbridge
check "Deskflow starts at login" launchctl print "gui/$(id -u)/org.deskflow.deskflow.login"
check "Keyboard and mouse engine opens" "$APP/Contents/MacOS/deskflow-core" --version
check "Deskflow running" pgrep -x Deskflow
check "Desk control running" pgrep -f "$HELPER --embedded"
check "Encrypted link self-test" "$HELPER" --tls-selftest

if [ -x "$HELPER" ]; then
  echo
  "$HELPER" --status
fi

if [ "$failures" -ne 0 ]; then
  echo
  echo "$failures check(s) failed."
  exit 1
fi
