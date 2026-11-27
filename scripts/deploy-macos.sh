#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
# Build this branch, package it, and install it on this Mac.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

case "${1:-}" in
  --personal | --work) ROLE="$1" ;;
  *) die "usage: $0 --personal | --work" ;;
esac

"$ROOT/scripts/build-macos-dmg.sh"
DESKFLOW_SOURCE_APP="$ROOT/build-deploy-stage/Deskflow.app" "$ROOT/packaging/macos/install.sh" "$ROLE"
