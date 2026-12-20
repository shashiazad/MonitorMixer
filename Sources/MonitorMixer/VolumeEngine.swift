import Foundation
import MonitorMixerCore

final class Monitor {
    let endpoint: DisplayEndpoint
    let client: DDCClient
    let scale: VolumeScale
    var rawVolume: UInt16
    var muted: Bool?
    var muteIssue: String?
    var rawBrightness: UInt16?
    var brightnessScale: BrightnessScale?
    var brightnessIssue: String?
    init(endpoint: DisplayEndpoint) throws {
        self.endpoint = endpoint
        client = DDCClient(transport: endpoint.transport, log: { DebugLog.shared.write($0) })
        let volume = try client.get(0x62)
        scale = try VolumeScale(maximum: volume.maximum)
        guard volume.current <= volume.maximum else { throw MixerError.invalid("Monitor volume is outside its reported range") }
        rawVolume = volume.current
        do {
            let value = try client.get(0x8d).current & 0xff
            muted = value == 1 ? true : value == 2 ? false : nil
            if muted == nil { muteIssue = "The monitor returned an unknown mute state." }
        } catch {
            muted = nil
            if case MixerError.unsupported(0x8d) = error {
                muteIssue = "The monitor reports independent mute (VCP 0x8D) as unsupported."
            } else {
                muteIssue = "Mute probe failed: \(error.localizedDescription)."
            }
            DebugLog.shared.write("Mute probe unavailable: \(error.localizedDescription)")
        }
        // Brightness is optional: a monitor that rejects VCP 0x10 keeps working
        // volume/mute, it just gets no brightness slider.
        do {
            let brightness = try client.get(0x10)
            let scale = try BrightnessScale(maximum: brightness.maximum)
            guard brightness.current <= brightness.maximum else { throw MixerError.invalid("Monitor brightness is outside its reported range") }
            brightnessScale = scale
            rawBrightness = brightness.current
        } catch {
            brightnessScale = nil
            rawBrightness = nil
            if case MixerError.unsupported(0x10) = error {
                brightnessIssue = "The monitor reports brightness (VCP 0x10) as unsupported."
            } else {
                brightnessIssue = "Brightness probe failed: \(error.localizedDescription)."
            }
            DebugLog.shared.write("Brightness probe unavailable: \(error.localizedDescription)")
        }
    }
    var brightnessPercent: Int? {
        guard let rawBrightness, let brightnessScale else { return nil }
        return brightnessScale.percent(raw: rawBrightness)
    }
    var snapshot: MonitorSnapshot {
        MonitorSnapshot(id: endpoint.id, key: endpoint.edid.key, name: endpoint.edid.name,
                        vendor: endpoint.edid.vendor, lenovo: endpoint.edid.isLenovoL27h4A,
                        percent: scale.percent(raw: rawVolume), muted: muted, muteIssue: muteIssue, route: endpoint.route,
                        brightnessPercent: brightnessPercent, brightnessIssue: brightnessIssue)
    }
}

struct MonitorSnapshot: Identifiable {
    let id: String
    let key: String
    let name: String
    let vendor: String
    let lenovo: Bool
    let percent: Int
    let muted: Bool?
    let muteIssue: String?
    let route: String
    let brightnessPercent: Int?
    let brightnessIssue: String?
}

/// All handles, probes, retries, and writes stay on this queue.
final class VolumeEngine {
    private let queue = DispatchQueue(label: "org.monitormixer.ddc", qos: .userInitiated)
    private var monitors: [String: Monitor] = [:]
    func refresh(id: String, completion: @escaping (Result<MonitorSnapshot, Error>) -> Void) {
        queue.async {
            let result: Result<MonitorSnapshot, Error> = Result {
                guard let existing = self.monitors[id] else { throw MixerError.invalid("Target disconnected; rescan displays") }
                let refreshed = try Monitor(endpoint: existing.endpoint)
                self.monitors[id] = refreshed
                return refreshed.snapshot
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
    func scan(completion: @escaping ([MonitorSnapshot], [String]) -> Void) {
        queue.async {
            self.monitors.removeAll()
            var issues: [String] = []
            var accepted: [MonitorSnapshot] = []
            for endpoint in DisplayDiscovery.scan(log: { DebugLog.shared.write($0) }) {
                do {
                    let monitor = try Monitor(endpoint: endpoint)
                    guard self.monitors[endpoint.id] == nil else { continue }
                    self.monitors[endpoint.id] = monitor
                    accepted.append(monitor.snapshot)
                    DebugLog.shared.write("Ready: \(endpoint.edid.name), EDID \(endpoint.edid.key), \(endpoint.route)")
                } catch {
                    let issue = "\(endpoint.edid.name): \(error.localizedDescription)"
                    issues.append(issue); DebugLog.shared.write(issue, always: true)
                }
            }
            DispatchQueue.main.async { completion(accepted, issues) }
        }
    }
    func apply(id: String, percent: Int, muted: Bool?, completion: @escaping (Result<MonitorSnapshot, Error>) -> Void) {
        queue.async {
            let result: Result<MonitorSnapshot, Error> = Result {
                guard let monitor = self.monitors[id] else { throw MixerError.invalid("Target disconnected; rescan displays") }
                let raw = monitor.scale.raw(percent: percent)
                if raw != monitor.rawVolume {
                    let actual = try monitor.client.setVerified(0x62, value: raw)
                    monitor.rawVolume = actual.current
                }
                if let muted, monitor.muted != nil, monitor.muted != muted {
                    _ = try monitor.client.setVerified(0x8d, value: muted ? 1 : 2)
                    monitor.muted = muted
                }
                return monitor.snapshot
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
    func applyBrightness(id: String, percent: Int, completion: @escaping (Result<MonitorSnapshot, Error>) -> Void) {
        queue.async {
            let result: Result<MonitorSnapshot, Error> = Result {
                guard let monitor = self.monitors[id] else { throw MixerError.invalid("Target disconnected; rescan displays") }
                guard let scale = monitor.brightnessScale, let current = monitor.rawBrightness else { throw MixerError.unsupported(0x10) }
                let raw = scale.raw(percent: percent)
                if raw != current {
                    let actual = try monitor.client.setVerified(0x10, value: raw)
                    monitor.rawBrightness = actual.current
                }
                return monitor.snapshot
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
