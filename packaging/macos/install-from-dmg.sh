#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
set -euo pipefail

VOLUME="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROLE=""

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

case "${1:-}" in
  --personal) ROLE="personal" ;;
  --work) ROLE="work" ;;
  *) die "launch Install Personal Mac.command or Install Work Mac.command" ;;
esac

DESKFLOW_SOURCE="$VOLUME/Deskflow.app"
[ -d "$DESKFLOW_SOURCE" ] || die "Deskflow.app is missing from the disk image"
[ -x "$VOLUME/.deskbridge-install.sh" ] || die "the Deskbridge installer is missing from the disk image"

say "Stopping the installed Deskflow and Deskbridge"
pkill -x Deskflow 2>/dev/null || true
pkill -x deskflow-core 2>/dev/null || true
launchctl bootout "gui/$(id -u)/com.kabir.deskbridge" 2>/dev/null || true
pkill -f '/Deskbridge.app/Contents/MacOS/Deskbridge' 2>/dev/null || true
sleep 1

say "Installing Deskflow to /Applications"
if [ -w /Applications ]; then
  rm -rf /Applications/Deskflow.app
  ditto "$DESKFLOW_SOURCE" /Applications/Deskflow.app
else
  sudo rm -rf /Applications/Deskflow.app
  sudo ditto "$DESKFLOW_SOURCE" /Applications/Deskflow.app
fi
xattr -dr com.apple.quarantine /Applications/Deskflow.app 2>/dev/null || true
codesign --verify --deep --strict /Applications/Deskflow.app

say "Installing Deskbridge for the $ROLE Mac"
"$VOLUME/.deskbridge-install.sh" "--$ROLE"

open -a /Applications/Deskflow.app
echo
say "Installation complete"
echo "Deskflow and Deskbridge were replaced; existing settings and ~/.deskbridge were preserved."
echo "If macOS prompts, allow Accessibility and Local Network access."
