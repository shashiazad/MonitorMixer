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
    var brightnessVerified = true
    init(endpoint: DisplayEndpoint, checkCancellation: @escaping () throws -> Void = {}) throws {
        self.endpoint = endpoint
        client = DDCClient(transport: endpoint.transport, log: { DebugLog.shared.write($0) },
                           checkCancellation: checkCancellation)
        let volume = try client.get(0x62)
        scale = try VolumeScale(maximum: volume.maximum)
        guard volume.current <= volume.maximum else { throw MixerError.invalid("Monitor volume is outside its reported range") }
        rawVolume = volume.current
        do {
            let value = try client.get(0x8d).current & 0xff
            muted = value == 1 ? true : value == 2 ? false : nil
            if muted == nil { muteIssue = "The monitor returned an unknown mute state." }
        } catch {
            if error is CancellationError { throw error }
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
            if error is CancellationError { throw error }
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
                        brightnessPercent: brightnessPercent, brightnessIssue: brightnessIssue,
                        supportsEmulatedMute: scale.supportsEmulatedMute)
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
    let supportsEmulatedMute: Bool
    var canMute: Bool { muted != nil || supportsEmulatedMute }
}

protocol VolumeEngineProtocol: AnyObject {
    func cancelPending()
    func scan(completion: @escaping @MainActor ([MonitorSnapshot], [String]) -> Void)
    func refresh(id: String, completion: @escaping @MainActor (Result<MonitorSnapshot, Error>) -> Void)
    func apply(id: String, percent: Int, muted: Bool?, completion: @escaping @MainActor (Result<MonitorSnapshot, Error>) -> Void)
    func applyBrightness(id: String, percent: Int, completion: @escaping @MainActor (Result<MonitorSnapshot, Error>) -> Void)
}

/// Cancellation is checked before each transfer; an OS call already in progress
/// is allowed to return. The lock is never held during hardware access.
private final class WorkToken {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
    func check() throws {
        if isCancelled { throw CancellationError() }
    }
}

/// All handles, probes, retries, and writes stay on this queue.
final class VolumeEngine: VolumeEngineProtocol {
    private let queue: DispatchQueue
    private let discover: () -> [DisplayEndpoint]
    private let tokenLock = NSLock()
    private var token = WorkToken()
    private var monitors: [String: Monitor] = [:]

    init(queue: DispatchQueue = DispatchQueue(label: "org.monitormixer.ddc", qos: .userInitiated),
         discover: @escaping () -> [DisplayEndpoint] = { DisplayDiscovery.scan(log: { DebugLog.shared.write($0) }) }) {
        self.queue = queue
        self.discover = discover
    }
    func cancelPending() {
        tokenLock.lock(); defer { tokenLock.unlock() }
        token.cancel()
        token = WorkToken()
    }
    private func currentToken() -> WorkToken {
        tokenLock.lock(); defer { tokenLock.unlock() }
        return token
    }
    func refresh(id: String, completion: @escaping @MainActor (Result<MonitorSnapshot, Error>) -> Void) {
        let token = currentToken()
        queue.async {
            guard !token.isCancelled else { return }
            let result: Result<MonitorSnapshot, Error> = Result {
                guard let existing = self.monitors[id] else { throw MixerError.invalid("Target disconnected; rescan displays") }
                let refreshed = try Monitor(endpoint: existing.endpoint, checkCancellation: token.check)
                self.monitors[id] = refreshed
                return refreshed.snapshot
            }
            DispatchQueue.main.async { if !token.isCancelled { completion(result) } }
        }
    }
    func scan(completion: @escaping @MainActor ([MonitorSnapshot], [String]) -> Void) {
        cancelPending()
        let token = currentToken()
        queue.async {
            guard !token.isCancelled else { return }
            self.monitors.removeAll()
            var issues: [String] = []
            var accepted: [MonitorSnapshot] = []
            for endpoint in self.discover() {
                do {
                    try token.check()
                    guard self.monitors[endpoint.id] == nil else { continue }
                    let monitor = try Monitor(endpoint: endpoint, checkCancellation: token.check)
                    self.monitors[endpoint.id] = monitor
                    accepted.append(monitor.snapshot)
                    DebugLog.shared.write("Ready: \(endpoint.edid.name), EDID \(endpoint.edid.key), \(endpoint.route)")
                } catch {
                    if error is CancellationError { return }
                    let issue = "\(endpoint.edid.name): \(error.localizedDescription)"
                    issues.append(issue); DebugLog.shared.write(issue, always: true)
                }
            }
            DispatchQueue.main.async { if !token.isCancelled { completion(accepted, issues) } }
        }
    }
    func apply(id: String, percent: Int, muted: Bool?, completion: @escaping @MainActor (Result<MonitorSnapshot, Error>) -> Void) {
        let token = currentToken()
        queue.async {
            guard !token.isCancelled else { return }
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
            DispatchQueue.main.async { if !token.isCancelled { completion(result) } }
        }
    }
    func applyBrightness(id: String, percent: Int, completion: @escaping @MainActor (Result<MonitorSnapshot, Error>) -> Void) {
        let token = currentToken()
        queue.async {
            guard !token.isCancelled else { return }
            let result: Result<MonitorSnapshot, Error> = Result {
                guard let monitor = self.monitors[id] else { throw MixerError.invalid("Target disconnected; rescan displays") }
                guard let scale = monitor.brightnessScale, let current = monitor.rawBrightness else { throw MixerError.unsupported(0x10) }
                let raw = scale.raw(percent: percent)
                if !monitor.brightnessVerified || raw != current {
                    monitor.brightnessVerified = false
                    let actual = try monitor.client.setVerified(0x10, value: raw)
                    monitor.rawBrightness = actual.current
                    monitor.brightnessVerified = true
                }
                return monitor.snapshot
            }
            DispatchQueue.main.async { if !token.isCancelled { completion(result) } }
        }
    }
}
