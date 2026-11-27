#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
# Install the single Deskflow.app and retire the old standalone Deskbridge.
# Deskflow settings and ~/.deskbridge (keys, pins, pairing) are left in place.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE="${DESKFLOW_SOURCE_APP:-$HERE/Deskflow.app}"
APPS="/Applications"
APP="/Applications/Deskflow.app"
OLD_APP="/Applications/Deskbridge.app"
HELPER="$APP/Contents/Helpers/deskflow-desk-control"
SUPPORT="$HOME/.deskbridge"
AGENTS="$HOME/Library/LaunchAgents"
OLD_LABEL="com.kabir.deskbridge"
LOGIN_LABEL="org.deskflow.deskflow.login"
FIREWALL=/usr/libexec/ApplicationFirewall/socketfilterfw
BUNDLE_ID="org.deskflow.deskflow"

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
warn() { printf '\033[33mwarning:\033[0m %s\n' "$1" >&2; }
die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

# Use sudo only when /Applications is not writable.
as_owner() {
  if [ -w "$APPS" ]; then "$@"; else sudo "$@"; fi
}

cdhash() {
  codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'
}

case "${1:-}" in
  --personal) ROLE="personal" ;;
  --work) ROLE="work" ;;
  *) die "launch Install Personal Mac.command or Install Work Mac.command" ;;
esac

[ "$(uname -m)" = "arm64" ] || die "this package is for Apple silicon"
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ] || die "macOS 15 or newer is required"
[ -x "$SOURCE/Contents/Helpers/deskflow-desk-control" ] || die "Deskflow.app with desk control was not found at $SOURCE"
codesign --verify --deep --strict "$SOURCE" || die "the packaged app has a broken signature"
[ ! "$SOURCE" -ef "$APP" ] || die "run the installer from the disk image, not on the installed app"

say "Installing Deskflow for the $ROLE Mac"
mkdir -p "$SUPPORT"
chmod 700 "$SUPPORT"
printf '%s' "$ROLE" >"$SUPPORT/role"

say "Stopping Deskflow and any old Deskbridge"
launchctl bootout "gui/$(id -u)/$LOGIN_LABEL" 2>/dev/null || true
launchctl bootout "gui/$(id -u)/$OLD_LABEL" 2>/dev/null || true
rm -f "${AGENTS:?}/${OLD_LABEL:?}.plist"
pkill -x Deskflow 2>/dev/null || true
pkill -x deskflow-core 2>/dev/null || true
pkill -f '/Contents/Helpers/deskflow-desk-control' 2>/dev/null || true
pkill -f '/Deskbridge.app/Contents/MacOS/Deskbridge' 2>/dev/null || true
sleep 1

OLD_HASH=""
if [ -d "$APP" ]; then OLD_HASH="$(cdhash "$APP" || true)"; fi

say "Copying Deskflow.app to $APPS"
as_owner rm -rf "/Applications/Deskflow.app"
as_owner ditto "$SOURCE" "$APP"
as_owner xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
codesign --verify --deep --strict "$APP" || die "the installed app failed signature verification"

if [ -d "$OLD_APP" ]; then
  say "Moving the old Deskbridge.app to the Trash"
  if [ -x "$FIREWALL" ] && "$FIREWALL" --listapps 2>/dev/null | grep -q "Deskbridge.app"; then
    sudo "$FIREWALL" --remove "$OLD_APP/Contents/MacOS/Deskbridge" >/dev/null 2>&1 || true
  fi
  TRASHED="$HOME/.Trash/Deskbridge-$(date +%Y%m%d-%H%M%S).app"
  as_owner mv "$OLD_APP" "$TRASHED" || warn "could not move $OLD_APP; delete it by hand"
fi

# An ad-hoc signed rebuild looks like a different app to macOS: the old
# Accessibility switch stays on but no longer works. Clear it so macOS asks again.
if [ -n "$OLD_HASH" ] && [ "$OLD_HASH" != "$(cdhash "$APP" || true)" ]; then
  say "Clearing the outdated Accessibility entry for Deskflow"
  tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 \
    || warn "remove Deskflow from the Accessibility list by hand, then add it again"
fi

LINK_OK=true
say "Testing the encrypted link with this Mac's keys"
"$HELPER" --tls-selftest || LINK_OK=false

# Only the personal Mac accepts incoming desk control connections.
if [ "$ROLE" = "personal" ] && [ -x "$FIREWALL" ] && "$FIREWALL" --getglobalstate | grep -q "State = 1"; then
  say "Allowing incoming connections (macOS may ask for your password)"
  for binary in "$HELPER" "$APP/Contents/MacOS/Deskflow" "$APP/Contents/MacOS/deskflow-core"; do
    if ! { sudo "$FIREWALL" --add "$binary" && sudo "$FIREWALL" --unblockapp "$binary"; } >/dev/null 2>&1; then
      warn "allow Deskflow in System Settings > Network > Firewall > Options"
      break
    fi
  done
fi

say "Starting Deskflow at login"
mkdir -p "$AGENTS"
cat >"$AGENTS/$LOGIN_LABEL.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LOGIN_LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/usr/bin/open</string><string>$APP</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST
launchctl bootstrap "gui/$(id -u)" "$AGENTS/$LOGIN_LABEL.plist" 2>/dev/null \
  || warn "could not register the login item; it will load at the next login"
open "$APP"

echo
if [ "$LINK_OK" = false ]; then
  die "Deskflow is installed, but the encrypted link test failed (see the message above)"
fi
say "Installed. There is one app: $APP"
echo "   1. Turn Deskflow on in System Settings > Privacy & Security > Accessibility."
echo "      It starts on its own once the switch is on."
echo "   2. Allow Local Network access if macOS asks."
if [ ! -s "$SUPPORT/tizen-token" ]; then
  echo "   3. In the Deskflow menu, choose Pair Monitor and approve the prompt on the screen."
fi
