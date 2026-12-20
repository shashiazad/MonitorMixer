import AppKit
import SwiftUI
import MonitorMixerCore
import PrivateOSD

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
    @Published var volumeSliderValue: Double = 0
    @Published var brightnessSliderValue: Double = 0
    /// Presents the Debug sheet from Settings. Kept on the model (rather than
    /// view `@State`) so the sheet binding survives view updates.
    @Published var showDebugSettings = false

    /// Volume moves in fixed steps across the range, matching macOS's own 16 increments.
    static let volumeSteps = 16
    static func percent(forLevel level: Int) -> Int {
        Int((Double(min(volumeSteps, max(0, level))) * 100.0 / Double(volumeSteps)).rounded())
    }
    static func level(forPercent percent: Int) -> Int {
        Int((Double(min(100, max(0, percent))) * Double(volumeSteps) / 100.0).rounded())
    }
    let defaults = MixerPreferences.store
    let tap = MediaKeyTap()
    private let engine = VolumeEngine()
    private let overlay = SystemOSD()
    private let audioWatcher = AudioOutputWatcher()
    private var desiredPercent = 0
    private var desiredMuted: Bool?
    private var desiredLevel = 0
    private var desiredBrightnessPercent = 0
    private var brightnessRevision = 0
    private var brightnessInFlight = false
    /// Set when F10 mute is emulated by driving volume to 0 (monitor lacks VCP 0x8D).
    private var muteEmulated = false
    private var preMuteLevel = 0
    private var inFlight = false
    private var generation = 0
    private var pendingRevision = 0
    private var refreshTimer: Timer?
    var onStatus: ((MonitorSnapshot?, Bool) -> Void)?
    var selected: MonitorSnapshot? { displays.first { $0.id == selectedID } }
    var keyboardReady: Bool { ready && tapRunning && !captureOnly }
    /// Whether the selected monitor should be shown as muted (hardware VCP 0x8D or emulated).
    var isMutedForDisplay: Bool { muteEmulated || selected?.muted == true }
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

    init() {
        let saved = MixerPreferences.store
        debug = saved.bool(forKey: "debug")
        DebugLog.shared.enabled = debug
        tap.shouldConsume = { [weak self] _ in
            guard let self else { return false }
            // Only take over the volume keys when macOS is actually playing to an
            // external display. For built-in speakers, Bluetooth, USB or AirPlay,
            // let the key through so macOS controls its own volume as usual.
            // Queried live (not the cached flag) so the very first press is correct.
            // Cached flag, kept fresh by AudioOutputWatcher on every route change
            // plus the 3s poll, so the event-tap callback never blocks on CoreAudio.
            return self.ready && !self.captureOnly && self.audioOnMonitor
        }
        tap.onKey = { [weak self] key, consumed in
            guard let self else { return }
            if self.captureOnly { self.message = "Captured \(key.key) · \(key.isDown ? "down" : "up") · repeat \(key.isRepeat)"; return }
            guard consumed, key.shouldAct, self.ready else { return }
            switch key.key {
            case .up:
                if self.muteEmulated { self.muteEmulated = false; self.desiredLevel = self.preMuteLevel }
                self.desiredLevel = min(Self.volumeSteps, self.desiredLevel + 1)
            case .down:
                if self.muteEmulated { self.muteEmulated = false; self.desiredLevel = self.preMuteLevel }
                self.desiredLevel = max(0, self.desiredLevel - 1)
            case .mute:
                self.applyMuteToggle()
            }
            self.desiredPercent = Self.percent(forLevel: self.desiredLevel)
            // Move the Settings slider immediately, before the DDC write
            // confirms (flush success re-syncs it to the actual value).
            self.volumeSliderValue = Double(self.desiredPercent)
            self.pendingRevision += 1
            self.flush()
        }
        tap.onRecovery = { [weak self] in self?.recoveries += 1 }
    }
    private func applyMuteToggle() {
        if let muted = desiredMuted {
            desiredMuted = !muted                    // native VCP 0x8D mute
        } else if muteEmulated {
            muteEmulated = false                     // unmute: restore level
            desiredLevel = preMuteLevel
        } else {
            preMuteLevel = desiredLevel              // mute: remember, drop to 0
            desiredLevel = 0
            muteEmulated = true
        }
    }
    func toggleMute() {
        guard ready, !captureOnly else { return }
        applyMuteToggle()
        desiredPercent = Self.percent(forLevel: desiredLevel)
        volumeSliderValue = Double(desiredPercent)
        pendingRevision += 1
        flush()
    }
    /// Settings volume slider, on release. Unlike the keys it is an explicit
    /// request for this monitor, so it is not gated on `audioOnMonitor`.
    func setVolume(percent: Int) {
        guard ready, !captureOnly, selected != nil else { return }
        let clamped = min(100, max(0, percent))
        if muteEmulated { muteEmulated = false }
        if clamped > 0, desiredMuted == true { desiredMuted = false }
        desiredLevel = Self.level(forPercent: clamped)
        // The slider moves in 1% steps (like brightness); only the F11/F12
        // keys snap to the 16 macOS steps, via `desiredLevel`.
        desiredPercent = clamped
        pendingRevision += 1
        flush()
    }
    func commitVolumeSlider() { setVolume(percent: Int(volumeSliderValue.rounded())) }
    func setBrightness(percent: Int) {
        guard ready, !captureOnly, selected?.brightnessPercent != nil else { return }
        desiredBrightnessPercent = min(100, max(0, percent))
        brightnessRevision += 1
        flushBrightness()
    }
    func commitBrightnessSlider() { setBrightness(percent: Int(brightnessSliderValue.rounded())) }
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
                        self.brightnessSliderValue = Double(brightness)
                    }
                }
                if revision != self.brightnessRevision { self.flushBrightness() }
                self.onStatus?(actual, self.keyboardActive)
            case .failure(let error):
                // Keep `ready`: a rejected brightness write must not stop the
                // working volume keys. Revert the slider to the confirmed value.
                self.message = "Brightness failed: \(error.localizedDescription). Rescan displays to retry."
                DebugLog.shared.write(self.message, always: true)
                if let confirmed = self.selected?.brightnessPercent {
                    self.desiredBrightnessPercent = confirmed
                    self.brightnessSliderValue = Double(confirmed)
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
            self?.refreshDiagnostics()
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
    func setCaptureOnly(_ value: Bool) {
        captureOnly = value
        generation += 1; inFlight = false; brightnessInFlight = false; ready = false; scanning = false
        if value {
            debug = true
            message = "Key diagnostic: DDC paused. Volume keys pass through to macOS."
            retryTap()
        } else { retryTap(); rescan() }
    }
    func invalidateForDisplayChange() {
        generation += 1; ready = false; inFlight = false; brightnessInFlight = false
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
        guard displays.contains(where: { $0.id == id }) else { return }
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
        desiredPercent = monitor.percent; desiredMuted = monitor.muted
        desiredLevel = Self.level(forPercent: monitor.percent)
        volumeSliderValue = Double(monitor.percent)
        if let brightness = monitor.brightnessPercent {
            desiredBrightnessPercent = brightness
            brightnessSliderValue = Double(brightness)
        }
        muteEmulated = false
        preMuteLevel = desiredLevel
        // Restore an emulated-mute state left behind at quit: live volume is 0 and
        // we saved a mute flag plus the pre-mute level for this EDID.
        if monitor.muted == nil, monitor.percent == 0, defaults.bool(forKey: "mute.\(monitor.key)") {
            muteEmulated = true
            preMuteLevel = Self.level(forPercent: defaults.object(forKey: "volume.\(monitor.key)") as? Int ?? 0)
        }
        defaults.set(monitor.key, forKey: "selectedEDID")
        message = monitor.muted == nil
            ? "Ready. F10 mutes by setting volume to 0 (this monitor has no hardware mute)."
            : "Ready for your volume keys."
        onStatus?(monitor, keyboardActive)
    }
    private func flush() {
        guard ready, !captureOnly, !inFlight, let monitor = selected else { return }
        inFlight = true
        let token = generation, revision = pendingRevision
        engine.apply(id: monitor.id, percent: desiredPercent, muted: desiredMuted) { [weak self] result in
            guard let self, self.generation == token else { return }
            self.inFlight = false
            switch result {
            case .success(let actual):
                if let index = self.displays.firstIndex(where: { $0.id == actual.id }) { self.displays[index] = actual }
                if self.muteEmulated {
                    // Persist the pre-mute level as the real volume so it survives a relaunch.
                    self.defaults.set(true, forKey: "mute.\(actual.key)")
                    self.defaults.set(Self.percent(forLevel: self.preMuteLevel), forKey: "volume.\(actual.key)")
                } else {
                    self.defaults.set(actual.percent, forKey: "volume.\(actual.key)")
                    self.defaults.set(actual.muted ?? false, forKey: "mute.\(actual.key)")
                }
                self.onStatus?(actual, self.keyboardActive)
                self.overlay.show(name: actual.name, percent: actual.percent, muted: self.isMutedForDisplay)
                // Always reflect the confirmed value in the slider, including
                // intermediate steps while keys are being held/repeated.
                self.volumeSliderValue = Double(actual.percent)
                if revision != self.pendingRevision { self.flush() }
                else {
                    self.desiredPercent = actual.percent; self.desiredMuted = actual.muted
                    if !self.muteEmulated { self.desiredLevel = Self.level(forPercent: actual.percent) }
                }
            case .failure(let error):
                self.ready = false
                self.message = "DDC failed: \(error.localizedDescription). Keys now pass through; rescan to reconnect."
                DebugLog.shared.write(self.message, always: true)
                if let confirmed = self.selected?.percent { self.volumeSliderValue = Double(confirmed) }
                self.onStatus?(self.selected, false)
                self.overlay.showError("Monitor did not confirm the change")
            }
        }
    }
    deinit { refreshTimer?.invalidate() }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "display").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MonitorMixer").font(.system(size: 24, weight: .bold))
                    Text("Monitor volume, mute & brightness").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.showDebugSettings = true } label: { Label("Debug", systemImage: "bug") }
                    .buttonStyle(.bordered)
                    .help("Permissions details, diagnostics and test tools")
            }
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("Monitor")
                card {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 10) {
                            HStack(spacing: 7) {
                                Image(systemName: statusIcon).font(.system(size: 13, weight: .semibold))
                                Text(model.statusTitle).font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(statusColor)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(statusColor.opacity(0.12), in: Capsule())
                            Spacer()
                            if model.scanning { ProgressView().controlSize(.small) }
                            Button("Rescan") { model.rescan() }
                                .buttonStyle(.bordered).controlSize(.small)
                                .disabled(model.scanning || model.captureOnly)
                        }
                        if !model.displays.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Display").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                                Picker("", selection: Binding(get: { model.selectedID }, set: { model.select($0) })) {
                                    ForEach(model.displays) { display in
                                        Text(display.name).tag(display.id)
                                    }
                                }
                                .labelsHidden().pickerStyle(.menu)
                                .disabled(model.captureOnly)
                            }
                        }
                        if let target = model.selected {
                            let slidersDisabled = !model.ready || model.captureOnly || model.scanning
                            // Volume at 0 reads as muted on the icon, even when
                            // it isn't the emulated/native mute state.
                            let volumeSilent = model.isMutedForDisplay || Int(model.volumeSliderValue.rounded()) == 0
                            Divider()
                            sliderControl(icon: volumeSilent ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                          color: .blue, title: "Volume",
                                          value: $model.volumeSliderValue, step: 1,
                                          percent: Int(model.volumeSliderValue.rounded()), disabled: slidersDisabled,
                                          iconColor: volumeSilent ? .red : .blue,
                                          onIconTap: { model.toggleMute() },
                                          onDecrease: { model.adjustVolume(by: -5) },
                                          onIncrease: { model.adjustVolume(by: 5) },
                                          onCommit: { model.commitVolumeSlider() })
                            if target.brightnessPercent != nil {
                                sliderControl(icon: "sun.min.fill", color: .orange, title: "Brightness",
                                              value: $model.brightnessSliderValue, step: 1,
                                              percent: Int(model.brightnessSliderValue.rounded()), disabled: slidersDisabled,
                                              onDecrease: { model.adjustBrightness(by: -5) },
                                              onIncrease: { model.adjustBrightness(by: 5) },
                                              onCommit: { model.commitBrightnessSlider() })
                            } else {
                                sliderControl(icon: "sun.min.fill", color: .orange, title: "Brightness",
                                              value: .constant(0), step: 1, percent: 0, disabled: true,
                                              onCommit: {})
                                if let issue = target.brightnessIssue {
                                    Text(issue).font(.system(size: 12)).foregroundStyle(.secondary)
                                        .padding(.leading, 54)
                                }
                            }
                        }
                        Text(model.statusMessage).font(.system(size: 13)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if model.ready, model.tapRunning, !model.captureOnly, !model.audioOnMonitor {
                            Text("macOS sound output is not this monitor, so F10–F12 currently adjust the Mac’s own volume. Choose the monitor under Sound output to control it here.")
                                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        // The Keyboard access card already spells out the keys
                        // once it's green, so only show this hint while not ready.
                        if !keyboardFullyReady {
                            Text("Keyboard: F10 mute · F11 volume down · F12 volume up. Or drag the sliders, use −/+, or click the speaker icon to mute.")
                                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("Keyboard access")
                card {
                    HStack(spacing: 14) {
                        iconTile("keyboard", color: .purple)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(keyboardTitle)
                                .font(.system(size: 15, weight: .semibold))
                            Text(keyboardDetail)
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Circle().fill(keyboardFullyReady ? Color.green : Color.orange).frame(width: 10, height: 10)
                        if !model.permissions.accessibility {
                            Button("Grant…") { PermissionStatus.requestAccessibility(); model.refreshDiagnostics() }
                                .buttonStyle(.borderedProminent)
                        } else if !model.tapRunning {
                            Button("Retry tap") { model.retryTap() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Text("Changes are sent to your monitor over DDC/CI. Volume keys move in 16 steps like macOS; sliders adjust by 1%.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button("Quit MonitorMixer") { NSApp.terminate(nil) }
                    .buttonStyle(.bordered)
            }
        }.padding(26).frame(width: 620)
        .sheet(isPresented: $model.showDebugSettings) { DebugView(model: model) }
    }
    /// Small-caps section heading with a hairline rule, used above every card.
    func sectionHeader(_ title: String) -> some View {
        HStack(spacing: 10) {
            Text(title.uppercased()).font(.system(size: 12, weight: .bold)).tracking(1)
                .foregroundStyle(.secondary)
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
        }
    }
    /// White card surface with a subtle border, used for every section.
    @ViewBuilder func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1))
    }
    /// Fixed-size tinted icon tile; identical for every control row.
    func iconTile(_ name: String, color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9).fill(color.opacity(0.14))
            Image(systemName: name).font(.system(size: 17, weight: .semibold)).foregroundStyle(color)
        }
        .frame(width: 40, height: 40)
    }
    /// The one slider layout: colored icon tile + title/value heading over a
    /// large slider + −/+ steppers on the right. Volume and brightness both
    /// use this, so their structure, fonts and sizes are identical — only
    /// icon and accent color differ. The volume tile is also the mute button.
    @ViewBuilder func sliderControl(icon: String, color: Color, title: String, value: Binding<Double>,
                                    step: Double, percent: Int, disabled: Bool,
                                    iconColor: Color? = nil, onIconTap: (() -> Void)? = nil,
                                    onDecrease: @escaping () -> Void = {},
                                    onIncrease: @escaping () -> Void = {},
                                    onCommit: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 14) {
            if let onIconTap {
                Button(action: onIconTap) { iconTile(icon, color: iconColor ?? color) }
                    .buttonStyle(.plain)
                    .disabled(disabled)
            } else {
                iconTile(icon, color: iconColor ?? color)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text("\(percent)%").font(.system(size: 17, weight: .bold)).monospacedDigit()
                        .foregroundStyle(color).frame(minWidth: 52, alignment: .trailing)
                }
                Slider(value: value, in: 0...100, step: step) { editing in
                    if !editing { onCommit() }
                }
                .controlSize(.large)
                .tint(color)
                .disabled(disabled)
                .accessibilityLabel("Monitor \(title.lowercased())")
                .accessibilityValue("\(percent)%")
            }
            HStack(spacing: 6) {
                stepperButton("minus", disabled: disabled, action: onDecrease)
                stepperButton("plus", disabled: disabled, action: onIncrease)
            }
            .frame(width: 68, alignment: .trailing)
        }
    }
    func stepperButton(_ name: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 12, weight: .bold))
                .foregroundStyle(disabled ? Color.secondary : Color.primary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.secondary.opacity(disabled ? 0.06 : 0.12)))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(name == "minus" ? "Decrease" : "Increase")
    }
    var keyboardFullyReady: Bool {
        model.permissions.accessibility && model.tapRunning && !model.captureOnly
    }
    /// The three non-ready states have different fixes, so name them separately
    /// instead of calling all of them "Permission needed".
    var keyboardTitle: String {
        if !model.permissions.accessibility { return "Permission needed" }
        if model.captureOnly { return "Key capture test" }
        if !model.tapRunning { return "Keyboard access not running" }
        return "Ready to use"
    }
    var keyboardDetail: String {
        if !model.permissions.accessibility {
            return "MonitorMixer needs Accessibility to intercept the volume keys. Grant access, then quit and reopen MonitorMixer."
        }
        if model.captureOnly {
            return "Test mode is on (in Debug): keys pass through and DDC is paused. Turn it off in Debug to use the sliders."
        }
        if !model.tapRunning {
            return "Accessibility is granted, but the media-key tap isn't running. Click Retry tap — more detail is under Debug."
        }
        return "F10 mute · F11 volume down · F12 volume up"
    }
    var statusIcon: String {
        if model.keyboardActive { return "checkmark.circle.fill" }
        if model.keyboardReady { return "info.circle.fill" }        // tap live, output elsewhere
        return "exclamationmark.circle"
    }
    var statusColor: Color {
        if model.keyboardActive { return .green }
        if model.keyboardReady { return .secondary }
        return .orange
    }
}

/// Everything kept off the main page: permission details, monitor technicals,
/// and diagnostic toggles/tests. Opened from the Debug button in Settings.
struct DebugView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("Debug & diagnostics").font(.title2.bold())
                    Spacer()
                    Button("Done") { model.showDebugSettings = false }
                }
                GroupBox("Selected monitor") {
                    VStack(alignment: .leading, spacing: 6) {
                        if let target = model.selected {
                            Text("\(target.name) · \(target.route)")
                            Text("EDID \(target.key)")
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Volume \(target.percent)% · \(muteLabel(target)) · brightness \(target.brightnessPercent.map { "\($0)%" } ?? "unsupported")")
                            if let saved = model.lastSavedVolume {
                                Text("Last saved by MonitorMixer: \(saved)%").font(.caption).foregroundStyle(.secondary)
                            }
                            if target.lenovo { Text("Lenovo L27h-4A identified by EDID").font(.caption).foregroundStyle(.secondary) }
                            if let issue = target.muteIssue {
                                Text(issue).font(.caption).foregroundStyle(.secondary)
                            }
                            if let issue = target.brightnessIssue {
                                Text(issue).font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("No monitor selected")
                        }
                        ForEach(model.issues, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                    }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Keyboard access") {
                    VStack(alignment: .leading, spacing: 10) {
                        permissionRow("Accessibility", granted: model.permissions.accessibility) {
                            PermissionStatus.openAccessibilitySettings()
                        }
                        Text("This is the only permission MonitorMixer needs. macOS uses it to let the app see the volume keys and stop them from also changing the built-in output.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Circle().fill(model.tapRunning ? Color.green : Color.orange).frame(width: 8, height: 8)
                            Text(model.tapRunning ? "Media-key tap is running" : "Media-key tap is not running")
                            Spacer()
                            if !model.permissions.accessibility {
                                Button("Grant…") { PermissionStatus.requestAccessibility(); model.refreshDiagnostics() }
                            }
                            Button("Retry tap") { model.retryTap() }
                        }
                        if model.permissions.accessibility && !model.tapRunning {
                            Text("Accessibility is on but the tap will not start. A few keyboards also need Input Monitoring — enable MonitorMixer there too.")
                                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            Button("Open Input Monitoring") {
                                PermissionStatus.requestInputMonitoring()
                                PermissionStatus.openInputMonitoringSettings()
                            }.font(.caption)
                        }
                        Text("After granting or changing access, quit and reopen MonitorMixer. If F-keys type as F1–F12, hold Fn/Globe.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Reset permissions") {
                                PermissionStatus.resetPrivacy(bundleID: Bundle.main.bundleIdentifier ?? "org.monitormixer.MonitorMixer")
                                model.refreshDiagnostics()
                            }
                            Text("Use after installing a new version.").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Show app in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                            }
                        }
                    }.padding(8)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Debug logging (Console + stderr)", isOn: $model.debug)
                    Toggle("Test key capture only — pause DDC", isOn: Binding(get: { model.captureOnly }, set: { model.setCaptureOnly($0) }))
                    HStack {
                        Text("Tap recoveries: \(model.recoveries)").foregroundStyle(.secondary)
                        Spacer()
                        Button("Test tap recovery") { model.tap.simulateRecovery() }.disabled(!model.tapRunning)
                    }
                    if !model.competitors.isEmpty {
                        Text("Possible competing key consumers: \(model.competitors.joined(separator: ", ")). Quit them manually before testing.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }.font(.callout)
            }.padding(26).frame(width: 620)
        }.frame(width: 620, height: 640)
    }
    func muteLabel(_ target: MonitorSnapshot) -> String {
        if let muted = target.muted { return muted ? "Muted" : "Sound on" }
        return model.isMutedForDisplay ? "Muted (via volume)" : "F10 mutes via volume"
    }
    func permissionRow(_ label: String, granted: Bool, open: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(label)
            Spacer()
            Text(granted ? "Granted" : "Needed").foregroundStyle(.secondary)
            Button("Open Settings", action: open)
        }
    }
}

/// Shows the change through the native macOS volume bezel (the same OSD the system
/// uses for its own volume keys). Falls back to a plain overlay when the private
/// OSD API is not available on this macOS version.
final class SystemOSD {
    private let fallback = VolumeOverlay()
    func show(name: String, percent: Int, muted: Bool) {
        let total = UInt32(AppModel.volumeSteps)
        let filled = UInt32(AppModel.level(forPercent: percent))
        if !MMShowVolumeOSD(CGMainDisplayID(), filled, total, muted) {
            fallback.show(name: name, percent: percent, muted: muted)
        }
    }
    func showError(_ text: String) { fallback.showError(text) }
}

final class VolumeOverlay {
    /// A single persistent SwiftUI view observes this, so value changes animate
    /// the bar smoothly instead of the panel snapping between recreated views.
    private final class State: ObservableObject {
        @Published var name = ""
        @Published var percent = 0
        @Published var muted = false
        @Published var error: String?
    }
    private let state = State()
    private var panel: NSPanel?
    private var hide: DispatchWorkItem?

    func show(name: String, percent: Int, muted: Bool) {
        state.error = nil; state.name = name; state.percent = percent; state.muted = muted
        present()
    }
    func showError(_ text: String) {
        state.error = text
        present()
    }
    private func present() {
        hide?.cancel()
        if panel == nil {
            let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 150),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = true
            window.level = .statusBar; window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.contentView = NSHostingView(rootView: OverlayView(state: state))
            panel = window
        }
        guard let panel, let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = NSSize(width: 240, height: max(120, content.fittingSize.height))
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY + 70, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        let work = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }

    private struct OverlayView: View {
        @ObservedObject var state: State
        var body: some View {
            Group {
                if let error = state.error {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").font(.title)
                        Text(error).font(.callout).multilineTextAlignment(.center)
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: state.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 30))
                        Text(state.muted ? "Muted" : "\(state.percent)%").font(.title2.bold().monospacedDigit())
                        ProgressView(value: Double(state.muted ? 0 : state.percent), total: 100)
                            .tint(state.muted ? .secondary : .accentColor)
                            .animation(.easeOut(duration: 0.18), value: state.percent)
                            .animation(.easeOut(duration: 0.18), value: state.muted)
                        Text(state.name).font(.caption).lineLimit(1)
                    }
                }
            }
            .padding(22)
            .frame(width: 240)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }
}
