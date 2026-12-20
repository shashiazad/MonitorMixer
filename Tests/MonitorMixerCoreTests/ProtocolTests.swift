import XCTest
@testable import MonitorMixerCore

final class ProtocolTests: XCTestCase {
    let reply: [UInt8] = [0x6e, 0x88, 0x02, 0x00, 0x62, 0x00, 0x00, 0x64, 0x00, 0x32, 0x80]
    func testIndependentWireVectors() {
        XCTAssertEqual(DDCFrame.get(0x62), [0x51, 0x82, 0x01, 0x62, 0xde])
        XCTAssertEqual(DDCFrame.set(0x62, value: 50), [0x51, 0x84, 0x03, 0x62, 0, 0x32, 0xe8])
        XCTAssertEqual(DDCFrame.set(0x8d, value: 1), [0x51, 0x84, 0x03, 0x8d, 0, 1, 0x34])
        XCTAssertEqual(DDCFrame.set(0x8d, value: 2), [0x51, 0x84, 0x03, 0x8d, 0, 2, 0x37])
    }
    func testReplyValidation() throws {
        XCTAssertEqual(try DDCFrame.parse(reply, expectedCode: 0x62), VCPValue(maximum: 100, current: 50))
        for index in reply.indices {
            var corrupt = reply; corrupt[index] ^= 1
            XCTAssertThrowsError(try DDCFrame.parse(corrupt, expectedCode: 0x62))
        }
        for count in 0..<reply.count { XCTAssertThrowsError(try DDCFrame.parse(Array(reply.prefix(count)), expectedCode: 0x62)) }
        XCTAssertThrowsError(try DDCFrame.parse(reply, expectedCode: 0x8d))
        XCTAssertThrowsError(try DDCFrame.parse([0x6e, 0x80, 0xbe], expectedCode: 0x62))
    }
    func testUnsupportedAndMomentaryRepliesRejected() {
        var unsupported = reply; unsupported[3] = 1; unsupported[10] ^= 1
        XCTAssertThrowsError(try DDCFrame.parse(unsupported, expectedCode: 0x62)) {
            XCTAssertEqual($0 as? MixerError, .unsupported(0x62))
        }
        var momentary = reply; momentary[5] = 1; momentary[10] ^= 1
        XCTAssertThrowsError(try DDCFrame.parse(momentary, expectedCode: 0x62))
    }
    func testWriteRetriesAndBackoff() throws {
        let bus = FakeBus(); bus.writeFailures = 2
        var sleeps: [Double] = []
        let client = DDCClient(transport: bus, pause: { sleeps.append($0) })
        try client.set(0x62, value: 50)
        XCTAssertEqual(bus.writes.count, 3)
        XCTAssertEqual(sleeps, [0.05, 0.1, 0.06])
    }
    func testFailureIsBoundedAndNeverWritesUnrelatedFeatures() {
        let bus = FakeBus(); bus.writeFailures = 9
        let client = DDCClient(transport: bus, pause: { _ in })
        XCTAssertThrowsError(try client.set(0x62, value: 50))
        XCTAssertEqual(bus.writes.count, 3)
        XCTAssertThrowsError(try client.set(0x12, value: 50))
        XCTAssertThrowsError(try client.set(0x8d, value: 0x0101))
        XCTAssertEqual(bus.writes.count, 3)
    }
    func testCorruptReadRetriedAndReadbackRequired() throws {
        let bus = FakeBus(); var corrupt = reply; corrupt[10] = 0
        bus.replies = [corrupt, reply]
        let client = DDCClient(transport: bus, pause: { _ in })
        XCTAssertEqual(try client.get(0x62).current, 50)
        XCTAssertEqual(bus.writes.count, 2)
        bus.replies = [reply]
        XCTAssertThrowsError(try client.setVerified(0x62, value: 60))
        bus.replies = [reply]
        XCTAssertEqual(try client.setVerified(0x62, value: 50).current, 50)
    }
    func testUnsupportedIsNotRetried() {
        let bus = FakeBus(); var bytes = reply; bytes[3] = 1; bytes[10] ^= 1; bus.replies = [bytes]
        XCTAssertThrowsError(try DDCClient(transport: bus, pause: { _ in }).get(0x62))
        XCTAssertEqual(bus.writes.count, 1)
    }
    func testMuteReadbackIgnoresScreenState() throws {
        let bus = FakeBus()
        var bytes: [UInt8] = [0x6e, 0x88, 0x02, 0, 0x8d, 0, 2, 2, 2, 1]
        bytes.append(bytes.reduce(0x50, ^)); bus.replies = [bytes]
        _ = try DDCClient(transport: bus, pause: { _ in }).setVerified(0x8d, value: 1)
    }
    func testVolumeClampingAndMonitorScale() throws {
        let scale = try VolumeScale(maximum: 80)
        XCTAssertEqual(scale.raw(percent: -8), 0)
        XCTAssertEqual(scale.raw(percent: 50), 40)
        XCTAssertEqual(scale.raw(percent: 110), 80)
        XCTAssertEqual(scale.percent(raw: 40), 50)
        XCTAssertThrowsError(try VolumeScale(maximum: 0))
        XCTAssertThrowsError(try VolumeScale(maximum: 255))
        let extended = try VolumeScale(maximum: 254)
        XCTAssertEqual(extended.raw(percent: 0), 1) // 0 is a special default value in MCCS 2.2a.
        XCTAssertEqual(extended.raw(percent: 100), 254)
        XCTAssertEqual(extended.percent(raw: 1), 0)
    }
}

private final class FakeBus: DDCTransport {
    var writes: [[UInt8]] = []
    var replies: [[UInt8]] = []
    var writeFailures = 0
    func write(_ frame: [UInt8]) throws {
        writes.append(frame)
        if writeFailures > 0 { writeFailures -= 1; throw MixerError.transport("Injected I²C failure") }
    }
    func read(count: Int) throws -> [UInt8] {
        guard !replies.isEmpty else { throw MixerError.transport("No reply") }
        return replies.removeFirst()
    }
}
