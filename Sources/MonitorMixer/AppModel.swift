import AppKit
import SwiftUI
import MonitorMixerCore

@MainActor
final class AppModel: ObservableObject {
    @Published var displays: [MonitorSnapshot] = []
    @Published var selectedID = ""
    @Published var message = "Looking for external displays…"
    @Published var issues: [String] = []
    @Published var scanning = false
    @Published var ready = false
    @Published var permissions = PermissionStatus()
    @Published var competitors: [String] = []
    @Published var tapRunning = false
    @Published var recoveries = 0
    @Published var captureOnly = false
    /// True when macOS's current sound output is an external display (HDMI/DisplayPort).
    /// Volume keys are only intercepted in that case; otherwise they pass through to macOS.
    @Published var audioOnMonitor = false
    @Published var debug: Bool { didSet { defaults.set(debug, forKey: "debug"); DebugLog.shared.enabled = debug } }
    /// Settings slider positions. Updated locally while dragging, synced back
    /// from confirmed DDC values in `activate`/`flush` completions.
    @Published var volumeSliderValue: Double = 0 {
        didSet {
            guard volumeEditing, ready, !captureOnly, let monitor = selected else { return }
            let livePercent = Int(volumeSliderValue.rounded())
            let liveMuted = livePercent == 0 && (isMutedForDisplay || monitor.supportsEmulatedMute)
            overlay.show(name: monitor.name, percent: livePercent, muted: liveMuted)
        }
    }
    @Published var brightnessSliderValue: Double = 0
    /// Presents the Debug sheet from Settings. Kept on the model (rather than
    /// view `@State`) so the sheet binding survives view updates.
    @Published var showDebugSettings = false
    @Published var resettingPermissions = false
    private var volumeEditing = false
    private var brightnessEditing = false

    /// Volume moves in fixed steps across the range, matching macOS's own 16 increments.
    static let volumeSteps = VolumeIntent.steps
    static func level(forPercent percent: Int) -> Int {
        VolumeIntent.level(forPercent: percent)
    }
    let defaults: UserDefaults
    let tap = MediaKeyTap()
    private let engine: VolumeEngineProtocol
    private let overlay: VolumePresenting
    private let audioWatcher = AudioOutputWatcher()
    private var volumeIntent = VolumeIntent(percent: 0, hardwareMuted: nil)
    private var desiredBrightnessPercent = 0
    private var brightnessRevision = 0
    private var brightnessInFlight = false
    private var confirmedEmulatedMute = false
    private var inFlight = false
    private var generation = 0
    private var pendingRevision = 0
    private var refreshTimer: Timer?
    var onStatus: ((MonitorSnapshot?, Bool) -> Void)?
    var selected: MonitorSnapshot? { displays.first { $0.id == selectedID } }
    var keyboardReady: Bool { ready && tapRunning && !captureOnly }
    /// Whether the selected monitor should be shown as muted (hardware VCP 0x8D or emulated).
    var isMutedForDisplay: Bool { confirmedEmulatedMute || selected?.muted == true }
    var canMute: Bool { selected?.canMute == true }
    /// The tap is live and could act; used for the green "ready" indicator.
    var keyboardActive: Bool { keyboardReady && audioOnMonitor }
    var statusTitle: String {
        if !tapRunning { return "Keyboard access needed" }
        if captureOnly { return "Key capture test" }
        if !ready { return "Needs attention" }
        return audioOnMonitor ? "Volume keys active" : "Keys go to macOS output"
    }
    var readyMessage: String {
        guard let selected else { return "Ready for your volume keys." }
        guard selected.canMute else { return "Volume is ready. This monitor has no supported mute control; F10 passes through to macOS." }
        return selected.muted == nil
            ? "Ready. F10 mutes by setting volume to 0 (this monitor has no hardware mute)."
            : "Ready for your volume keys."
    }
    var statusMessage: String {
        // A tap-creation error recorded before a successful retry must not
        // linger in the Monitor section once the tap is running.
        guard !tapRunning else {
            return message.hasPrefix("Cannot create the media-key tap") ? readyMessage : message
        }
        // Distinguish "not granted" from "granted but the tap isn't running":
        // the fix is different (grant vs. retry/relaunch).
        return permissions.accessibility
            ? "Accessibility is granted, but the media-key tap is not running. Click Retry tap below; if it persists, quit and reopen MonitorMixer."
            : "Volume keys cannot work yet. Turn on MonitorMixer under System Settings → Privacy & Security → Accessibility, then quit and reopen MonitorMixer."
    }
    var lastSavedVolume: Int? {
        guard let key = selected?.key else { return nil }
        return defaults.object(forKey: "volume.\(key)") as? Int
    }

    init(engine: VolumeEngineProtocol = VolumeEngine(), defaults: UserDefaults = MixerPreferences.store,
         overlay: VolumePresenting? = nil) {
        self.engine = engine
        self.defaults = defaults
        self.overlay = overlay ?? SystemOSD()
        debug = defaults.bool(forKey: "debug")
        DebugLog.shared.enabled = debug
        tap.shouldConsume = { [weak self] key in
            guard let self else { return false }
            // Only take over the volume keys when macOS is actually playing to an
            // external display. For built-in speakers, Bluetooth, USB or AirPlay,
            // let the key through so macOS controls its own volume as usual.
            // Cached flag, kept fresh by AudioOutputWatcher on every route change
            // plus the 3s poll, so the event-tap callback never blocks on CoreAudio.
            return self.ready && !self.captureOnly && self.audioOnMonitor && (key != .mute || self.canMute)
        }
        tap.onKey = { [weak self] key, consumed in
            guard let self else { return }
            if self.captureOnly { self.message = "Captured \(key.key) · \(key.isDown ? "down" : "up") · repeat \(key.isRepeat)"; return }
            guard consumed, key.shouldAct, self.ready else { return }
            switch key.key {
            case .up:
                self.volumeIntent.step(by: 1)
            case .down:
                self.volumeIntent.step(by: -1)
            case .mute:
                guard self.canMute else { return }
                self.volumeIntent.toggleMute(canEmulate: self.selected?.supportsEmulatedMute == true)
            }
            // Move the Settings slider immediately, before the DDC write
            // confirms (flush success re-syncs it to the actual value).
            if !self.volumeEditing { self.volumeSliderValue = Double(self.volumeIntent.percent) }
            self.pendingRevision += 1
            self.flush()
        }
        tap.onRecovery = { [weak self] in self?.recoveries += 1 }
    }
    func toggleMute() {
        guard ready, !captureOnly, canMute else { return }
        volumeIntent.toggleMute(canEmulate: selected?.supportsEmulatedMute == true)
        if !volumeEditing { volumeSliderValue = Double(volumeIntent.percent) }
        pendingRevision += 1
        flush()
    }
    /// Settings volume slider, on release. Unlike the keys it is an explicit
    /// request for this monitor, so it is not gated on `audioOnMonitor`.
    func setVolume(percent: Int) {
        guard ready, !captureOnly, selected != nil else { return }
        volumeIntent.setPercent(percent)
        if !volumeEditing { volumeSliderValue = Double(volumeIntent.percent) }
        pendingRevision += 1
        flush()
    }
    func commitVolumeSlider() { setVolume(percent: Int(volumeSliderValue.rounded())) }
    func volumeEditingChanged(_ editing: Bool) {
        volumeEditing = editing
        if !editing { commitVolumeSlider() }
    }
    func setBrightness(percent: Int) {
        guard ready, !captureOnly, selected?.brightnessPercent != nil else { return }
        desiredBrightnessPercent = min(100, max(0, percent))
        if !brightnessEditing { brightnessSliderValue = Double(desiredBrightnessPercent) }
        brightnessRevision += 1
        flushBrightness()
    }
    func commitBrightnessSlider() { setBrightness(percent: Int(brightnessSliderValue.rounded())) }
    func brightnessEditingChanged(_ editing: Bool) {
        brightnessEditing = editing
        if !editing { commitBrightnessSlider() }
    }
    /// −/+ stepper buttons flank both sliders; they move in 5% hops while
    /// dragging the slider itself moves in 1% steps.
    func adjustVolume(by delta: Int) {
        let percent = min(100, max(0, Int(volumeSliderValue.rounded()) + delta))
        volumeSliderValue = Double(percent)
        setVolume(percent: percent)
    }
    func adjustBrightness(by delta: Int) {
        let percent = min(100, max(0, Int(brightnessSliderValue.rounded()) + delta))
        brightnessSliderValue = Double(percent)
        setBrightness(percent: percent)
    }
    private func flushBrightness() {
        guard ready, !captureOnly, !brightnessInFlight, let monitor = selected,
              monitor.brightnessPercent != nil else { return }
        brightnessInFlight = true
        let token = generation, revision = brightnessRevision
        engine.applyBrightness(id: monitor.id, percent: desiredBrightnessPercent) { [weak self] result in
            guard let self, self.generation == token else { return }
            self.brightnessInFlight = false
            switch result {
            case .success(let actual):
                if let index = self.displays.firstIndex(where: { $0.id == actual.id }) { self.displays[index] = actual }
                if let brightness = actual.brightnessPercent {
                    self.defaults.set(brightness, forKey: "brightness.\(actual.key)")
                    if revision == self.brightnessRevision {
                        self.desiredBrightnessPercent = brightness
                        if !self.brightnessEditing { self.brightnessSliderValue = Double(brightness) }
                    }
                }
                if revision != self.brightnessRevision { self.flushBrightness() }
                self.onStatus?(actual, self.keyboardActive)
            case .failure(let error):
                // Keep `ready`: a rejected brightness write must not stop the
                // working volume keys. Revert the slider to the confirmed value.
                self.message = "Brightness failed: \(error.localizedDescription). Rescan displays to retry."
                DebugLog.shared.write(self.message, always: true)
                if revision != self.brightnessRevision {
                    self.flushBrightness()
                } else if let confirmed = self.selected?.brightnessPercent {
                    self.desiredBrightnessPercent = confirmed
                    if !self.brightnessEditing { self.brightnessSliderValue = Double(confirmed) }
                }
                self.overlay.showError("Monitor did not confirm the brightness change")
            }
        }
    }
    func start() {
        audioWatcher.onChange = { [weak self] in self?.refreshDiagnostics() }
        audioWatcher.start()
        retryTap()
        rescan()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDiagnostics() }
        }
    }
    func refreshDiagnostics() {
        permissions = PermissionStatus()
        competitors = CompetingApps.names
        tapRunning = tap.isRunning
        audioOnMonitor = AudioOutput.current?.isExternalDisplay ?? false
        onStatus?(selected, keyboardActive)
    }
    func retryTap() {
        refreshDiagnostics()
        do {
            try tap.start(listenOnly: captureOnly); tapRunning = true
            if message.hasPrefix("Cannot create the media-key tap") {
                message = ready ? readyMessage : "Checking external display volume support…"
            }
        }
        catch { tapRunning = false; message = error.localizedDescription; DebugLog.shared.write(message, always: true) }
        onStatus?(selected, keyboardActive)
    }
    func resetPermissions() {
        guard !resettingPermissions else { return }
        resettingPermissions = true
        PermissionStatus.resetPrivacy(bundleID: Bundle.main.bundleIdentifier ?? "org.monitormixer.MonitorMixer") { [weak self] result in
            guard let self else { return }
            self.resettingPermissions = false
            self.refreshDiagnostics()
            switch result {
            case .success: self.message = "Permissions reset. Grant access again, then quit and reopen MonitorMixer."
            case .failure(let error):
                self.message = "Permission reset failed: \(error.localizedDescription)"
                DebugLog.shared.write(self.message, always: true)
                self.overlay.showError(self.message)
            }
        }
    }
    func setCaptureOnly(_ value: Bool) {
        captureOnly = value
        engine.cancelPending()
        generation += 1; inFlight = false; brightnessInFlight = false; ready = false; scanning = false
        if value {
            debug = true
            message = "Key diagnostic: DDC paused. Volume keys pass through to macOS."
            retryTap()
        } else { retryTap(); rescan() }
    }
    func invalidateForDisplayChange() {
        engine.cancelPending()
        generation += 1; ready = false; inFlight = false; brightnessInFlight = false; scanning = false
        onStatus?(selected, false)
    }
    func rescan() {
        guard !captureOnly else { return }
        generation += 1
        let token = generation
        ready = false; inFlight = false; brightnessInFlight = false; scanning = true
        message = "Checking external display volume support…"
        onStatus?(selected, false)
        engine.scan { [weak self] displays, issues in
            guard let self, self.generation == token else { return }
            self.displays = displays; self.issues = issues; self.scanning = false
            let preferred = self.defaults.string(forKey: "selectedEDID")
            let target = displays.first { $0.key == preferred } ?? displays.first
            if let target { self.activate(target) }
            else {
                self.selectedID = ""
                self.message = "No external display answered the volume probe. Enable DDC/CI in the monitor’s menu, check its cable, then rescan."
                self.onStatus?(nil, false)
            }
        }
    }
    func select(_ id: String) {
        guard !scanning, !captureOnly, displays.contains(where: { $0.id == id }) else { return }
        engine.cancelPending()
        generation += 1; inFlight = false; brightnessInFlight = false; ready = false
        selectedID = id
        let token = generation
        message = "Reading the selected monitor’s current volume…"
        onStatus?(selected, false)
        engine.refresh(id: id) { [weak self] result in
            guard let self, token == self.generation else { return }
            switch result {
            case .success(let monitor):
                if let index = self.displays.firstIndex(where: { $0.id == id }) { self.displays[index] = monitor }
                self.activate(monitor)
            case .failure(let error): self.message = "Target unavailable: \(error.localizedDescription). Rescan displays."
            }
        }
    }
    private func activate(_ monitor: MonitorSnapshot) {
        selectedID = monitor.id; ready = true
        volumeEditing = false; brightnessEditing = false
        volumeSliderValue = Double(monitor.percent)
        if let brightness = monitor.brightnessPercent {
            desiredBrightnessPercent = brightness
            brightnessSliderValue = Double(brightness)
        }
        // Restore an emulated-mute state left behind at quit: live volume is 0 and
        // we saved a mute flag plus the pre-mute level for this EDID.
        confirmedEmulatedMute = monitor.supportsEmulatedMute && monitor.muted == nil
            && monitor.percent == 0 && defaults.bool(forKey: "mute.\(monitor.key)")
        volumeIntent = VolumeIntent(percent: monitor.percent, hardwareMuted: monitor.muted,
                                    emulatedMute: confirmedEmulatedMute,
                                    restorePercent: defaults.object(forKey: "volume.\(monitor.key)") as? Int ?? monitor.percent)
        defaults.set(monitor.key, forKey: "selectedEDID")
        message = readyMessage
        onStatus?(monitor, keyboardActive)
    }
    private func flush() {
        guard ready, !captureOnly, !inFlight, let monitor = selected else { return }
        inFlight = true
        let token = generation, revision = pendingRevision
        let request = volumeIntent
        engine.apply(id: monitor.id, percent: request.percent, muted: request.hardwareMuted) { [weak self] result in
            guard let self, self.generation == token else { return }
            self.inFlight = false
            switch result {
            case .success(let actual):
                if let index = self.displays.firstIndex(where: { $0.id == actual.id }) { self.displays[index] = actual }
                self.confirmedEmulatedMute = request.emulatedMute && actual.percent == 0
                if self.confirmedEmulatedMute {
                    // Persist the pre-mute level as the real volume so it survives a relaunch.
                    self.defaults.set(true, forKey: "mute.\(actual.key)")
                    self.defaults.set(request.restorePercent, forKey: "volume.\(actual.key)")
                } else {
                    self.defaults.set(actual.percent, forKey: "volume.\(actual.key)")
                    self.defaults.set(actual.muted ?? false, forKey: "mute.\(actual.key)")
                }
                self.onStatus?(actual, self.keyboardActive)
                self.overlay.show(name: actual.name, percent: actual.percent, muted: self.isMutedForDisplay)
                if revision != self.pendingRevision { self.flush() }
                else {
                    if !self.volumeEditing { self.volumeSliderValue = Double(actual.percent) }
                    self.volumeIntent = VolumeIntent(percent: actual.percent, hardwareMuted: actual.muted,
                                                     emulatedMute: self.confirmedEmulatedMute,
                                                     restorePercent: request.restorePercent)
                }
            case .failure(let error):
                self.ready = false
                self.message = "DDC failed: \(error.localizedDescription). Keys now pass through; rescan to reconnect."
                DebugLog.shared.write(self.message, always: true)
                if !self.volumeEditing, let confirmed = self.selected?.percent { self.volumeSliderValue = Double(confirmed) }
                self.onStatus?(self.selected, false)
                self.overlay.showError("Monitor did not confirm the change")
            }
        }
    }
    deinit { refreshTimer?.invalidate() }
}
