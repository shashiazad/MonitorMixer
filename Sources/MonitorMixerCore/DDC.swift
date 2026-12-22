import Foundation

public enum MixerError: Error, LocalizedError, Equatable {
    case invalid(String)
    case unsupported(UInt8)
    case transport(String)
    public var errorDescription: String? {
        switch self {
        case .invalid(let message), .transport(let message): return message
        case .unsupported(let code): return String(format: "Monitor does not support VCP 0x%02X", code)
        }
    }
}

public struct VCPValue: Equatable {
    public let maximum: UInt16
    public let current: UInt16
    public init(maximum: UInt16, current: UInt16) { self.maximum = maximum; self.current = current }
}

/// Wire bytes exclude the physical I²C address. DDC/CI 1.1 §§4.3–4.4.
public enum DDCFrame {
    public static func get(_ code: UInt8) -> [UInt8] { frame([0x01, code]) }
    public static func set(_ code: UInt8, value: UInt16) -> [UInt8] {
        frame([0x03, code, UInt8(value >> 8), UInt8(value & 0xff)])
    }
    private static func frame(_ payload: [UInt8]) -> [UInt8] {
        let bytes: [UInt8] = [0x51, 0x80 | UInt8(payload.count)] + payload
        return bytes + [bytes.reduce(0x6e, ^)]
    }
    public static func parse(_ bytes: [UInt8], expectedCode: UInt8) throws -> VCPValue {
        guard bytes.count >= 3, bytes[0] == 0x6e, bytes[1] & 0x80 != 0 else {
            throw MixerError.invalid("Invalid DDC reply header")
        }
        let count = Int(bytes[1] & 0x7f) + 3
        guard bytes.count >= count, bytes.prefix(count).reduce(UInt8(0x50), ^) == 0 else {
            throw MixerError.invalid("Truncated DDC reply or checksum mismatch")
        }
        guard count == 11, bytes[2] == 0x02, bytes[4] == expectedCode else {
            throw MixerError.invalid("Null, unexpected, or stale VCP reply")
        }
        guard bytes[3] == 0 else {
            if bytes[3] == 1 { throw MixerError.unsupported(expectedCode) }
            throw MixerError.invalid("Unknown DDC result code \(bytes[3])")
        }
        guard bytes[5] == 0 else { throw MixerError.invalid("Momentary VCP is not a volume control") }
        return VCPValue(maximum: UInt16(bytes[6]) << 8 | UInt16(bytes[7]),
                        current: UInt16(bytes[8]) << 8 | UInt16(bytes[9]))
    }
}

public protocol DDCTransport: AnyObject {
    func write(_ frame: [UInt8]) throws
    func read(count: Int) throws -> [UInt8]
}

/// Use on one serial worker. No I²C work belongs inside the event-tap callback.
public final class DDCClient {
    private let transport: DDCTransport
    private let pause: (TimeInterval) -> Void
    private let log: (String) -> Void
    private let checkCancellation: () throws -> Void
    public init(transport: DDCTransport, pause: @escaping (TimeInterval) -> Void = Thread.sleep,
                log: @escaping (String) -> Void = { _ in },
                checkCancellation: @escaping () throws -> Void = {}) {
        self.transport = transport; self.pause = pause; self.log = log
        self.checkCancellation = checkCancellation
    }
    private func retry<T>(_ operation: () throws -> T) throws -> T {
        for attempt in 1...3 {
            do { try checkCancellation(); return try operation() }
            catch {
                if error is CancellationError { throw error }
                log("DDC attempt \(attempt)/3 failed: \(error.localizedDescription)")
                if case MixerError.unsupported = error { throw error }
                if attempt == 3 { throw error }
                pause(0.05 * Double(attempt))
            }
        }
        throw MixerError.transport("DDC retries exhausted")
    }
    private func send(_ frame: [UInt8]) throws {
        log("TX " + frame.map { String(format: "%02X", $0) }.joined(separator: " "))
        do { try transport.write(frame); log("I²C write succeeded") }
        catch { log("I²C write failed: \(error.localizedDescription)"); throw error }
    }
    public func get(_ code: UInt8) throws -> VCPValue {
        try retry {
            try send(DDCFrame.get(code))
            pause(0.05)
            try checkCancellation()
            let bytes = try transport.read(count: 11)
            log("RX " + bytes.map { String(format: "%02X", $0) }.joined(separator: " "))
            // Also space a retry or a subsequent request after malformed replies.
            defer { pause(0.05) }
            return try DDCFrame.parse(bytes, expectedCode: code)
        }
    }
    public func set(_ code: UInt8, value: UInt16) throws {
        guard code == 0x62 || code == 0x8d || code == 0x10 else { throw MixerError.invalid("Only volume, mute and brightness writes are allowed") }
        if code == 0x8d && value != 1 && value != 2 {
            throw MixerError.invalid("Mute writes must leave the screen-blank byte zero")
        }
        try retry { try send(DDCFrame.set(code, value: value)) }
        pause(0.06)
    }
    /// Set commands have no DDC acknowledgment. Confirm the resulting value by reading it.
    @discardableResult public func setVerified(_ code: UInt8, value: UInt16) throws -> VCPValue {
        try set(code, value: value)
        let actual = try get(code)
        let matches = code == 0x8d ? actual.current & 0xff == value : actual.current == value
        guard matches else { throw MixerError.transport("Monitor readback \(actual.current) differs from requested \(value)") }
        return actual
    }
}

public struct VolumeScale: Equatable {
    public let maximum: UInt16
    public var minimum: UInt16 { maximum == 254 ? 1 : 0 }
    /// The extended range's minimum is gain, not a promise of silence.
    public var supportsEmulatedMute: Bool { minimum == 0 }
    public init(maximum: UInt16) throws {
        // 0xff is a special mute value in newer MCCS. Never send it as a volume level.
        guard maximum > 0, maximum <= 254 else { throw MixerError.invalid("Unusable volume maximum \(maximum)") }
        self.maximum = maximum
    }
    public func raw(percent: Int) -> UInt16 {
        minimum + UInt16((Double(min(100, max(0, percent))) * Double(maximum - minimum) / 100).rounded())
    }
    public func percent(raw: UInt16) -> Int {
        min(100, max(0, Int((Double(Int(raw) - Int(minimum)) * 100 / Double(maximum - minimum)).rounded())))
    }
}

/// Brightness (VCP 0x10) shares the percent mapping, but its minimum is 0:
/// unlike volume at maximum 254, brightness has no special minimum value.
public struct BrightnessScale: Equatable {
    public let maximum: UInt16
    public init(maximum: UInt16) throws {
        guard maximum > 0, maximum <= 254 else { throw MixerError.invalid("Unusable brightness maximum \(maximum)") }
        self.maximum = maximum
    }
    public func raw(percent: Int) -> UInt16 {
        UInt16((Double(min(100, max(0, percent))) * Double(maximum) / 100).rounded())
    }
    public func percent(raw: UInt16) -> Int {
        min(100, max(0, Int((Double(raw) * 100 / Double(maximum)).rounded())))
    }
}
