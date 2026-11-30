# Desk control (formerly Deskbridge)

Two hotkeys that move the 43" Samsung Smart M70D between Kabir's personal MacBook Pro
and the work Mac, cleanly, from either keyboard.

```
⌃⌥⌘1   make the Personal Mac primary
⌃⌥⌘2   make the Work Mac primary
```

This is part of Deskflow, not a separate app. It is built as
`Deskflow.app/Contents/Helpers/deskflow-desk-control`. Deskflow starts it, restarts
it if it stops, and it exits when Deskflow does. In the menu bar it shows **▣ P** or
**▣ W**, the Mac the monitor was last switched to; click it to switch. The same actions
are in Deskflow's **Desk Control** menu and tray menu. Install with the steps in
[DEPLOYMENT.md](../../DEPLOYMENT.md).

## How Deskflow talks to it

Deskflow runs it with `--embedded`. The helper writes `status {json}` lines to
standard output and reads one command per line from standard input: `personal`,
`work`, `arrange`, `pair`. End of input means Deskflow is gone, so the helper exits.

## The desk

| | Personal MacBook Pro | Work Mac |
| --- | --- | --- |
| M70 port | HDMI2 | USB-C |
| Desk control link | listens on 17832 | dials in |

The personal Mac is the one that accepts the connection. The work Mac is MDM-managed:
its firewall runs stealth mode and silently drops inbound packets for any app that has
not been explicitly approved, which needs admin rights there. Outbound is unrestricted,
so it dials out instead. Flip `Config.listeningSide` if that ever changes.

The M70 also has a C27F390 beside it and the personal Mac's built-in display.
Desk control never touches those, and it refuses to disconnect a built-in display or
the last remaining one.

Each Mac needs to see the M70 on its own desktop once so it can learn and cache its
display id. Disconnected displays lose their UUID and EDID, so the cached number is
the only way back. Ids are per-Mac and not interchangeable.

## What "primary" means, and why it takes three steps

Pressing a hotkey runs one ordered sequence:

1. **The Mac losing the monitor software-disconnects it.** The cable stays plugged;
   WindowServer just stops using the panel. This is what kills the ghost screen that
   used to break Deskflow's mouse flow.
2. **The panel switches input** to the winning Mac's port. The Mac handing the monitor
   over sends this itself; if either Mac cannot, it asks the other one to.
3. **The winning Mac software-reconnects it** and the arrangement comes back. Two
   seconds later it sends the input command once more, now that its picture is live.

**Refresh** in the **▣** menu runs the whole sequence again for the current owner.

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

**Ownership is desk control state.** `last-input` on disk, synced between the two Macs
over the peer link, is the source of truth for who should hold the panel. The menu
shows that claim.

**Switching is absolute Tizen remote keys over the LAN.** Each side has a key that
lands on that port without needing to know where the panel was:

| Side | Port | Key |
| --- | --- | --- |
| Personal | HDMI2 | `KEY_HDMI2` |
| Work | USB-C | `KEY_PCMODE` |

`KEY_PCMODE` was verified on this M70. Confirm `KEY_HDMI2` once with
`deskflow-desk-control --select-personal` while watching the panel. If a firmware ignores it,
change `Config.tizenKeyPersonal` (a `KEY_SOURCE` menu sequence is the fallback).

## Encryption

Each Mac creates its own certificate and key in `~/.deskbridge/peer-identity.pem`
and pins the other Mac's certificate on first contact. At start the helper builds
its identity in memory with `SecIdentityCreate` (the Xcode 26 SDK or newer is needed
to compile this), so nothing is added to the keychain. `--tls-selftest` completes a
handshake over loopback to prove this works on a given Mac.

## Phone control

The personal Mac serves an HTTPS page on port 17833 for an old phone used as a stream
deck. It shows the time, date and weather, a key that moves the monitor to the other
Mac, and app keys:

| Personal Mac | Work Mac (each with a next-window key) |
| --- | --- |
| Chrome, WhatsApp, US Visa (the visa page in Chrome) | Chrome, Teams, Outlook, Slack, Cursor |

**Trusting the page (once per phone).** In the **▣** menu choose **Show Phone
Certificate…** and AirDrop that file to the iPhone. On the phone, install it under
Settings → Profile Downloaded, then turn it on under Settings → General → About →
Certificate Trust Settings. The Mac signs one certificate for its own name and never
saves the signing key. It makes a new one, to be installed again, after about two
years or if the Mac is renamed.

**Enrolling.** Choose **Copy Phone Control Link** and open it on the phone. It uses a
random 256-bit token and then a Secure, HttpOnly cookie.

**Visa alarm.** One ting at :24 and :54 of every hour from 9 AM to 7 PM, every day
(`alarm` in `DeskApps.swift`). The key beside the passport turns it off and on: off
means no sound until you turn it on again, and turning it on plays the ting once as a
test. The phone needs one tap after the page opens before it can make sound, must not
be on silent, and must keep the page on screen (set Auto-Lock to Never).

**Weather** comes from Open-Meteo for New York. To change it, put
`latitude,longitude,Name` in `~/.deskbridge/weather-place` on the personal Mac.

App keys show the installed app's own icon, fetched from the Mac that has it; a letter
tile stands in while that Mac is unreachable. The keys are a fixed list in
`DeskApps.swift`; the page sends only a key id, and work Mac keys travel over the
pinned peer link. Next window needs Deskflow's Accessibility permission and skips
minimised windows and windows on other desktops.

## Diagnostics

```bash
D=/Applications/Deskflow.app/Contents/Helpers/deskflow-desk-control

$D --status            # which Mac this is, claimed ownership, pairing
$D --tls-selftest      # can this Mac load its key and complete a handshake?
$D --displays          # what macOS reports for each monitor
$D --control-url       # phone enrollment link; contains a secret (personal Mac)
$D --personal          # same as ⌃⌥⌘1, for scripts and Shortcuts
$D --work              # same as ⌃⌥⌘2
$D --detach            # just let the monitor go, no input change
$D --attach            # just take it back
$D --select-personal   # send KEY_HDMI2 only (watch the panel)
$D --select-work       # send KEY_PCMODE only (watch the panel)
$D --toggle            # press KEY_HDMI (cycle), for probing
$D --pair              # redo the monitor's approval prompt
```

`--personal` and `--work` ask the running helper to do the whole sequence, so they
behave exactly like the hotkeys. The rest are the individual halves, which is how to
tell which piece is broken. `--attach` is the recovery command if a Mac is ever left
without the monitor when it should have it. The log is at
`~/.deskbridge/deskbridge.log` (**Desk Control > Open Desk Control Log**).

A healthy switch looks like this:

```
detached shared display id 2
the other Mac let the monitor go
panel set to HDMI2 via KEY_HDMI2
attached shared display id 2
```

`no link to the other Mac` in place of the second line means the peer link is down. The
switch still happens and the other Mac sorts itself out within about twenty seconds, but
it is worth fixing.

### If the log always says `no link to the other Mac`

Check, from the personal Mac:

```bash
dns-sd -B _deskbridge._tcp local        # is the work Mac advertising at all?
lsof -nP -i :17832                      # is this Mac listening, and is anything connected?
grep "peer" ~/.deskbridge/deskbridge.log
```

`peer browser waiting` means the Local Network permission was denied. A dial that logs
`dialing …` and then nothing at all means the packets are being dropped by the
listening Mac's firewall. Run the installer again on the personal Mac and give it
your password, or allow Deskflow under System Settings → Network → Firewall →
Options.

### If a hotkey does nothing

Another app may already own the combination; the log says so at launch.

### If the M70 comes back but stays blank

The display reconnected but the input did not move. Check `--status` for pairing, then
try `--select-personal` / `--select-work` while watching the panel. If `KEY_HDMI2` does
nothing, the absolute key needs a different value in `Config.tizenKeyPersonal`.

### If you flip the joystick on the M70 by hand

Software claim and the panel can disagree until the next hotkey. Press ⌃⌥⌘1 or ⌃⌥⌘2
to re-assert ownership.

## Layout

```
Sources/Deskbridge/
  Entry.swift             startup and the diagnostic commands
  HostChannel.swift       the pipe to Deskflow
  Config.swift            every fact about this desk, in one place
  Displays.swift          what each Mac reports about its monitors
  SharedDisplay.swift     software disconnect/reconnect via SkyLight, display id cache
  MonitorInput.swift      claimed ownership + Tizen LAN absolute keys
  Peer.swift              the link between the two Macs, with acknowledgements
  PeerTLS.swift           identity, pinning
  TLSSelfTest.swift       loopback handshake check
  Switcher.swift          the ordered switch sequence
  ArrangementWindow.swift the Arrange Displays window
  Hotkeys.swift           the two global hotkeys
  LegacyDeskbridge.swift  turns off the old standalone app
reference/                the notebooks the working input and disconnect code came from
```

Per-Mac state lives in `~/.deskbridge`, never in the repo:

| File | What it is |
| --- | --- |
| `tizen-token` | the monitor's approval token for the LAN remote |
| `display-id` | this Mac's WindowServer id for the M70 |
| `last-input` | claimed ownership (`personal` / `work`), synced over the peer link |
| `role` | `personal` or `work`, overrides host name detection |
| `peer-identity.pem` | this Mac's TLS certificate and key |
| `peer-fingerprint` | the other Mac's pinned certificate |
| `deskbridge.log` | what the last switch did |

## Notes on the implementation

`SharedDisplay` calls `SLSConfigureDisplayEnabled` from the private SkyLight
framework inside a `CGBeginDisplayConfiguration` / `CGCompleteDisplayConfiguration`
pair, committed with `.permanently`. That is the same call BetterDisplay and Lunar
use. A session-scoped commit is reverted the moment the app goes away, so the
permanent flag is what makes the disconnect stick.

The M70 is matched by EDID vendor `19501` and model `57414`, or by the name
`Smart M70D` (the work Mac reports different numbers). The display UUID is not used
because it differs per Mac.

Hotkeys use Carbon `RegisterEventHotKey`, which needs no Accessibility permission and
still fires on the synthetic keystrokes Deskflow posts.
