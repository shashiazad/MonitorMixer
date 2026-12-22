import XCTest
@testable import MonitorMixerCore

final class VolumeIntentTests: XCTestCase {
    func testHardwareMutePreservesExactSliderPercentage() {
        var intent = VolumeIntent(percent: 10, hardwareMuted: false)
        intent.toggleMute(canEmulate: false)
        XCTAssertEqual(intent.percent, 10)
        XCTAssertEqual(intent.hardwareMuted, true)
        intent.toggleMute(canEmulate: false)
        XCTAssertEqual(intent.percent, 10)
        XCTAssertEqual(intent.hardwareMuted, false)
    }

    func testEmulatedMuteRestoresExactPercentage() {
        var intent = VolumeIntent(percent: 10, hardwareMuted: nil)
        intent.toggleMute(canEmulate: true)
        XCTAssertEqual(intent.percent, 0)
        XCTAssertEqual(intent.restorePercent, 10)
        XCTAssertTrue(intent.emulatedMute)
        intent.toggleMute(canEmulate: true)
        XCTAssertEqual(intent.percent, 10)
        XCTAssertFalse(intent.emulatedMute)
    }

    func testExtendedRangeDoesNotPretendToMute() throws {
        let scale = try VolumeScale(maximum: 254)
        XCTAssertFalse(scale.supportsEmulatedMute)
        XCTAssertEqual(scale.raw(percent: 0), 1)
        var intent = VolumeIntent(percent: 10, hardwareMuted: nil)
        let original = intent
        intent.toggleMute(canEmulate: scale.supportsEmulatedMute)
        XCTAssertEqual(intent, original)
        XCTAssertTrue(try VolumeScale(maximum: 100).supportsEmulatedMute)
    }

    func testKeyboardStepsAndSliderUnmute() {
        var intent = VolumeIntent(percent: 10, hardwareMuted: nil)
        intent.toggleMute(canEmulate: true)
        intent.step(by: 1)
        XCTAssertEqual(intent.percent, 19)
        XCTAssertFalse(intent.emulatedMute)
        intent.setPercent(27)
        XCTAssertEqual(intent.percent, 27)
        var native = VolumeIntent(percent: 10, hardwareMuted: true)
        native.step(by: 1)
        XCTAssertEqual(native.hardwareMuted, false)
    }

    func testCancellationStopsBeforeTransfersAndIsNotRetried() {
        let bus = NoTransferBus()
        var sleeps = 0
        let client = DDCClient(transport: bus, pause: { _ in sleeps += 1 }, checkCancellation: { throw CancellationError() })
        XCTAssertThrowsError(try client.get(0x62)) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertThrowsError(try client.setVerified(0x62, value: 50)) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(bus.transfers, 0)
        XCTAssertEqual(sleeps, 0)
    }
}

private final class NoTransferBus: DDCTransport {
    var transfers = 0
    func write(_ frame: [UInt8]) throws { transfers += 1 }
    func read(count: Int) throws -> [UInt8] { transfers += 1; return [] }
}
