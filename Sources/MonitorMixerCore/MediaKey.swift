import Foundation

public enum VolumeKey: Int, CaseIterable { case up = 0, down = 1, mute = 7 }
public struct MediaKey: Equatable {
    public let key: VolumeKey
    public let isDown: Bool
    public let isRepeat: Bool
    public init?(subtype: Int, data1: Int) {
        guard subtype == 8, let key = VolumeKey(rawValue: (data1 >> 16) & 0xffff) else { return nil }
        let state = (data1 >> 8) & 0xff
        guard state == 0x0a || state == 0x0b else { return nil }
        self.key = key; isDown = state == 0x0a; isRepeat = data1 & 1 != 0
    }
    public var shouldAct: Bool { isDown && (key != .mute || !isRepeat) }
}
