# Validation

## Confirmed USB-C hardware — 2026-12-23

The application has been successfully tested with the following monitors over
USB-C:

- Lenovo L27h-4A
- BenQ EW270Q
- Dell Pro 34 Plus Video Conferencing Monitor

The tests confirmed that the app could connect to each monitor and control it
through the supported DDC/CI path. These are confirmed working connections, not
a blanket compatibility guarantee. Direct USB-C is the tested cable/port
configuration; docks, adapters, KVMs, firmware, and monitor-specific feature
support may differ.

## UI state screenshots

The following screenshots document the current menu-bar and Settings states.
They show UI behavior, not hardware compatibility.

### No monitor ready

The menu-bar popover shows the no-monitor state and keeps Settings, Rescan
displays, and Quit in one standard macOS-style dialog.

![MonitorMixer menu bar when no monitor is ready](docs/images/menu-bar-no-monitor.png)

Settings explains the no-monitor condition and keeps keyboard-access status
visible for setup and troubleshooting.

![MonitorMixer Settings when no monitor is ready](docs/images/settings-no-monitor.png)

### Connected monitor

The menu-bar popover shows the selected monitor, live volume and brightness
percentages, and standard menu actions.

![MonitorMixer menu bar with a connected monitor](docs/images/menu-bar-connected.png)

Settings shows the selected display, live volume and brightness sliders,
keyboard status, and DDC/CI guidance.

![MonitorMixer Settings with a connected monitor](docs/images/settings-connected.png)

## Code review fixes — 2026-12-22

- `swift test`: 31 XCTest cases, zero failures (17 core, 14 application/worker).
  New coverage includes exact-percentage mute restoration, unsupported emulated
  mute, confirmation/persistence ordering, slider edits during in-flight writes,
  selection during scanning, brightness recovery after uncertain writes,
  cancellation before transfers, scan coalescing, and distinct framebuffer buses.
- Release universal build passed for arm64 and x86_64. `vtool -show-build`
  reports macOS 13.0 as the minimum for both slices; CLI `--help` passed.
  The current SDK emits an Intel deprecation warning, but both slices build.
- Tests use injected engines/transports and isolated preference suites. They do
  not grant/reset permissions or write to physical monitors. Intel I²C, media-key
  capture, overlays, permission-reset UI, and hotplug/sleep behavior still require
  runtime hardware checks. Earlier hardware results below are historical.

## Original validation

Environment: Apple Silicon, macOS 26.6.2, Swift 6.3.3, Apple SDK 26.5.

## Passed

- `swift test`: 12 XCTest cases, zero failures. Covers independent wire vectors,
  reply checksums and truncation, stale/unsupported replies, bounded retries,
  required readback, mute byte isolation, volume scaling, media-key states, and
  synthetic EDID identification.
- Release universal build: arm64 + x86_64. Both Mach-O slices declare macOS 13.0
  as their deployment minimum. Intel code compiled; Intel hardware was not used.
- Bundle metadata validation and strict ad-hoc signature verification.
- Ten CLI smoke cases: help, permission inspection, no-display listing, missing
  target handling, invalid percentage, malformed arguments, and invalid mute mode.
- Native GUI opened and was visually inspected after fixing a preferences-store
  initialization failure found during launch testing.
- GUI rescan completed with a clear no-monitor result.
- Settings correctly showed the missing Accessibility grant and an inactive tap.

## Requires the user’s hardware / permission grant

- Intel I²C transactions and a monitor supporting independent mute.
- Physical media-key capture and system-HUD suppression after permission grants.
- Live overlay presentation following successful monitor changes.
- Physical disconnect/reconnect, sleep/wake, multi-monitor selection, and actual
  OS-triggered tap recovery.
- Runtime compatibility on macOS 13 and Intel hardware.

## Connected Lenovo follow-up — 2026-09-10

- An actual Lenovo L27h-4A was connected: EDID manufacturer `LEN`, product `67C0`,
  EDID hash prefix `4bf7b08f`. IOAVService discovery identified the correct model.
- VCP 0x62 read succeeded with valid checksum: current 13, maximum 100.
- Wrote 12, read back 12; restored 13 and read back 13. Both set/readback sequences
  succeeded through the real IOAVService connection.
- VCP 0x8D returned a valid DDC reply with result code 1 (**unsupported VCP**).
  Independent hardware mute is therefore unavailable on this connected configuration;
  this is not a checksum, permission, or transport error.
- Build-sandbox CLI calls cannot open the monitor's I²C service. The normally
  launched GUI and authorized CLI outside that sandbox access it successfully.
- Keyboard permissions and physical key/hotplug/sleep tests remain pending.
- The Lenovo L27h-4A has no hardware mute (VCP 0x8D). F10 now uses an emulated
  mute: it stores the current level, writes volume 0, and restores the level on
  the next F10 (or on F11/F12). The pre-mute level is persisted by EDID.
- Investigated the reported disabled macOS volume control: the live app showed
  both keyboard permissions missing and no running media-key tap. Updated and
  visually checked Settings so a working DDC connection no longer appears as
  "Connected" while keyboard access is missing. It now shows "Keyboard access
  needed", explicit setup instructions, and a button to locate the app in Finder.

No hardware verification result is inferred from synthetic tests. Follow
`debug-checklist.md` for the outstanding checks. The original monitor volume was
restored to 13% after the write test.

## Amendment — same day, second pass

Changes made after the user tested on real hardware:

- **16-step volume.** The adjustable 1–20% step was replaced by a fixed 16-step
  6.25% scale matching macOS. Verified via CLI `set-volume` write + readback on
  the connected L27h-4A (13 → 50 → 69, all verified).
- **Emulated mute.** F10 stores the level, writes volume 0, restores on the next
  press; pre-mute level persisted by EDID. Exercised through the same verified
  `set-volume` path. Physical F10 press still pending a permission grant.
- **Audio-output gating.** The volume keys are now intercepted only when the
  default output device's CoreAudio transport is HDMI/DisplayPort. `MonitorMixer
  permissions` reports the live device; confirmed it reads
  `L27h-4A [external display — keys drive the monitor]` with the monitor selected.
  Built-in/Bluetooth/USB/AirPlay fall through to macOS. Switching output live is
  picked up by an `AudioObjectPropertyListener`. Physical key pass-through with
  built-in speakers still pending a permission grant.
- **Single permission.** Only Accessibility is requested/gated now; the earlier
  screenshot proved a consuming `kCGSessionEventTap` runs with Accessibility
  alone. Input Monitoring is offered only as a fallback if the tap fails to
  start. Added a **Reset permissions** button (`tccutil reset` for this bundle id).
- **Native volume bezel.** Confirmed changes now show through the private
  `OSDManager` (resolved at runtime via `dlopen`), replacing the custom overlay,
  which stays as the fallback. **Not verified visually on macOS 26** — the fallback
  overlay covers the case where the private API no longer works.
- **Packaging.** `scripts/build-dmg.sh` produces a drag-to-Applications
  `dist/MonitorMixer.dmg` (checksum-verified). `.github/workflows/` build+test on
  push and attach a universal DMG to `v*` tag releases.
- `swift test` still 12/12; clean `rm -rf .build` build passes.
