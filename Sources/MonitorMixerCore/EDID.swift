import Foundation
import CryptoKit

public struct EDID: Equatable {
    public let data: Data
    public let vendor: String
    public let product: UInt16
    public let serial: UInt32
    public let name: String
    public let key: String
    public var isLenovoL27h4A: Bool {
        let compact = name.uppercased().filter { $0.isLetter || $0.isNumber }
        return (vendor == "LEN" || vendor == "LNV") && compact.contains("L27H4A")
    }
    public init(data: Data) throws {
        let b = Array(data)
        guard b.count >= 128, Array(b.prefix(8)) == [0, 255, 255, 255, 255, 255, 255, 0],
              b.prefix(128).reduce(UInt8(0), &+) == 0 else {
            throw MixerError.invalid("Missing, truncated, or invalid EDID base block")
        }
        self.data = Data(b.prefix(128))
        let manufacturer = UInt16(b[8]) << 8 | UInt16(b[9])
        let letters = [10, 5, 0].map { UInt8((manufacturer >> $0) & 31) }
        guard letters.allSatisfy({ (1...26).contains($0) }) else { throw MixerError.invalid("Invalid EDID manufacturer") }
        vendor = String(bytes: letters.map { $0 + 64 }, encoding: .ascii)!
        product = UInt16(b[10]) | UInt16(b[11]) << 8
        serial = (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[12 + $1]) << (8 * $1) }
        var descriptor: String?
        for offset in stride(from: 54, through: 108, by: 18) {
            if b[offset] == 0 && b[offset + 1] == 0 && b[offset + 2] == 0 && b[offset + 3] == 0xfc {
                descriptor = String(bytes: b[(offset + 5)..<(offset + 18)], encoding: .ascii)?
                    .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            }
        }
        name = descriptor.flatMap { $0.isEmpty ? nil : $0 } ?? "\(vendor) \(String(format: "%04X", product))"
        key = SHA256.hash(data: self.data).map { String(format: "%02x", $0) }.joined()
    }
}
