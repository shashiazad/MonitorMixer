# MonitorMixer debug checklist

Run these five steps before trusting combined operation. Do not mark a check
passed just because compilation or unit tests pass. Start at a comfortable low
volume; select the monitor as macOS sound output and enable its DDC/CI setting.

## 1. Permissions

- [ ] Build/open the bundled app from a stable location.
- [ ] Use **Grant…**; enable MonitorMixer under System Settings → Privacy &
  Security → Accessibility. Quit and reopen the app. (Only enable Input
  Monitoring if the tap still will not start.)
- [ ] Settings shows an active tap. If it does not, record the error.
- [ ] If testing the CLI, check `MonitorMixer permissions` separately for the
  launching terminal; it can have a different privacy identity.

## 2. Event type and decoding — no DDC

- [ ] Quit the GUI. Run `MonitorMixer keys` in a terminal.
- [ ] F11/F12 log down + up. Holding a key logs repeat=true.
- [ ] F10 logs mute; repeat must not cause repeated toggles later.
- [ ] Try Fn/Globe if no media events arrive. Play/pause and ordinary typing
  must not be reported as volume events. Ctrl-C stops the test.

## 3. Competing consumers and event suppression

- [ ] Quit other monitor/audio hotkey tools and duplicate MonitorMixer instances.
- [ ] Run `MonitorMixer keys --consume`. Check that the macOS volume HUD does
  not appear. This is still a key-only test: no DDC calls.
- [ ] Stop it. Plain `keys` must allow the macOS behavior again.
- [ ] If capture remains absent despite access, check keyboard remappers and
  secure-input contexts; the known-app list cannot detect every consumer.

## 4. Auto-disabled taps

- [ ] Open the GUI; turn on debug logging and **Test key capture only**.
- [ ] Click **Test tap recovery**. Recovery count increments and capture works
  again. This injects the timeout recovery path, not a real timeout.
- [ ] Sleep/wake and lock/unlock the Mac. Check capture again and review any
  timeout/user-input recovery logs. Do not treat the injected test as proof that
  all OS disable conditions recover on your macOS version.

## 5. DDC in isolation, then combine

- [ ] Quit the GUI and key CLI. Run `MonitorMixer list --debug`.
- [ ] Identify the intended EDID. For the primary target, confirm vendor
  LEN/LNV, model L27h-4A, and `Lenovo L27h-4A EDID match: yes`.
- [ ] Run `MonitorMixer get --display ID` and record the volume/range/mute.
- [ ] Run `MonitorMixer set-volume 25 --display ID --debug`. Check successful
  readback, the monitor’s OSD, and audible change. This command installs no tap.
- [ ] Run `mute on`, then `mute off` with the same ID. Check audio toggles,
  the volume value remains unchanged, and the screen does not blank.
- [ ] Only now launch the GUI, choose the target, and disable capture-only mode.
- [ ] Check single presses, held volume keys, limits 0–100%, and mute repeats.
  Confirm only the intended monitor changes and only MonitorMixer’s overlay appears.
- [ ] Set a level, quit/reopen, and confirm selected EDID and saved volume remain.
  Live monitor readback should take precedence over the saved value.
- [ ] Unplug the display and check new presses pass through. Reconnect and
  rescan; repeat after sleep. Check that a failed write produces an error rather
  than a successful overlay and that queued repeats do not continue indefinitely.

## Hardware verification record

- Date / tester: **2026-09-10 / automated DDC test, user-connected monitor**
- Mac model / architecture / macOS: **Apple Silicon / macOS 26.6.2; model pending**
- Monitor / firmware: **Lenovo L27h-4A; firmware not read**
- Cable / port / dock: **pending**
- EDID vendor / product / hash: **LEN / 67C0 / 4bf7b08f…**
- Volume maximum / mute response: **100 / VCP 0x8D explicitly unsupported**
- Steps 1–5 outcome / remaining failures: **DDC volume write/readback passed
  (13 → 12 → 13). Permission and keyboard checks pending. Independent mute unsupported.**

Automated tests use synthetic EDID and fake I²C responses. They validate
framing, corruption rejection, retry behavior, scaling, and key parsing; they
cannot validate the monitor, cable, OS privacy permissions, or real media keys.
