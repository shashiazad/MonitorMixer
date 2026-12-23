import XCTest
import MonitorMixerCore
@testable import MonitorMixer

final class AppModelTests: XCTestCase {
    @MainActor func testUnsupportedMutePassesThroughAndDoesNotWrite() async {
        let f = Fixture(snapshot: snapshot(supportsEmulatedMute: false))
        f.model.audioOnMonitor = true
        XCTAssertFalse(f.model.tap.shouldConsume(.mute))
        XCTAssertTrue(f.model.tap.shouldConsume(.up))
        f.model.toggleMute()
        XCTAssertTrue(f.engine.requests.isEmpty)
        XCTAssertFalse(f.model.isMutedForDisplay)
    }

    @MainActor func testNativeMuteDoesNotQuantizeVolume() async {
        let f = Fixture(snapshot: snapshot(percent: 10, muted: false))
        f.model.toggleMute()
        XCTAssertEqual(f.engine.requests.last?.percent, 10)
        XCTAssertEqual(f.engine.requests.last?.muted, true)
    }

    @MainActor func testMuteCompletionPersistsItsOwnIntentWhenUnmuteIsPending() async {
        let f = Fixture(snapshot: snapshot(percent: 10))
        f.model.toggleMute()
        f.model.toggleMute()
        XCTAssertFalse(f.model.isMutedForDisplay)
        f.engine.finishVolume(.success(snapshot(percent: 0)))
        XCTAssertTrue(f.model.isMutedForDisplay)
        XCTAssertTrue(f.defaults.bool(forKey: "mute.display-key"))
        XCTAssertEqual(f.defaults.integer(forKey: "volume.display-key"), 10)
        XCTAssertEqual(f.engine.requests.last?.percent, 10)
        XCTAssertEqual(f.overlay.lastMuted, true)
        f.engine.finishVolume(.failure(MixerError.transport("Restore failed")))
        XCTAssertFalse(f.model.ready)
        XCTAssertEqual(f.defaults.integer(forKey: "volume.display-key"), 10)
        XCTAssertTrue(f.defaults.bool(forKey: "mute.display-key"))
        // A later scan restores the saved exact percentage, not a keyboard step.
        f.model.rescan()
        f.engine.finishScan([snapshot(percent: 0)])
        f.model.toggleMute()
        XCTAssertEqual(f.engine.requests.last?.percent, 10)
    }

    @MainActor func testSelectionDuringScanCannotStrandScanningState() async {
        let f = Fixture(snapshot: snapshot())
        f.model.rescan()
        f.model.select("display-id")
        XCTAssertEqual(f.engine.refreshCount, 0)
        f.engine.finishScan([snapshot()])
        XCTAssertFalse(f.model.scanning)
        XCTAssertTrue(f.model.ready)
    }

    @MainActor func testOldCompletionDoesNotOverwriteNewerStepperIntent() async {
        let f = Fixture(snapshot: snapshot(percent: 15))
        f.model.adjustVolume(by: 5)
        f.model.adjustVolume(by: 5)
        f.engine.finishVolume(.success(snapshot(percent: 20)))
        XCTAssertEqual(f.model.volumeSliderValue, 25)
        XCTAssertEqual(f.engine.requests.last?.percent, 25)
        f.model.adjustVolume(by: 5)
        f.engine.finishVolume(.success(snapshot(percent: 25)))
        XCTAssertEqual(f.model.volumeSliderValue, 30)
        XCTAssertEqual(f.engine.requests.last?.percent, 30)
    }

    @MainActor func testCompletionCannotOverwriteActiveSliderDrag() async {
        let f = Fixture(snapshot: snapshot())
        f.model.setVolume(percent: 20)
        f.model.volumeEditingChanged(true)
        f.model.volumeSliderValue = 55
        f.engine.finishVolume(.success(snapshot(percent: 20)))
        XCTAssertEqual(f.model.volumeSliderValue, 55)
        f.model.volumeEditingChanged(false)
        XCTAssertEqual(f.engine.requests.last?.percent, 55)
    }

    @MainActor func testLiveVolumeDragUpdatesOverlayImmediately() async {
        let f = Fixture(snapshot: snapshot(percent: 20))
        f.model.volumeEditingChanged(true)
        f.model.volumeSliderValue = 55
        XCTAssertEqual(f.overlay.lastPercent, 55)
        XCTAssertEqual(f.overlay.lastMuted, false)
    }

    @MainActor func testBrightnessCompletionCannotOverwriteActiveDrag() async {
        let f = Fixture(snapshot: snapshot())
        f.model.setBrightness(percent: 60)
        f.model.brightnessEditingChanged(true)
        f.model.brightnessSliderValue = 75
        f.engine.finishBrightness(.success(snapshot(brightness: 60)))
        XCTAssertEqual(f.model.brightnessSliderValue, 75)
        f.model.brightnessEditingChanged(false)
        XCTAssertEqual(f.engine.brightnessRequests.last, 75)
    }

    @MainActor func testInvalidatedCompletionCannotRestoreReadyOrPersist() async {
        let f = Fixture(snapshot: snapshot())
        f.model.setVolume(percent: 40)
        f.model.invalidateForDisplayChange()
        f.engine.finishVolume(.success(snapshot(percent: 40)))
        XCTAssertFalse(f.model.ready)
        XCTAssertFalse(f.model.scanning)
        XCTAssertEqual(f.engine.cancelCount, 1)
        XCTAssertNil(f.defaults.object(forKey: "volume.display-key"))
    }
}

private func snapshot(percent: Int = 10, muted: Bool? = nil, brightness: Int = 50,
                      supportsEmulatedMute: Bool = true) -> MonitorSnapshot {
    MonitorSnapshot(id: "display-id", key: "display-key", name: "Test monitor", vendor: "TST", lenovo: false,
                    percent: percent, muted: muted, muteIssue: nil, route: "Test",
                    brightnessPercent: brightness, brightnessIssue: nil, supportsEmulatedMute: supportsEmulatedMute)
}

@MainActor private final class Fixture {
    let engine = FakeEngine()
    let overlay = FakeOverlay()
    let defaults: UserDefaults
    let suite = "MonitorMixerTests.\(UUID().uuidString)"
    let model: AppModel
    init(snapshot: MonitorSnapshot) {
        defaults = UserDefaults(suiteName: suite)!
        model = AppModel(engine: engine, defaults: defaults, overlay: overlay)
        model.rescan()
        engine.finishScan([snapshot])
    }
    deinit { defaults.removePersistentDomain(forName: suite) }
}

private final class FakeEngine: VolumeEngineProtocol {
    struct Request { let percent: Int; let muted: Bool? }
    var requests: [Request] = []
    var brightnessRequests: [Int] = []
    var cancelCount = 0
    var refreshCount = 0
    var scanCompletion: (@MainActor ([MonitorSnapshot], [String]) -> Void)?
    var volumeCompletions: [@MainActor (Result<MonitorSnapshot, Error>) -> Void] = []
    var brightnessCompletions: [@MainActor (Result<MonitorSnapshot, Error>) -> Void] = []
    func cancelPending() { cancelCount += 1 }
    func scan(completion: @escaping @MainActor ([MonitorSnapshot], [String]) -> Void) { scanCompletion = completion }
    func refresh(id: String, completion: @escaping @MainActor (Result<MonitorSnapshot, Error>) -> Void) { refreshCount += 1 }
    func apply(id: String, percent: Int, muted: Bool?, completion: @escaping @MainActor (Result<MonitorSnapshot, Error>) -> Void) {
        requests.append(Request(percent: percent, muted: muted)); volumeCompletions.append(completion)
    }
    func applyBrightness(id: String, percent: Int, completion: @escaping @MainActor (Result<MonitorSnapshot, Error>) -> Void) {
        brightnessRequests.append(percent); brightnessCompletions.append(completion)
    }
    @MainActor func finishScan(_ displays: [MonitorSnapshot]) { scanCompletion?(displays, []) }
    @MainActor func finishVolume(_ result: Result<MonitorSnapshot, Error>) { volumeCompletions.removeFirst()(result) }
    @MainActor func finishBrightness(_ result: Result<MonitorSnapshot, Error>) { brightnessCompletions.removeFirst()(result) }
}

@MainActor private final class FakeOverlay: VolumePresenting {
    var lastMuted: Bool?
    var lastPercent: Int?
    func show(name: String, percent: Int, muted: Bool) {
        lastPercent = percent
        lastMuted = muted
    }
    func showError(_ text: String) {}
}
