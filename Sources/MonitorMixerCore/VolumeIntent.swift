import Foundation

/// Requested volume state, kept separate from the last hardware confirmation.
/// Only keyboard adjustments quantize to the sixteen-step scale.
public struct VolumeIntent: Equatable {
    public static let steps = 16
    public private(set) var percent: Int
    public private(set) var hardwareMuted: Bool?
    public private(set) var emulatedMute: Bool
    public private(set) var restorePercent: Int

    public init(percent: Int, hardwareMuted: Bool?, emulatedMute: Bool = false, restorePercent: Int? = nil) {
        self.percent = Self.clamp(percent)
        self.hardwareMuted = hardwareMuted
        self.emulatedMute = emulatedMute
        self.restorePercent = Self.clamp(restorePercent ?? percent)
    }

    public static func percent(forLevel level: Int) -> Int {
        Int((Double(min(steps, max(0, level))) * 100 / Double(steps)).rounded())
    }
    public static func level(forPercent percent: Int) -> Int {
        Int((Double(clamp(percent)) * Double(steps) / 100).rounded())
    }
    private static func clamp(_ percent: Int) -> Int { min(100, max(0, percent)) }

    public mutating func setPercent(_ percent: Int) {
        self.percent = Self.clamp(percent)
        emulatedMute = false
        if self.percent > 0, hardwareMuted == true { hardwareMuted = false }
    }
    public mutating func step(by delta: Int) {
        let base = emulatedMute ? restorePercent : percent
        setPercent(Self.percent(forLevel: Self.level(forPercent: base) + delta))
    }
    public mutating func toggleMute(canEmulate: Bool) {
        if let muted = hardwareMuted {
            hardwareMuted = !muted
        } else if canEmulate {
            if emulatedMute {
                percent = restorePercent
            } else {
                restorePercent = percent
                percent = 0
            }
            emulatedMute.toggle()
        }
    }
}
