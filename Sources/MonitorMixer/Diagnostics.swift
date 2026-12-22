import AppKit
import ApplicationServices
import IOKit.hidsystem
import OSLog

enum MixerPreferences {
    // A suite matching the running app's domain may be rejected. In that case
    // standard already addresses the correct bundle domain. Plain SPM/CLI runs
    // use the explicit suite to share settings with the app.
    static let store: UserDefaults = {
        let identifier = "org.monitormixer.MonitorMixer"
        if Bundle.main.bundleIdentifier == identifier { return .standard }
        return UserDefaults(suiteName: identifier) ?? .standard
    }()
}

final class DebugLog {
    static let shared = DebugLog()
    private let queue = DispatchQueue(label: "org.monitormixer.log", qos: .utility)
    private let logger = Logger(subsystem: "org.monitormixer.MonitorMixer", category: "diagnostics")
    // Set on the main thread. Worker calls use a synchronized getter.
    private let lock = NSLock()
    private var active = false
    var enabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return active }
        set { lock.lock(); active = newValue; lock.unlock() }
    }
    func write(_ message: String, always: Bool = false) {
        guard always || enabled else { return }
        queue.async { [logger] in
            logger.notice("\(message, privacy: .public)")
            let line = "[MonitorMixer] \(message)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
    }
    func flush() { queue.sync {} }
}

/// A `kCGSessionEventTap` that decodes and consumes `.systemDefined` media keys
/// needs exactly one grant: **Accessibility**. Input Monitoring is reported only
/// as a fallback hint for the rare keyboard/macOS combination where the tap still
/// will not deliver events with Accessibility alone.
struct PermissionStatus {
    let accessibility = AXIsProcessTrusted()
    let inputMonitoring = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    var description: String {
        "Accessibility: \(accessibility ? "granted" : "not granted"); "
            + "Input Monitoring (optional): \(inputMonitoring ? "granted" : "not granted")"
    }
    /// Ask macOS to prompt for Accessibility. The system alert has its own
    /// "Open System Settings" button and only appears once per binary identity.
    static func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    static func requestInputMonitoring() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }
    static func openAccessibilitySettings() { openSettings("Privacy_Accessibility") }
    static func openInputMonitoringSettings() { openSettings("Privacy_ListenEvent") }
    static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }
    /// Clears MonitorMixer's own privacy entries so a fresh, un-stale grant can be
    /// made. Useful after replacing the app with a new build (a changed signature
    /// looks like a different app to macOS). Operates only on this bundle id.
    static func resetPrivacy(bundleID: String, completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<Void, Error> {
                for service in ["Accessibility", "ListenEvent"] {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                    process.arguments = ["reset", service, bundleID]
                    try process.run()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        throw NSError(domain: "MonitorMixer.PermissionReset", code: Int(process.terminationStatus),
                                      userInfo: [NSLocalizedDescriptionKey: "Could not reset \(service) (exit \(process.terminationStatus))."])
                    }
                }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}

enum CompetingApps {
    static var names: [String] {
        let known = ["monitorcontrol", "betterdisplay", "lunar", "soundsource", "eqmac"]
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard let name = app.localizedName, known.contains(where: { name.lowercased().contains($0) }) else { return nil }
            return name
        }
    }
}
