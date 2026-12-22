import Foundation
import CoreGraphics
import IOKit
import PrivateDDC
import MonitorMixerCore

final class HardwareTransport: DDCTransport {
    let connection: MMConnectionRef
    init(_ connection: MMConnectionRef) { self.connection = connection }
    deinit { MMDestroy(connection) }
    func write(_ frame: [UInt8]) throws {
        let result = frame.withUnsafeBufferPointer { MMWrite(connection, $0.baseAddress, UInt32($0.count)) }
        guard result == KERN_SUCCESS else { throw failure(result) }
    }
    func read(count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let result = bytes.withUnsafeMutableBufferPointer { MMRead(connection, $0.baseAddress, UInt32($0.count)) }
        guard result == KERN_SUCCESS else { throw failure(result) }
        return bytes
    }
    private func failure(_ result: IOReturn) -> MixerError {
        .transport(String(format: "I²C error 0x%08X: %@", result, String(cString: mach_error_string(result))))
    }
}

struct DisplayEndpoint {
    let edid: EDID
    let transport: DDCTransport
    let route: String
    let registryID: UInt64
    var bus: UInt32? = nil
    var id: String {
        let base = "\(edid.key):\(registryID)"
        return bus.map { "\(base):bus\($0)" } ?? base
    }
}

enum DisplayDiscovery {
    private static func property(_ service: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    private static func entries(_ match: CFDictionary) -> [io_service_t] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [io_service_t] = []
        while true { let next = IOIteratorNext(iterator); if next == 0 { break }; result.append(next) }
        return result // caller releases every entry
    }
    static func scan(log: (String) -> Void) -> [DisplayEndpoint] {
        var endpoints: [DisplayEndpoint] = []
        var seen: Set<UInt64> = []
        let matches: [CFDictionary] = [IOServiceMatching("DCPAVServiceProxy"),
            ["IOPropertyMatch": ["IOAVServiceUserInterfaceSupported": true]] as CFDictionary]
        for match in matches {
            for service in entries(match) {
                defer { IOObjectRelease(service) }
                var registryID: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(service, &registryID)
                guard seen.insert(registryID).inserted else { continue }
                guard let location = property(service, "Location") as? String, location == "External" else { continue }
                guard let connection = MMCreateAV(service) else { log("Cannot open external IOAV service \(registryID)"); continue }
                let transport = HardwareTransport(connection)
                guard let data = MMCopyEDID(connection) as Data? else {
                    log("IOAV service \(registryID) has no EDID (possibly disconnected)"); continue
                }
                do {
                    let edid = try EDID(data: data)
                    endpoints.append(DisplayEndpoint(edid: edid, transport: transport, route: "IOAVService", registryID: registryID))
                } catch { log(error.localizedDescription) }
            }
        }
        #if arch(x86_64)
        // Intel GPUs often expose IOFramebuffer I²C rather than IOAVService.
        for framebuffer in entries(IOServiceMatching("IOFramebuffer")) {
            defer { IOObjectRelease(framebuffer) }
            guard let info = IODisplayCreateInfoDictionary(framebuffer, 0)?.takeRetainedValue() as? [String: Any],
                  (info["built-in"] as? Bool) != true,
                  let data = info["IODisplayEDID"] as? Data,
                  let edid = try? EDID(data: data), edid.vendor != "APP",
                  !endpoints.contains(where: { $0.edid.key == edid.key }) else { continue }
            var registryID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(framebuffer, &registryID)
            for bus in 0..<MMFramebufferBusCount(framebuffer) {
                if let connection = MMCreateFramebuffer(framebuffer, bus) {
                    endpoints.append(DisplayEndpoint(edid: edid, transport: HardwareTransport(connection),
                                                     route: "IOFramebuffer bus \(bus)", registryID: registryID, bus: bus))
                }
            }
        }
        #endif
        // IOAVServiceCreate chooses an external service, but is unsafe for multi-display
        // targeting. Only use this OS fallback when exactly one external CG display exists.
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &displays, &count)
        let external = displays.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }
        if endpoints.isEmpty, external.count == 1, let connection = MMCreateDefaultAV() {
            let transport = HardwareTransport(connection)
            if let data = MMCopyEDID(connection) as Data?, let edid = try? EDID(data: data),
               CGDisplayVendorNumber(external[0]) == vendorNumber(edid),
               CGDisplayModelNumber(external[0]) == UInt32(edid.product) {
                endpoints.append(DisplayEndpoint(edid: edid, transport: transport, route: "IOAVService default (single external)", registryID: 0))
            }
        }
        return endpoints.sorted { $0.id < $1.id }
    }
    private static func vendorNumber(_ edid: EDID) -> UInt32 {
        let bytes = Array(edid.data); return UInt32(bytes[8]) << 8 | UInt32(bytes[9])
    }
}
