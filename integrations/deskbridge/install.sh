#!/bin/bash
# Build Deskbridge, install it to /Applications, and start it at login.
# Safe to re-run; it replaces the existing install.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUNDLE_ID="com.kabir.deskbridge"
APP="/Applications/Deskbridge.app"
SUPPORT="$HOME/.deskbridge"
AGENT="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

# ---------------------------------------------------------------- which Mac
mkdir -p "$SUPPORT"
chmod 700 "$SUPPORT"

if [ "${1:-}" = "--personal" ] || [ "${1:-}" = "--work" ]; then
  ROLE="${1#--}"
  printf '%s' "$ROLE" > "$SUPPORT/role"
elif [ -f "$SUPPORT/role" ]; then
  ROLE="$(tr -d '[:space:]' < "$SUPPORT/role")"
else
  case "$(scutil --get LocalHostName)" in
    *AI-US-MAC-KT*) ROLE="work" ;;
    *)              ROLE="personal" ;;
  esac
  printf '%s' "$ROLE" > "$SUPPORT/role"
fi
say "Installing as the ${ROLE} Mac (rerun with --personal or --work to change)"

# ---------------------------------------------------------------- binary
# Build from source when there is a toolchain, otherwise use the prebuilt app that
# ships in the zip. A locked-down work Mac often has no Xcode.
cd "$REPO"
BINARY=""
if [ -d "$REPO/Sources" ] && command -v swift >/dev/null 2>&1; then
  say "Building from source"
  if swift build -c release --disable-sandbox; then
    BINARY="$(swift build -c release --disable-sandbox --show-bin-path)/Deskbridge"
  else
    say "Build failed; falling back to the prebuilt app"
  fi
fi

if [ ! -x "${BINARY:-}" ]; then
  PREBUILT="$REPO/Deskbridge.app/Contents/MacOS/Deskbridge"
  [ -x "$PREBUILT" ] || die "no Swift toolchain and no prebuilt Deskbridge.app next to this script"
  say "Using the prebuilt app (no Swift toolchain found)"
  BINARY="$PREBUILT"
fi

# ---------------------------------------------------------------- bundle
say "Installing to $APP"
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true

# Kill any Deskbridge running from somewhere other than /Applications. An old build
# left running still holds the peer port, and the new app will happily connect to it
# and then wait forever for a reply it does not understand.
pkill -f '/Deskbridge.app/Contents/MacOS/Deskbridge' 2>/dev/null || true
pkill -f "$REPO/.build" 2>/dev/null || true
sleep 1

APP_STAGE_ROOT="$(mktemp -d)"
APP_STAGE="$APP_STAGE_ROOT/Deskbridge.app"
trap 'rm -rf "$APP_STAGE_ROOT"' EXIT
mkdir -p "$APP_STAGE/Contents/MacOS" "$APP_STAGE/Contents/Resources"
cp "$BINARY" "$APP_STAGE/Contents/MacOS/Deskbridge"

if [ -f "$REPO/Resources/Info.plist" ]; then
  cp "$REPO/Resources/Info.plist" "$APP_STAGE/Contents/Info.plist"
else
  cp "$REPO/Deskbridge.app/Contents/Info.plist" "$APP_STAGE/Contents/Info.plist"
fi

codesign --force --deep --sign - "$APP_STAGE" >/dev/null 2>&1 || say "ad-hoc signing failed; continuing"
if [ -w /Applications ]; then
  rm -rf "$APP"
  ditto "$APP_STAGE" "$APP"
else
  sudo rm -rf "$APP"
  sudo ditto "$APP_STAGE" "$APP"
fi
# A zip carries Gatekeeper's quarantine flag across, which blocks an unsigned app.
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

# ---------------------------------------------------------------- firewall
# The personal Mac accepts the peer connection, and macOS silently drops inbound
# packets for an app it has not been asked about. Registering it here avoids a prompt
# that never appears for a launchd-started, ad-hoc signed app.
if [ "$ROLE" = "personal" ]; then
  FW=/usr/libexec/ApplicationFirewall/socketfilterfw
  if [ -x "$FW" ] && $FW --getglobalstate | grep -q "State = 1"; then
    say "Allowing incoming connections for Deskbridge"
    # Drop any entry pointing at an older build before adding the installed one.
    sudo "$FW" --remove "$REPO/.build/Deskbridge.app/Contents/MacOS/Deskbridge" >/dev/null 2>&1 || true
    if sudo "$FW" --add "$APP/Contents/MacOS/Deskbridge" >/dev/null 2>&1 \
       && sudo "$FW" --unblock "$APP/Contents/MacOS/Deskbridge" >/dev/null 2>&1; then
      :
    else
      say "Could not update the firewall. Add Deskbridge by hand in"
      echo "    System Settings → Network → Firewall → Options"
    fi
  fi
fi

# ---------------------------------------------------------------- login item
say "Registering the login agent"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$BUNDLE_ID</string>
  <key>ProgramArguments</key>
  <array><string>$APP/Contents/MacOS/Deskbridge</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardErrorPath</key><string>$SUPPORT/launchd.log</string>
  <key>StandardOutPath</key><string>$SUPPORT/launchd.log</string>
</dict>
</plist>
PLIST

# ---------------------------------------------------------------- LAN pairing
# Switching sends absolute input keys to the monitor over the LAN, which needs a
# one-time approval on the panel.
if [ ! -s "$SUPPORT/tizen-token" ]; then
  echo
  say "Pairing with the M70 over the LAN"
  echo "Watch the monitor and approve the prompt. Skip with ctrl-c; you can pair"
  echo "later with: /Applications/Deskbridge.app/Contents/MacOS/Deskbridge --pair"
  "$APP/Contents/MacOS/Deskbridge" --pair || true
fi

launchctl bootstrap "gui/$(id -u)" "$AGENT" 2>/dev/null || launchctl load -w "$AGENT" 2>/dev/null || true
launchctl kickstart -k "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || open -a "$APP"

echo
say "Done. Look for ▣ in the menu bar."
echo "   ⌃⌥⌘1  make the Personal Mac primary"
echo "   ⌃⌥⌘2  make the Work Mac primary"
echo
echo "macOS will ask to let Deskbridge find devices on the local network. Allow it,"
echo "or the two Macs cannot hand the monitor to each other."
