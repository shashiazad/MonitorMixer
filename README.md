# MonitorMixer

A small, original, GPLv3-licensed macOS menu bar app: keyboard volume keys control
one external monitor’s speakers over DDC/CI. Swift, macOS 13+, no dependencies,
no network access, one executable shared by the app and diagnostic CLI.

- F10 toggles audio mute, F11 lowers volume, F12 raises it.
- Choose one display; the default is the first successfully probed endpoint.
- Volume moves in 16 fixed steps of 6.25%, matching macOS's own increments.
- On monitors without hardware mute (VCP 0x8D) whose volume range supports zero,
  F10 emulates mute by writing volume 0 and restoring the previous percentage
  on the next press. The pre-mute percentage is remembered by EDID across
  relaunches. For the extended 1–254 range, minimum gain does not guarantee
  silence: without hardware mute, F10 passes through and the mute button is disabled.
- The volume keys are only intercepted while macOS's sound output is an external
  display (HDMI/DisplayPort). With the built-in speakers, Bluetooth, USB or
  AirPlay selected, the keys pass straight through and control the Mac as usual.
- Confirmed changes are shown in the native macOS volume bezel via the private
  OSD framework, resolved at runtime; a plain overlay is the fallback when that
  API is unavailable. A failed write always uses the fallback overlay.
- Remember the selected display and last confirmed volume by EDID.
- Settings offers volume and brightness (VCP 0x10) sliders for the selected
  monitor. Dragging either slider adjusts it in 1% steps; its −/+ buttons move
  in 5% steps. The volume icon tile toggles mute. The brightness slider appears
  only when the monitor answers the 0x10 probe.
- Inspect permissions, key capture, competing consumers, and tap recovery in Settings.

## License and source access

MonitorMixer is free software licensed under the GNU General Public License
v3 or later. Anyone may use, study, modify, and redistribute it under the GPLv3
terms. Redistributed copies and derivative works must keep the copyright
notices, include the GPLv3 license, publish their corresponding source, and
remain licensed under GPLv3. This prevents someone from taking the code and
releasing it as a closed-source or proprietary product under their own name.

GPLv3 protects the code and attribution, but copyright does not prevent a
different implementation of the same general idea. Keep the repository free
of credentials and private data. Contribution rules are documented in
[CONTRIBUTING.md](CONTRIBUTING.md). See [LICENSE](LICENSE) for the full terms.

No contrast, input switching, multi-monitor synchronization, login
helper, or background polling of monitor volume.

## Screenshots

### Menu bar — no monitor ready

The combined menu-bar control shows a clear "No monitor is ready" state and
keeps Settings, Rescan displays, and Quit in the same macOS-style popover.

![MonitorMixer menu bar when no monitor is ready](docs/images/menu-bar-no-monitor.png)

### Settings — no monitor ready

Settings explains the no-monitor condition and keeps the keyboard-access status
visible for setup and troubleshooting.

![MonitorMixer Settings when no monitor is ready](docs/images/settings-no-monitor.png)

### Menu bar — connected monitor

With a connected monitor, the popover shows the selected display, live volume
and brightness percentages, and the same standard menu actions.

![MonitorMixer menu bar with a connected monitor](docs/images/menu-bar-connected.png)

### Settings — connected monitor

Settings shows the selected display, live volume and brightness sliders,
keyboard status, and DDC/CI guidance in one window.

![MonitorMixer Settings with a connected monitor](docs/images/settings-connected.png)

## Install (.dmg)

Download `MonitorMixer.dmg` from the [Releases](../../releases) page, open it, and
drag **MonitorMixer** into **Applications**. Launch it from Applications.

The build is **ad-hoc signed, not Developer ID signed or notarized**. macOS marks
anything downloaded with a quarantine flag, and it will not open an ad-hoc app
that still carries it ("damaged" / "cannot be opened"). Clear the flag once, on
the installed copy:

```sh
xattr -dr com.apple.quarantine /Applications/MonitorMixer.app
```

Then open it normally. (Right-click → Open, or Privacy & Security → *Open Anyway*,
works too on some macOS versions but is less reliable for ad-hoc apps.) Do not
disable Gatekeeper globally. Building from source locally avoids the quarantine
flag entirely.

Keep the app in `/Applications` (a stable location) before granting access. macOS
ties a privacy grant to the app's exact code signature, so **after installing a
new version** the old grant no longer matches — use **Reset permissions** in
MonitorMixer Settings, then grant again (or remove and re-add MonitorMixer under
System Settings → Privacy & Security → Accessibility).

## Build from source

Install Xcode or Apple's Command Line Tools with Swift 5.9 or newer.

```sh
git clone https://github.com/<your-user>/MonitorMixer.git
cd MonitorMixer
./scripts/build-dmg.sh native      # dist/MonitorMixer.dmg for this Mac's architecture
```

Other build entry points:

```sh
./scripts/build-app.sh             # dist/MonitorMixer.app (current architecture)
./scripts/build-app.sh --universal # arm64 + x86_64 in one executable
./scripts/build-dmg.sh universal   # universal dist/MonitorMixer.dmg (used for releases)
swift build && swift test          # plain SPM build and unit tests
```

`build-app.sh` produces `dist/MonitorMixer.app` with one executable in
`Contents/MacOS/MonitorMixer`, ad-hoc signed for local integrity. `build-dmg.sh`
wraps that app in a drag-to-Applications disk image.

For a plain SPM build or tests:

```sh
swift build
swift test
```

In a restricted build environment, put compiler caches in the project:

```sh
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
swift test --disable-sandbox --cache-path "$PWD/.build/cache"
```

The build script uses the same cache setup. SwiftPM’s `--disable-sandbox` applies
to its build subprocess sandbox; the app does not request App Sandbox entitlements.

## First run and permissions

MonitorMixer needs **one** permission: **Accessibility**. That single grant lets
the app see the volume keys and stop them from also moving the built-in output.
(A small number of keyboards additionally need Input Monitoring; the app only asks
for that if the tap still will not start — see below.)

1. Enable **DDC/CI** in the monitor's own on-screen menu. A direct USB-C,
   DisplayPort, or HDMI connection is preferable; some docks, adapters,
   DisplayLink devices, and KVMs do not carry DDC.
2. Quit other tools that intercept volume keys. MonitorMixer shows a best-effort
   list of known running consumers; it never quits them for you.
3. Launch MonitorMixer. On first run it opens Settings automatically. Click
   **Grant…** next to *Accessibility* and confirm the system prompt, or click
   **Open Settings** and turn **MonitorMixer** on under
   **System Settings → Privacy & Security → Accessibility**.
4. **Quit and reopen MonitorMixer.** The *Media-key tap* dot turns green.
5. Choose the monitor as macOS's **sound output**, select it in the picker, and
   run [debug-checklist.md](debug-checklist.md).

An active tap is the real test — macOS's own permission read-outs can disagree
during the grant/relaunch transition. If *Accessibility* shows granted but the
tap will not start, the app offers an **Open Input Monitoring** button; enable
MonitorMixer there and relaunch.

**After installing a new version**, the previous grant no longer matches the new
signature. Click **Reset permissions** in Settings (runs `tccutil reset` for this
app only) and grant again. A CLI launched from Terminal authorizes *Terminal*,
not the bundled app.

Select the monitor as macOS’s **sound output** for MonitorMixer to take over the
volume keys. It controls the monitor's hardware gain; it does not route audio.
While any other output is selected (built-in speakers, Bluetooth, USB, AirPlay)
the keys are left alone and keep controlling the Mac's own volume — the status
then reads **Keys go to macOS output**.

MonitorMixer does not enable macOS's own volume slider for a fixed-volume digital
audio output. Use the keyboard volume keys with MonitorMixer running. Its status
must say **Volume keys active**; **Keyboard access needed** means the DDC connection
may work but no volume keys can be intercepted yet. If MonitorMixer is absent from
a privacy permission list, click **+** and select the built app; **Show app in Finder**
in MonitorMixer Settings locates that exact bundle.

## Control Center buttons

On macOS 26 and later, Control Center can show two MonitorMixer controls:

- **Volume Settings** opens MonitorMixer Settings at the volume controls.
- **Brightness Settings** opens MonitorMixer Settings at the brightness controls.

Add them from Control Center → **Edit Controls**. The controls are buttons,
not replacement sliders: they open the existing MonitorMixer Settings window,
while macOS's own Display and Sound sliders keep their normal behavior.

The app remains compatible with macOS 13. The Control Center extension is
only loaded by macOS 26 or later.

## Menu-bar controls

The menu bar has one combined status item: brightness symbol, brightness
percentage, speaker symbol, and volume percentage. Click it to open a compact
popover with volume and brightness sliders for the selected monitor. If multiple
monitors are available, choose one in the popover. Settings, Rescan displays,
and Quit are also available in the same popover. The sliders use the same DDC/CI
confirmation and persistence behavior as MonitorMixer Settings. The popover uses
the standard macOS translucent popover material and closes when another menu
extra or outside area is clicked.

## Independent diagnostics

Use the bundled binary to keep one build identity:

```sh
MM="$PWD/dist/MonitorMixer.app/Contents/MacOS/MonitorMixer"
"$MM" --help
"$MM" permissions
"$MM" keys
```

`keys` never creates a DDC connection. It logs `.systemDefined` media keys with
down/up/repeat information and passes them through. Press Ctrl-C to exit.
Use `keys --consume` to independently check suppression of the macOS volume HUD.
Quit the GUI before starting a CLI capture test so it cannot consume events first.
The GUI’s **Test key capture only** toggle also pauses new DDC work; an already
running transaction may finish. The CLI is the strict zero-DDC isolation test.

Separately, with no event tap running:

```sh
"$MM" list --debug
"$MM" get --display EDID_PREFIX
"$MM" set-volume 25 --display EDID_PREFIX --debug
"$MM" set-brightness 50 --display EDID_PREFIX --debug
"$MM" mute on --display EDID_PREFIX --debug
"$MM" mute off --display EDID_PREFIX --debug
```

Replace `EDID_PREFIX` with a unique hash prefix from `list`. With only one endpoint,
`--display` is optional. With multiple endpoints it is required for CLI operations.
For identical EDIDs or multiple framebuffer buses, use the **full endpoint ID**
from `list`. Invalid arguments fail before any display access. DDC commands do
not initialize a key tap. `set-volume` sends VCP 0x62 and `set-brightness` sends
VCP 0x10; both verify the resulting value with a separate Get VCP transaction.
The CLI `mute` command uses hardware VCP 0x8D and fails when that feature is
unsupported; the GUI's F10 key and volume icon can emulate mute by setting volume
to zero when the volume range supports it. Exit status is nonzero on failure.

Turn **Debug logging** on in the GUI, or use `--debug` on a CLI command. Open
Console.app and filter for `org.monitormixer.MonitorMixer`, or stream:

```sh
log stream --style compact --predicate 'subsystem == "org.monitormixer.MonitorMixer"'
```

Logs include volume-key events, routing decisions, outgoing bytes, I²C status,
retry attempts, incoming replies, and tap recovery. They also go to stderr when
launched from a terminal. Unrelated key events are never logged. There is no
automatic log-file collection or upload; debug logs can include display EDID
identifiers. Error logs remain enabled when verbose diagnostics are off.

## Display identity

### Confirmed USB-C hardware

The application has been successfully tested over USB-C with:

- Lenovo L27h-4A
- BenQ EW270Q
- Dell Pro 34 Plus Video Conferencing Monitor

These are confirmed working connections, not a promise that every monitor,
dock, adapter, cable, or firmware revision supports the same features. Enable
DDC/CI on the monitor and use a direct USB-C connection where possible.
Hardware mute and brightness support remain monitor-specific.

`list` prints EDID name, manufacturer, product ID, serial, base-block bytes, and
SHA-256 identity. EDID is read from the same IOAV service used for DDC, preventing
a positional match from controlling the wrong monitor. Invalid checksums and
built-in services are rejected. On Intel, EDID comes from that framebuffer’s
display information. Only an endpoint answering a valid volume probe is selectable.

The primary model matcher recognizes manufacturer `LEN` or `LNV` and a normalized
name containing `L27H4A`. This is identification, **not a claim of tested hardware
compatibility**. The included Lenovo fixture is synthetic. A connected L27h-4A
was subsequently verified for real 0x62 volume reads/writes and readback (13 → 12
→ 13, maximum 100). That monitor explicitly rejected 0x8D as unsupported, so
independent mute is unavailable on the tested configuration. See
[VALIDATION.md](VALIDATION.md) for the exact checks and remaining limitations.

To identify another model, run `list --debug` and inspect the EDID line. If needed,
read the OS registry independently:

```sh
ioreg -lw0 | rg 'IODisplayEDID|DisplayAttributes|ProductName'
```

Some Macs do not expose raw EDID in the registry, which is why the CLI also uses
`IOAVServiceCopyEDID`. Add an identification predicate in
`Sources/MonitorMixerCore/EDID.swift` if you want a model-specific badge; no
allowlist is required to control other monitors. Never write the EDID EEPROM.

The persistence key is the SHA-256 of the validated 128-byte base EDID. A changed
EDID creates new preferences. Monitors with exactly identical EDIDs share saved
preferences; their transient registry endpoint IDs distinguish them in the picker,
but reconnection order cannot reliably distinguish those units across relaunches.
Live readback takes precedence over saved volume on startup. The saved value is
shown in Settings; it is not automatically written back at launch.

## Reliability and protocol notes

- The session-level tap uses `.headInsertEventTap` and the `.systemDefined` mask.
  Only auxiliary-control subtype 8 and sound up/down/mute codes are decoded.
  Normal F-key keyDown events are intentionally not remapped. Hold Fn/Globe if
  your keyboard is set to use standard function keys.
- The callback performs no I²C calls or sleeps. A serial worker spaces requests,
  retries failed transactions at most three times total, and validates replies.
  Repeated changes are merged into the latest requested level with at most one
  operation in flight for the current target. Muting ignores key-repeat events.
- Down/up routing stays paired. Unavailable targets and unsupported mute keys
  pass through. After a DDC failure, subsequent presses pass through until a
  rescan succeeds. The press that discovered a failed link was already consumed;
  it cannot safely be replayed. Hotplug, wake, and screen changes trigger a
  delayed rescan. New scans replace obsolete queued scans. Display changes and
  capture-only mode cancel queued work; an OS transfer already in progress may
  finish, but subsequent transfers and retries are skipped.
- Set VCP has no monitor acknowledgment. MonitorMixer checks readback before
  reporting success, persisting volume, or showing a successful overlay. A bus
  write can succeed while the monitor ignores it; a mismatch is an error. A write
  may have taken effect even if its verification fails. Quantizing/write-only
  monitors that do not return the requested value are intentionally not treated
  as verified. Rescan after using the monitor’s own volume menu to refresh state.
- The normal volume range is 0 through the monitor-reported maximum (1–254).
  The UI scales that range to 0–100%. For a reported maximum of 254, use 1–254,
  avoiding MCCS 2.2a’s special zero/default and 255/mute values. In this range,
  0% means minimum gain; F10 requires hardware mute support. Firmware with
  different or unreported range semantics needs hardware validation; no guessed
  maximum is used.
- Mute is **not a generic bit toggle**. VCP 0x8D is written as `0x0001` (mute) or
  `0x0002` (unmute). The high byte stays zero so the screen-blank field is ignored.
  The volume register is unchanged. When VCP 0x8D is unreadable or reported
  unsupported and the volume range supports zero, F10 falls back to emulated mute:
  store the current percentage, write volume 0, and restore the stored percentage
  on the next F10. F11/F12 resume from that value and apply a keyboard step.
  Mute toggles preserve the percentage instead of snapping it to a keyboard step.
- IOAV functions are private, dynamically resolved OS APIs. On Apple Silicon,
  discovery uses external services. A default `IOAVServiceCreate` fallback is
  allowed only with exactly one external CG display and matching EDID vendor/model.
  Intel uses the public `IOFramebuffer`/`IOI2CInterface` transport if IOAV does not
  provide that display. Availability varies by GPU, port, adapter, and macOS version;
  exported private symbols alone do not prove a working DDC link.

## Troubleshooting: the five layers

1. **Permissions:** check the *Accessibility* indicator and the *Media-key tap*
   dot in Settings, or run `MonitorMixer permissions`. Grant access to the actual
   running app (not Terminal), relaunch, retry the tap. After an update use
   **Reset permissions**. A missing tap is an error, not a silent success.
2. **Wrong event type:** run `keys`. Expect subtype-8 media events with down/up
   and repeat; Fn mode or keyboard remappers may emit ordinary F10–F12 instead.
3. **Competing consumers:** quit other monitor/audio tools, including another
   MonitorMixer instance. Known-app detection is advisory, not a full tap audit.
   A head-insert tap cannot guarantee another process will not intercept first.
   `keys --consume` should suppress the system HUD, while plain `keys` should not.
4. **Tap auto-disable:** check the recovery counter/log after wake or idle. Both
   timeout and user-input disable notifications immediately re-enable the tap.
   **Test tap recovery** exercises the timeout recovery branch without deliberately
   blocking the callback; real sleep/wake and secure-input behavior still need testing.
5. **DDC isolation:** stop key capture and run `list`, `get`, and `set-volume 25`.
   A valid EDID does not establish DDC support. Check monitor DDC/CI settings, cable,
   audio output, and direct connection. Bad checksums, I²C failures, unsupported
   VCPs, and readback mismatches identify a display-link issue. Combine layers only
   after both independent tests pass.

## Source layout and provenance

- `MonitorMixerCore`: original framing, parsing, EDID identity, and media-key decoding.
- `PrivateDDC`: a small C ABI bridge plus a public Intel I²C transport.
- `MonitorMixer`: AppKit/SwiftUI UI, serialized DDC worker, event tap, and CLI.
- `Tests`: synthetic protocol/EDID fixtures, injected transport failures, and
  application-state tests for asynchronous completions, cancellation, and mute.
- `Packaging` and `scripts`: bundle metadata and reproducible local packaging.

Implemented from protocol descriptions and OS API surfaces, not ported from an
existing monitor-control app. The reference material used was:

- [VESA DDC/CI 1.1](https://glenwing.github.io/docs/VESA-DDCCI-1.1.pdf), §§4.3–4.4.
- [VESA MCCS 2.2a](https://milek7.pl/ddcbacklight/mccs.pdf), audio control definitions.
- [VESA standards availability](https://vesa.org/vesa-standards/).
- [Independent IOAV private API declarations](https://gist.github.com/zhuowei/223e449a90a32eefd2c3244e252818d1), API signatures only.
- [Independent macOS EDID API notes](https://notes.alinpanaitiu.com/Decoding-monitor-EDID-on-macOS), OS API/discovery behavior only.
- Apple SDK `IOKit.tbd`, `IOHIDLib.h`, `ev_keymap.h`, and `IOI2CInterface.h`.

No third-party app implementation is included. See [LICENSE](LICENSE).
