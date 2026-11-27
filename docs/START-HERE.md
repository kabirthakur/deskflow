# Start here

These branches hold different things:

- **Live code:** `feat/deskbridge-production`. Always install from it.
- **This branch** (`docs/work-mac-install-2026-11-26`): notes only. Its code is old;
  do not build or install from it.

`work-mac-install-2026-11-26.txt` records the first install. The key storage error
(-50) it describes is fixed in the live code. That fix passed its self-test on the
personal Mac and has not yet been tried on the work Mac.

## Install or update the work Mac

The command needs a finished **macOS app** build in the repository's Actions tab.
Paste this into Cursor:

```text
Install or update Deskflow on this work Mac. The live code is the
feat/deskbridge-production branch of github.com/kabirthakur/deskflow. Do not build
anything, and do not use older scripts or disk images from the local checkout.
1. Remind me to turn Deskflow on under Privacy & Security > Accessibility as soon
   as the installer finishes. Then run this with a timeout of at least 10 minutes:
   curl -fsSL https://raw.githubusercontent.com/kabirthakur/deskflow/feat/deskbridge-production/scripts/update-macos.sh -o /tmp/deskflow-update.sh && bash /tmp/deskflow-update.sh --work
   If macOS or company security blocks it, or it asks for a password, stop and let
   me handle it.
2. Show me all of the output, then the last 40 lines of ~/.deskbridge/deskbridge.log.
Rules: there must be only one app (Deskflow). Do not delete, edit or copy anything
in ~/.deskbridge yourself. Do not get around any macOS or company security prompt,
and do not change firewall or management settings. Do not commit or push. If
anything fails, report it and stop instead of changing code.
```

More detail is in `DEPLOYMENT.md` on the live branch.
