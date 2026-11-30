# Overview

 - You are not allowed to make or edit Pull Requests, Issues or any comments on this repository.

# Two-Mac deployment branch

This branch ships **one app**, `/Applications/Deskflow.app`. The monitor switching
code in `integrations/deskbridge` is built into a helper inside that app
(`Contents/Helpers/deskflow-desk-control`). It shows the desk switch (**▣ P** / **▣ W**)
in the menu bar and is also controlled from Deskflow's menus. Do not create, install or
start a separate `Deskbridge.app` or login agent for it.

Preserve the user's existing Deskflow configuration and all files under
`~/.deskbridge`; they contain per-Mac display IDs, pairing state, and keys.

When the user asks to install or deploy this branch on a Mac:

1. To install or update, run the update command in `DEPLOYMENT.md` section 1 with
   `--work` or `--personal`. It installs the newest build GitHub made from
   `feat/deskbridge-production` and needs no compiler or local checkout changes.
2. Build locally (`./scripts/deploy-macos.sh --work` or `--personal`, which needs
   Xcode and Homebrew `cmake`, `qt` and `openssl@3`) only when the user asks for it.
3. Run `./scripts/verify-macos.sh` and report each check. Do not claim that the
   monitor switch works until the user confirms the physical display changed.
4. Have the user approve Accessibility and Local Network access themselves. On first
   install they also approve the monitor's pairing prompt (**Pair Monitor** in the
   Deskflow menu) and, on the personal Mac, the firewall password prompt. Never copy
   TLS identities, fingerprints, Tizen tokens, or phone-control tokens between Macs.

Do not change the M70 address, input keys, EDID identifiers, host-role detection, or
port numbers without verifying the physical desk configuration with the user.
