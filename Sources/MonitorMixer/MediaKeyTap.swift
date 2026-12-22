import AppKit
import MonitorMixerCore

final class MediaKeyTap {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var ownedPresses: [VolumeKey: Bool] = [:]
    var shouldConsume: @MainActor (VolumeKey) -> Bool = { _ in false }
    var onKey: @MainActor (MediaKey, Bool) -> Void = { _, _ in }
    var onRecovery: @MainActor () -> Void = {}
    var isRunning: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func start(listenOnly: Bool = false) throws {
        stop()
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            // The source is installed exclusively on the main run loop below.
            return MainActor.assumeIsolated {
                Unmanaged<MediaKeyTap>.fromOpaque(context).takeUnretainedValue().receive(type, event)
            }
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: listenOnly ? .listenOnly : .defaultTap,
                                           eventsOfInterest: CGEventMask(NSEvent.EventTypeMask.systemDefined.rawValue),
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            throw MixerError.invalid("Cannot create the media-key tap. Turn on MonitorMixer under System Settings → Privacy & Security → Accessibility, then quit and reopen MonitorMixer.")
        }
        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }
    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil; tap = nil; ownedPresses.removeAll()
    }
    @MainActor private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            DebugLog.shared.write("Tap auto-disabled (\(type.rawValue)); re-enabled", always: true)
            onRecovery()
            return Unmanaged.passUnretained(event)
        }
        guard let ns = NSEvent(cgEvent: event), ns.type == .systemDefined,
              let key = MediaKey(subtype: Int(ns.subtype.rawValue), data1: ns.data1) else { return Unmanaged.passUnretained(event) }
        // Keep down/up routing paired even if the monitor disconnects while a key is held.
        if key.isDown && !key.isRepeat { ownedPresses[key.key] = shouldConsume(key.key) }
        let consume = ownedPresses[key.key] ?? false
        DebugLog.shared.write("KEY \(key.key) \(key.isDown ? "down" : "up") repeat=\(key.isRepeat) consumed=\(consume)")
        onKey(key, consume)
        if !key.isDown { ownedPresses[key.key] = nil }
        return consume ? nil : Unmanaged.passUnretained(event)
    }
    @MainActor func simulateRecovery() {
        guard let tap, let event = CGEvent(source: nil) else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        _ = receive(.tapDisabledByTimeout, event)
    }
    deinit { stop() }
}
