import AppKit
import MonitorMixerCore
import PrivateDDC

enum CLI {
    static let help = """
    MonitorMixer — external monitor volume via DDC/CI

      MonitorMixer                         Open the menu bar app
      MonitorMixer permissions             Check access without requesting it
      MonitorMixer keys [--consume]         Log media keys only; no DDC calls
      MonitorMixer list [--debug]           Read EDID and probe volume + mute + brightness
      MonitorMixer get [--display ID]       Read volume, mute and brightness
      MonitorMixer set-volume PERCENT [--display ID] [--debug]
      MonitorMixer set-brightness PERCENT [--display ID] [--debug]
      MonitorMixer mute on|off [--display ID] [--debug]

    ID is a unique EDID hash prefix printed by list (or its full endpoint ID).
    With multiple monitors, writes require --display. No key tap runs in DDC commands.
    """
    static func run(_ args: [String]) -> Int32 {
        defer { DebugLog.shared.flush() }
        do {
            guard let command = args.first else { return 0 }
            if ["--help", "-h", "help"].contains(command) { print(help); return 0 }
            var rest = Array(args.dropFirst())
            let debug = removeFlag("--debug", from: &rest)
            let consume = removeFlag("--consume", from: &rest)
            var display: String?
            if let index = rest.firstIndex(of: "--display") {
                guard index + 1 < rest.count else { throw MixerError.invalid("--display requires an ID") }
                display = rest[index + 1]; rest.removeSubrange(index...(index + 1))
            }
            DebugLog.shared.enabled = debug || command == "keys"
            let positionalCount = command == "set-volume" || command == "set-brightness" || command == "mute" ? 1 : 0
            guard rest.count == positionalCount, !rest.contains(where: { $0.hasPrefix("--") }) else { throw MixerError.invalid(help) }
            guard !consume || command == "keys" else { throw MixerError.invalid("--consume is only for keys") }
            guard display == nil || ["get", "set-volume", "set-brightness", "mute"].contains(command) else { throw MixerError.invalid("--display is only for get, set-volume, set-brightness, or mute") }
            if command == "permissions" {
                print(PermissionStatus().description)
                if let out = AudioOutput.current {
                    let role = out.isExternalDisplay ? "external display — keys drive the monitor"
                        : out.isBuiltIn ? "built-in — keys stay with macOS"
                        : "other — keys stay with macOS"
                    let name = out.name.isEmpty ? "device \(out.deviceID)" : out.name
                    print("Sound output: \(name) [\(role)]")
                }
                return 0
            }
            if command == "keys" {
                _ = NSApplication.shared
                print(PermissionStatus().description)
                let competitors = CompetingApps.names
                if !competitors.isEmpty { print("Quit possible competing apps: \(competitors.joined(separator: ", "))") }
                print("Key capture only. DDC is never initialized. \(consume ? "Volume keys will be consumed." : "Keys pass through to macOS.") Ctrl-C to stop.")
                let tap = MediaKeyTap()
                tap.shouldConsume = { _ in consume }
                try tap.start(listenOnly: !consume)
                withExtendedLifetime(tap) { CFRunLoopRun() }
                return 0
            }
            guard ["list", "get", "set-volume", "set-brightness", "mute"].contains(command) else { throw MixerError.invalid(help) }
            var requestedPercent: Int?
            var requestedBrightness: Int?
            var requestedMute: Bool?
            if command == "set-volume" {
                guard let percent = Int(rest[0]), (0...100).contains(percent) else { throw MixerError.invalid("Volume must be an integer from 0 to 100") }
                requestedPercent = percent
            }
            if command == "set-brightness" {
                guard let percent = Int(rest[0]), (0...100).contains(percent) else { throw MixerError.invalid("Brightness must be an integer from 0 to 100") }
                requestedBrightness = percent
            }
            if command == "mute" {
                guard ["on", "off"].contains(rest[0]) else { throw MixerError.invalid("Mute must be on or off") }
                requestedMute = rest[0] == "on"
            }
            let endpoints = DisplayDiscovery.scan(log: { DebugLog.shared.write($0) })
            if command == "list" {
                print("Private IOAV API: \(MMHasPrivateAPI() ? "available" : "unavailable")")
                if endpoints.isEmpty { print("No external DDC endpoints with valid EDID found.") }
                for endpoint in endpoints {
                    let e = endpoint.edid
                    print("\n\(e.name)  vendor=\(e.vendor) product=\(String(format: "%04X", e.product)) serial=\(e.serial)")
                    print("ID: \(endpoint.id)\nEDID key: \(e.key)\nRoute: \(endpoint.route)")
                    print("Lenovo L27h-4A EDID match: \(e.isLenovoL27h4A ? "yes" : "no")")
                    print("EDID: \(e.data.map { String(format: "%02x", $0) }.joined())")
                    do { let monitor = try Monitor(endpoint: endpoint); printState(monitor) }
                    catch { print("Probe failed: \(error.localizedDescription)") }
                }
                return 0
            }
            let candidates = endpoints.filter { endpoint in
                guard let display else { return true }
                return endpoint.edid.key.hasPrefix(display) || endpoint.id == display
            }
            guard candidates.count == 1 else {
                throw MixerError.invalid(candidates.isEmpty ? "No matching external display. Run list and check DDC/CI and the cable." : "Ambiguous display. Run list and pass --display with a full endpoint ID.")
            }
            let monitor = try Monitor(endpoint: candidates[0])
            if let percent = requestedPercent {
                let raw = monitor.scale.raw(percent: percent)
                print("Setting \(monitor.endpoint.edid.name) volume to \(percent)% (VCP 0x62 raw \(raw))")
                monitor.rawVolume = try monitor.client.setVerified(0x62, value: raw).current
                MixerPreferences.store.set(monitor.snapshot.percent, forKey: "volume.\(monitor.endpoint.edid.key)")
            }
            if let percent = requestedBrightness {
                guard let scale = monitor.brightnessScale else { throw MixerError.unsupported(0x10) }
                let raw = scale.raw(percent: percent)
                print("Setting \(monitor.endpoint.edid.name) brightness to \(percent)% (VCP 0x10 raw \(raw))")
                monitor.rawBrightness = try monitor.client.setVerified(0x10, value: raw).current
                if let brightness = monitor.brightnessPercent {
                    MixerPreferences.store.set(brightness, forKey: "brightness.\(monitor.endpoint.edid.key)")
                }
            }
            if let mute = requestedMute {
                guard monitor.muted != nil else { throw MixerError.unsupported(0x8d) }
                _ = try monitor.client.setVerified(0x8d, value: mute ? 1 : 2)
                monitor.muted = mute
            }
            printState(monitor)
            return 0
        } catch {
            FileHandle.standardError.write(Data("MonitorMixer: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }
    private static func printState(_ monitor: Monitor) {
        let s = monitor.snapshot
        let brightness = s.brightnessPercent.map { percent in
            "\(percent)% (raw \(monitor.rawBrightness ?? 0)/\(monitor.brightnessScale?.maximum ?? 0))"
        } ?? "unsupported/unknown"
        print("Volume: \(s.percent)% (raw \(monitor.rawVolume)/\(monitor.scale.maximum)); mute: \(s.muted.map { $0 ? "on" : "off" } ?? "unsupported/unknown"); brightness: \(brightness)")
    }
    private static func removeFlag(_ flag: String, from args: inout [String]) -> Bool {
        guard let index = args.firstIndex(of: flag) else { return false }
        args.remove(at: index); return true
    }
}
