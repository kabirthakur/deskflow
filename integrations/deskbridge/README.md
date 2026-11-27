# Deskbridge

Two hotkeys that move the 43" Samsung Smart M70D between Kabir's personal MacBook Pro
and the work Mac, cleanly, from either keyboard.

```
⌃⌥⌘1   make the Personal Mac primary
⌃⌥⌘2   make the Work Mac primary
```

Install it on both Macs. Deskflow keeps doing keyboard and mouse; Deskbridge only
deals with the monitor. It is a menu-bar app with no window.

## The desk

| | Personal MacBook Pro | Work Mac |
| --- | --- | --- |
| M70 port | HDMI2 | USB-C |
| Deskflow role | client | server |
| Deskbridge link | listens on 17832 | dials in |

The personal Mac is the one that accepts the connection. The work Mac is MDM-managed:
its firewall runs stealth mode and silently drops inbound packets for any app that has
not been explicitly approved, which needs admin rights there. Outbound is unrestricted,
so it dials out instead. Flip `Config.listeningSide` if that ever changes.

The M70 also has a C27F390 beside it and the personal Mac's built-in display.
Deskbridge never touches those, and it refuses to disconnect a built-in display or
the last remaining one.

## What "primary" means, and why it takes three steps

Pressing a hotkey runs one ordered sequence:

1. **The Mac losing the monitor software-disconnects it.** The cable stays plugged;
   WindowServer just stops using the panel. This is what kills the ghost screen that
   used to break Deskflow's mouse flow.
2. **The panel switches input** to the winning Mac's port.
3. **The winning Mac software-reconnects it** and the arrangement comes back.

Step 1 must come first. If the input moves while the losing Mac still holds the
display, that Mac can drop it out of WindowServer entirely and lose the numeric
display id it needs to get the panel back later. That is why the two Macs talk to
each other over their own link and wait for an acknowledgement — Deskflow can relay
a keypress but never tells you it landed.

Either Mac can start the sequence. Whichever one the cursor happens to be on
receives the hotkey, and it drives both halves from there.

### Each Mac also corrects itself

The handshake is what makes a switch fast and correctly ordered, but it is not what
makes it correct. Every ten seconds each Mac checks **claimed ownership**
(`~/.deskbridge/last-input`, kept in sync over the peer link) and fixes its own
display to match: hold it when this Mac owns the panel, let it go when it does not.
A disagreement has to survive two polls before it acts, so a switch that is still
settling does not thrash.

That is the part that matters when something goes wrong. If the other Mac is asleep,
unreachable, or never got the message, the panel would otherwise end up showing a
source that nobody is driving — the monitor goes dark and neither Mac knows to take it
back. With the reconciler, whichever Mac owns that claim picks it up within about
twenty seconds on its own. The link being down costs speed, not correctness.

## Reading and switching (no SmartThings)

The M70 will not report which input is on screen. That was measured, not assumed:

- `m1ddc get luminance` fails on the M70D whether HDMI2 or USB-C is showing, so a DDC
  failure is not a signal.
- `system_profiler SPDisplaysDataType` is byte-identical either way. The display stays
  online at 3840×2160 @ 30 Hz even when the panel is showing the other Mac.
- The Tizen remote can press keys but cannot report state.
- Samsung's cloud API used to be the only read path; it is no longer used.

**Ownership is Deskbridge state.** `last-input` on disk, synced between the two Macs
over the peer link, is the source of truth for who should hold the panel. The menu
bar shows that claim.

**Switching is absolute Tizen remote keys over the LAN.** Each side has a key that
lands on that port without needing to know where the panel was:

| Side | Port | Key |
| --- | --- | --- |
| Personal | HDMI2 | `KEY_HDMI2` |
| Work | USB-C | `KEY_PCMODE` |

`KEY_PCMODE` was verified on this M70. Confirm `KEY_HDMI2` once with
`Deskbridge --select-personal` while watching the panel. If a firmware ignores it,
change `Config.tizenKeyPersonal` (a `KEY_SOURCE` menu sequence is the fallback).

## Install

On each Mac, from a clone of this repo:

```bash
./install.sh
```

It works out which Mac it is from the host name, builds, installs to
`/Applications/Deskbridge.app`, pairs with the M70 over the LAN, and registers a
login agent so it comes back after a reboot. Re-run it any time to update.

If the host name detection is ever wrong:

```bash
./install.sh --personal     # or --work
```

Three things to do by hand the first time:

- **Approve the prompt on the M70.** The installer pairs with the monitor's remote
  control port and the panel asks once whether to allow it; answer with the monitor's
  remote or the joystick on its back. The token it hands back is kept in
  `~/.deskbridge/tizen-token`, and the prompt never comes up again. Run it later with
  `Deskbridge --pair` if you skipped it.
- **Allow local network access** when macOS asks. Without it the two Macs cannot hand
  the monitor to each other, so switches fall back to the slower self-correcting path.
  On the personal Mac the installer also registers Deskbridge with the firewall, which
  needs your password — macOS never shows the usual "accept incoming connections?"
  prompt for a background app, it just drops the packets.
- **Have the M70 online on that Mac once.** Each Mac has to see the panel on its own
  desktop at least once so it can learn and cache its display id. Disconnected
  displays lose their UUID and EDID, so the cached number is the only way back. Ids
  are per-Mac and not interchangeable.

## Moving it to the other Mac

```bash
./package.sh
```

Builds a universal binary, bundles the app, and writes `~/Downloads/Deskbridge.zip`
with the app, the source, and the installer. Copy it over, unzip, and run
`./install.sh` from the `Deskbridge` folder. The prebuilt app is in there so it still
installs on a Mac with no Xcode; if a toolchain is present the installer builds from
source instead.

The zip deliberately carries no secrets. Pairing with the M70 happens on each Mac.

If the work Mac's host name does not contain `AI-US-MAC-KT` it will install itself as
the personal Mac. Force it with `./install.sh --work`.

## The menu bar

The title shows which Mac is claimed as primary: `▣ P` or `▣ W`, and `▣ …` mid-switch.
The menu adds the local display state, whether the other Mac is reachable, the two
switch actions, and the log.

## Phone control

The personal Mac also serves a two-button HTTPS page on port 17833 for an old phone
used as a stream deck. Choose **Copy Phone Control Link** from the Deskbridge menu,
open it on the phone, accept the self-signed certificate once, and add it to the home
screen. Enrollment uses a random 256-bit token and then a Secure, HttpOnly cookie.
The page exposes only the Personal and Work switch operations.

## Diagnostics

```bash
D=/Applications/Deskbridge.app/Contents/MacOS/Deskbridge

$D --status            # which Mac this is, claimed ownership, pairing
$D --control-url       # enrollment link for the phone control page (personal Mac)
$D --personal          # same as ⌃⌥⌘1, for scripts and Shortcuts
$D --work              # same as ⌃⌥⌘2
$D --detach            # just let the monitor go, no input change
$D --attach            # just take it back
$D --select-personal   # send KEY_HDMI2 only (watch the panel)
$D --select-work       # send KEY_PCMODE only (watch the panel)
$D --toggle            # press KEY_HDMI (cycle), for probing
$D --pair              # redo the monitor's approval prompt
```

`--personal` and `--work` ask the running menu-bar app to do the whole sequence, so
they behave exactly like the hotkeys. The rest are the individual halves, which is how
to tell which piece is broken. `--attach` is the recovery command if a Mac is ever
left without the monitor when it should have it. The log is at
`~/.deskbridge/deskbridge.log`.

A healthy switch looks like this:

```
detached shared display id 2
the other Mac let the monitor go
panel set to HDMI2 via KEY_HDMI2
attached shared display id 2
```

`no link to the other Mac` in place of the second line means the peer link is down. The
switch still happens and the other Mac sorts itself out within about twenty seconds, but
it is worth fixing — see below.

### If the log always says `no link to the other Mac`

The link is down. Check, from the personal Mac:

```bash
dns-sd -B _deskbridge._tcp local        # is the work Mac's Deskbridge running at all?
lsof -nP -i :17832                      # is this Mac listening, and is anything connected?
grep "peer" ~/.deskbridge/deskbridge.log
```

`peer browser waiting` means the Local Network permission was denied. A dial that logs
`dialing …` and then nothing at all means the packets are being dropped: the listening
Mac's firewall does not have Deskbridge registered. Re-run `./install.sh` on the
personal Mac and give it your password, or add
`/Applications/Deskbridge.app/Contents/MacOS/Deskbridge` by hand under System Settings →
Network → Firewall → Options. A firewall entry pointing at an old build path does not
count; the path has to match exactly.

### If a hotkey does nothing

Another app may already own the combination; the log says so at launch. The old
Deskflow server config also had leftover `keystroke(control+alt+super+s)` mappings
from an earlier attempt — they are unused now and can be deleted from
`~/Library/Deskflow/deskflow-server.conf`.

### If the M70 comes back but stays blank

The display reconnected but the input did not move. Check `--status` for pairing, then
try `--select-personal` / `--select-work` while watching the panel. If `KEY_HDMI2` does
nothing, the absolute key needs a different value in `Config.tizenKeyPersonal`.

### If a switch hangs for several seconds and nothing moves

Something else is answering on the peer port. An older build left running holds port
17832, and the app will link to it and then wait out the release timeout. The log says
`refusing the peer` when it catches this. `./install.sh` kills strays before it
installs; `pkill -f Deskbridge.app/Contents/MacOS/Deskbridge` does it by hand.

### If you flip the joystick on the M70 by hand

Software claim and the panel can disagree until the next hotkey. Press ⌃⌥⌘1 or ⌃⌥⌘2
to re-assert ownership.

## Layout

```
Sources/Deskbridge/
  Entry.swift          app startup and the --status/--detach/--attach commands
  Config.swift         every fact about this desk, in one place
  SharedDisplay.swift  software disconnect/reconnect via SkyLight, display id cache
  MonitorInput.swift   claimed ownership + Tizen LAN absolute keys
  Peer.swift           the link between the two Macs, with acknowledgements
  Switcher.swift       the ordered switch sequence
  Hotkeys.swift        the two global hotkeys
  MenuBar.swift        the status item
install.sh             build, install, login agent
reference/             the notebooks the working input and disconnect code came from
```

Per-Mac state lives in `~/.deskbridge`, never in the repo:

| File | What it is |
| --- | --- |
| `tizen-token` | the monitor's approval token for the LAN remote |
| `display-id` | this Mac's WindowServer id for the M70 |
| `last-input` | claimed ownership (`personal` / `work`), synced over the peer link |
| `role` | `personal` or `work`, overrides host name detection |
| `deskbridge.log` | what the last switch did |

## Notes on the implementation

`SharedDisplay` calls `SLSConfigureDisplayEnabled` from the private SkyLight
framework inside a `CGBeginDisplayConfiguration` / `CGCompleteDisplayConfiguration`
pair, committed with `.permanently`. That is the same call BetterDisplay and Lunar
use. A session-scoped commit is reverted the moment the app goes away, so the
permanent flag is what makes the disconnect stick.

The M70 is matched by EDID vendor `19501` and model `57414` rather than by display
UUID, because the UUID differs per Mac while the panel numbers do not.

Hotkeys use Carbon `RegisterEventHotKey`, which needs no Accessibility permission and
still fires on the synthetic keystrokes Deskflow posts.
