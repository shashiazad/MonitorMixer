# MonitorMixer

MonitorMixer is a macOS menu bar app for controlling external monitor volume,
mute, and brightness over DDC/CI.

## Release asset

- `MonitorMixer.dmg` — universal app for Apple silicon and Intel Macs
- macOS 13 (Ventura) or later
- Ad-hoc signed, not Developer ID signed or notarized

## Confirmed hardware

The following monitors have been successfully tested over USB-C:

- Lenovo L27h-4A
- BenQ EW270Q
- Dell Pro 34 Plus Video Conferencing Monitor

These are confirmed working connections, not a guarantee that every monitor,
dock, cable, or firmware version will support every feature. DDC/CI must be
enabled on the monitor. Hardware mute and brightness support remain
monitor-specific.

## Install

1. Download `MonitorMixer.dmg` and open it.
2. Drag `MonitorMixer.app` into `/Applications`.
3. If macOS reports the ad-hoc app as damaged or cannot open it, clear the
   quarantine flag once:

   ```sh
   xattr -dr com.apple.quarantine /Applications/MonitorMixer.app
   ```

4. Launch the app and grant Accessibility access.
5. Select the monitor as macOS's sound output and enable DDC/CI in the monitor
   menu.

## Notes

- The app controls monitor hardware gain; it does not route audio.
- MonitorMixer is GPLv3 licensed. Source and full documentation are in this
  repository.
