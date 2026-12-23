import XCTest
import MonitorMixerCore
@testable import MonitorMixer

final class VolumeEngineTests: XCTestCase {
    @MainActor func testUnverifiedBrightnessMustBeWrittenAgainEvenWhenItMatchesCache() async throws {
        let bus = RegisterBus()
        let endpoint = try endpoint(bus)
        let engine = VolumeEngine(discover: { [endpoint] })
        let scanned = expectation(description: "scan")
        engine.scan { monitors, issues in
            XCTAssertEqual(monitors.count, 1); XCTAssertTrue(issues.isEmpty)
            scanned.fulfill()
        }
        await fulfillment(of: [scanned], timeout: 3)

        bus.failBrightnessReads = 3
        let failed = expectation(description: "write succeeded but verification failed")
        engine.applyBrightness(id: endpoint.id, percent: 80) { result in
            if case .success = result { XCTFail("Verification must fail") }
            failed.fulfill()
        }
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertEqual(bus.brightness, 80)

        let restored = expectation(description: "restore cached percentage")
        engine.applyBrightness(id: endpoint.id, percent: 50) { result in
            XCTAssertEqual(try? result.get().brightnessPercent, 50)
            restored.fulfill()
        }
        await fulfillment(of: [restored], timeout: 3)
        XCTAssertEqual(bus.brightness, 50)
        XCTAssertEqual(bus.brightnessWrites, [80, 50])
    }

    @MainActor func testQueuedScansCoalesceBeforeDiscovery() async {
        let queue = DispatchQueue(label: "test.scans")
        var discoveries = 0
        let engine = VolumeEngine(queue: queue, discover: { discoveries += 1; return [] })
        queue.suspend()
        for _ in 0..<5 {
            engine.scan { _, _ in XCTFail("Superseded scan delivered a result") }
        }
        let done = expectation(description: "latest scan")
        engine.scan { _, _ in done.fulfill() }
        queue.resume()
        await fulfillment(of: [done], timeout: 3)
        XCTAssertEqual(discoveries, 1)
    }

    @MainActor func testCancellationSkipsQueuedWrites() async throws {
        let queue = DispatchQueue(label: "test.cancel")
        let bus = RegisterBus()
        let endpoint = try endpoint(bus)
        let engine = VolumeEngine(queue: queue, discover: { [endpoint] })
        let scanned = expectation(description: "scan")
        engine.scan { _, _ in scanned.fulfill() }
        await fulfillment(of: [scanned], timeout: 3)
        let transfers = bus.transfers
        queue.suspend()
        engine.apply(id: endpoint.id, percent: 90, muted: nil) { _ in XCTFail("Cancelled volume delivered") }
        engine.applyBrightness(id: endpoint.id, percent: 90) { _ in XCTFail("Cancelled brightness delivered") }
        engine.cancelPending()
        let drained = expectation(description: "worker drained")
        queue.async { drained.fulfill() }
        queue.resume()
        await fulfillment(of: [drained], timeout: 3)
        XCTAssertEqual(bus.transfers, transfers)
    }

    @MainActor func testActiveScanStopsBeforeNextTransferAfterCancellation() async throws {
        let queue = DispatchQueue(label: "test.active-cancel")
        let bus = RegisterBus()
        let endpoint = try endpoint(bus)
        let engine = VolumeEngine(queue: queue, discover: { [endpoint] })
        bus.onWrite = { engine.cancelPending() }
        engine.scan { _, _ in XCTFail("Cancelled scan delivered") }
        let drained = expectation(description: "scan stopped")
        queue.async { drained.fulfill() }
        await fulfillment(of: [drained], timeout: 3)
        XCTAssertEqual(bus.transfers, 1)
        bus.onWrite = nil
    }

    @MainActor func testFramebufferBusesRemainDistinctDuringScan() async throws {
        let first = try endpoint(RegisterBus(), busIndex: 0)
        let second = try endpoint(RegisterBus(), busIndex: 1)
        XCTAssertNotEqual(first.id, second.id)
        let engine = VolumeEngine(discover: { [first, second] })
        let scanned = expectation(description: "both buses retained")
        engine.scan { monitors, issues in
            XCTAssertEqual(Set(monitors.map(\.id)), Set([first.id, second.id]))
            XCTAssertTrue(issues.isEmpty)
            scanned.fulfill()
        }
        await fulfillment(of: [scanned], timeout: 3)
    }

    private func endpoint(_ transport: RegisterBus, busIndex: UInt32? = nil) throws -> DisplayEndpoint {
        var bytes = [UInt8](repeating: 0, count: 128)
        bytes.replaceSubrange(0..<8, with: [0, 255, 255, 255, 255, 255, 255, 0])
        bytes[8] = 0x30; bytes[9] = 0xae
        bytes[127] = 0 &- bytes.prefix(127).reduce(0, &+)
        return DisplayEndpoint(edid: try EDID(data: Data(bytes)), transport: transport,
                               route: "Test", registryID: 42, bus: busIndex)
    }
}

/// Models a successful hardware write followed by independently failing reads.
private final class RegisterBus: DDCTransport {
    var brightness: UInt16 = 50
    var volume: UInt16 = 10
    var brightnessWrites: [UInt16] = []
    var failBrightnessReads = 0
    var transfers = 0
    var onWrite: (() -> Void)?
    private var code: UInt8 = 0
    func write(_ frame: [UInt8]) throws {
        transfers += 1
        code = frame[3]
        if frame[2] == 0x03 {
            let value = UInt16(frame[4]) << 8 | UInt16(frame[5])
            if code == 0x10 { brightness = value; brightnessWrites.append(value) }
            if code == 0x62 { volume = value }
        }
        onWrite?()
    }
    func read(count: Int) throws -> [UInt8] {
        transfers += 1
        if code == 0x10, failBrightnessReads > 0 {
            failBrightnessReads -= 1
            throw MixerError.transport("Injected read failure after successful write")
        }
        let value: UInt16 = code == 0x62 ? volume : code == 0x10 ? brightness : 2
        var reply: [UInt8] = [0x6e, 0x88, 0x02, 0, code, 0, 0, 100, UInt8(value >> 8), UInt8(value & 0xff)]
        reply.append(reply.reduce(0x50, ^))
        return reply
    }
}
