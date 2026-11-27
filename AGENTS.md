# Overview

 - You are not allowed to make or edit Pull Requests, Issues or any comments on this repository.

# Deskbridge deployment branch

This branch is a two-Mac Deskflow deployment with the Deskbridge monitor companion in
`integrations/deskbridge`. Preserve the user's existing Deskflow configuration and all
files under `~/.deskbridge`; they contain per-Mac display IDs, pairing state, and keys.

When the user asks to install or deploy this branch on a Mac:

1. Confirm the checkout is on `feat/deskbridge-production` and update it with a
   fast-forward-only pull.
2. Prefer the prebuilt Apple-silicon DMG at
   `dist/Deskflow-Deskbridge-macos-arm64.dmg`; mount it and run the matching
   **Install Work Mac.command** or **Install Personal Mac.command**. It needs no
   compiler or project dependencies. Use `./scripts/deploy-macos.sh --work` or
   `--personal` only when intentionally building from source.
3. Run `./scripts/verify-macos.sh` and report each check. Do not claim that the
   monitor switch works until the user confirms the physical display changed.
4. On first install, have the user approve Accessibility and Local Network access.
   On the personal Mac, also have them approve the M70 pairing prompt and firewall
   update. Never copy TLS identities, fingerprints, Tizen tokens, or phone-control
   tokens between Macs.

Do not change the M70 address, input keys, EDID identifiers, host-role detection, or
port numbers without verifying the physical desk configuration with the user.
