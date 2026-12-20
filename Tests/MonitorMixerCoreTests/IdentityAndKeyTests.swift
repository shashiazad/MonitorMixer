import XCTest
@testable import MonitorMixerCore

final class IdentityAndKeyTests: XCTestCase {
    func testMediaKeyDownUpRepeatAndMuteDebounce() throws {
        for key in VolumeKey.allCases {
            let down = try XCTUnwrap(MediaKey(subtype: 8, data1: key.rawValue << 16 | 0x0a00))
            XCTAssertEqual(down.key, key); XCTAssertTrue(down.shouldAct)
            let up = try XCTUnwrap(MediaKey(subtype: 8, data1: key.rawValue << 16 | 0x0b00))
            XCTAssertFalse(up.shouldAct)
            let repeating = try XCTUnwrap(MediaKey(subtype: 8, data1: key.rawValue << 16 | 0x0a01))
            XCTAssertTrue(repeating.isRepeat)
            XCTAssertEqual(repeating.shouldAct, key != .mute)
        }
        XCTAssertNil(MediaKey(subtype: 0, data1: 0x0a00))
        XCTAssertNil(MediaKey(subtype: 8, data1: 16 << 16 | 0x0a00))
        XCTAssertNil(MediaKey(subtype: 8, data1: 0x0c00))
    }
    func testLenovoIdentityAndPersistenceKey() throws {
        let fixture = syntheticEDID(name: "L27h-4A")
        let edid = try EDID(data: fixture)
        XCTAssertEqual(edid.vendor, "LEN")
        XCTAssertEqual(edid.name, "L27h-4A")
        XCTAssertTrue(edid.isLenovoL27h4A)
        XCTAssertEqual(edid.key, try EDID(data: fixture).key)
        XCTAssertEqual(edid.key.count, 64)
        XCTAssertNotEqual(edid.key, try EDID(data: syntheticEDID(name: "L27h-4A", serial: 2)).key)
        XCTAssertFalse(try EDID(data: syntheticEDID(name: "Other screen")).isLenovoL27h4A)
    }
    func testRejectsCorruptOrTruncatedEDID() {
        var fixture = syntheticEDID(name: "L27h-4A")
        fixture[30] ^= 1
        XCTAssertThrowsError(try EDID(data: fixture))
        XCTAssertThrowsError(try EDID(data: Data(fixture.prefix(80))))
        XCTAssertThrowsError(try EDID(data: Data(repeating: 0, count: 128)))
    }
    /// Synthetic protocol fixture, not a captured Lenovo EDID or proof of hardware support.
    private func syntheticEDID(name: String, serial: UInt8 = 1) -> Data {
        var bytes = [UInt8](repeating: 0, count: 128)
        bytes.replaceSubrange(0..<8, with: [0, 255, 255, 255, 255, 255, 255, 0])
        bytes[8] = 0x30; bytes[9] = 0xae // EISA LEN
        bytes[10] = 0x34; bytes[11] = 0x12; bytes[12] = serial
        bytes[18] = 1; bytes[19] = 4
        bytes[57] = 0xfc
        let text = Array((name + "\n").utf8.prefix(13))
        bytes.replaceSubrange(59..<(59 + text.count), with: text)
        bytes[127] = 0 &- bytes.prefix(127).reduce(0, &+)
        return Data(bytes)
    }
}
