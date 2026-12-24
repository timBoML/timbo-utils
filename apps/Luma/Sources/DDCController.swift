import Foundation
import CoreGraphics
import IOKit

/// Hardware DDC/CI brightness controller for external monitors on Apple Silicon
/// via IOKit's IOAVService (DCPAVServiceProxy).
final class DDCController: @unchecked Sendable {
    static let shared = DDCController()

    struct MonitorReading: Sendable {
        let current: UInt16
        let max: UInt16
        var normalized: Float {
            guard max > 0 else { return 1.0 }
            return Swift.min(Swift.max(Float(current) / Float(max), 0), 1)
        }
    }

    private struct EDIDIdentity {
        let vendor: UInt32
        let product: UInt32
        let serial: UInt32
    }

    private struct ServiceEntry {
        let service: AnyObject
        let edid: EDIDIdentity?
    }

    private typealias IOAVServiceCreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<AnyObject>?
    private typealias IOAVServiceCopyEDIDFn = @convention(c) (AnyObject, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
    private typealias IOAVServiceWriteI2CFn = @convention(c) (AnyObject, UInt32, UInt32, UnsafeMutablePointer<UInt8>, UInt32) -> IOReturn
    private typealias IOAVServiceReadI2CFn = @convention(c) (AnyObject, UInt32, UInt32, UnsafeMutablePointer<UInt8>, UInt32) -> IOReturn

    private let avCreate: IOAVServiceCreateWithServiceFn?
    private let avCopyEDID: IOAVServiceCopyEDIDFn?
    private let avWrite: IOAVServiceWriteI2CFn?
    private let avRead: IOAVServiceReadI2CFn?

    private let ddcQueue = DispatchQueue(label: "com.luma.ddc.io", qos: .userInitiated)
    private let stateLock = NSLock()

    // Protected by ddcQueue
    private var matchedServices: [CGDirectDisplayID: AnyObject] = [:]
    private var maxValues: [CGDirectDisplayID: UInt16] = [:]

    // Coalescing state protected by stateLock
    private var pendingWrites: [CGDirectDisplayID: Float] = [:]
    private var activeDrains: Set<CGDirectDisplayID> = []

    private let ddcChipAddress: UInt32 = 0x37
    private let ddcDataAddress: UInt32 = 0x51
    private let vcpLuminance: UInt8 = 0x10

    private init() {
        let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
        self.avCreate = handle.flatMap { dlsym($0, "IOAVServiceCreateWithService") }
            .map { unsafeBitCast($0, to: IOAVServiceCreateWithServiceFn.self) }
        self.avCopyEDID = handle.flatMap { dlsym($0, "IOAVServiceCopyEDID") }
            .map { unsafeBitCast($0, to: IOAVServiceCopyEDIDFn.self) }
        self.avWrite = handle.flatMap { dlsym($0, "IOAVServiceWriteI2C") }
            .map { unsafeBitCast($0, to: IOAVServiceWriteI2CFn.self) }
        self.avRead = handle.flatMap { dlsym($0, "IOAVServiceReadI2C") }
            .map { unsafeBitCast($0, to: IOAVServiceReadI2CFn.self) }
    }

    var isSupported: Bool {
        avCreate != nil && avWrite != nil && avRead != nil
    }

    /// Re-discovers external IOAVService instances and maps them to external CGDirectDisplayIDs.
    /// Returns a map of displayID -> current brightness reading for every display that answers DDC/CI.
    func discoverAndRead(externalDisplayIDs: [CGDirectDisplayID]) async -> [CGDirectDisplayID: MonitorReading] {
        await withCheckedContinuation { continuation in
            ddcQueue.async {
                self.matchedServices.removeAll()
                var readings: [CGDirectDisplayID: MonitorReading] = [:]

                guard self.isSupported, !externalDisplayIDs.isEmpty else {
                    continuation.resume(returning: readings)
                    return
                }

                let entries = self.enumerateExternalAVServices()
                var usedIndices = Set<Int>()

                // Pass 1: exact EDID match (vendor + product + serial)
                for displayID in externalDisplayIDs {
                    let vendor = CGDisplayVendorNumber(displayID)
                    let model = CGDisplayModelNumber(displayID)
                    let serial = CGDisplaySerialNumber(displayID)
                    if let idx = entries.indices.first(where: { i in
                        guard !usedIndices.contains(i), let edid = entries[i].edid else { return false }
                        return edid.vendor == vendor && edid.product == model && edid.serial == serial
                    }) {
                        self.matchedServices[displayID] = entries[idx].service
                        usedIndices.insert(idx)
                    }
                }

                // Pass 2: vendor + product match (when serial is 0 or unavailable)
                for displayID in externalDisplayIDs where self.matchedServices[displayID] == nil {
                    let vendor = CGDisplayVendorNumber(displayID)
                    let model = CGDisplayModelNumber(displayID)
                    if let idx = entries.indices.first(where: { i in
                        guard !usedIndices.contains(i), let edid = entries[i].edid else { return false }
                        return edid.vendor == vendor && edid.product == model
                    }) {
                        self.matchedServices[displayID] = entries[idx].service
                        usedIndices.insert(idx)
                    }
                }

                // Pass 3: positional fallback if remaining counts match
                let unmatchedDisplays = externalDisplayIDs.filter { self.matchedServices[$0] == nil }
                let remainingEntries = entries.indices.filter { !usedIndices.contains($0) }
                if unmatchedDisplays.count == remainingEntries.count {
                    for (displayID, idx) in zip(unmatchedDisplays, remainingEntries) {
                        self.matchedServices[displayID] = entries[idx].service
                    }
                }

                // Probe DDC VCP 0x10 on each matched display
                for displayID in externalDisplayIDs {
                    guard let service = self.matchedServices[displayID] else { continue }
                    if let reading = self.readLuminanceSync(service: service) {
                        self.maxValues[displayID] = reading.max
                        readings[displayID] = reading
                    } else {
                        self.matchedServices.removeValue(forKey: displayID)
                    }
                }

                continuation.resume(returning: readings)
            }
        }
    }

    /// Reads the current hardware luminance for a previously discovered external display.
    func readBrightness(displayID: CGDirectDisplayID) async -> MonitorReading? {
        await withCheckedContinuation { continuation in
            ddcQueue.async {
                guard let service = self.matchedServices[displayID] else {
                    continuation.resume(returning: nil)
                    return
                }
                let reading = self.readLuminanceSync(service: service)
                if let reading {
                    self.maxValues[displayID] = reading.max
                }
                continuation.resume(returning: reading)
            }
        }
    }

    /// Coalesced async hardware brightness write (0.0...1.0). Safe to call continuously while dragging a slider.
    func setBrightness(displayID: CGDirectDisplayID, normalizedValue: Float) {
        let clamped = min(max(normalizedValue, 0), 1)
        var shouldStartDrain = false

        stateLock.lock()
        pendingWrites[displayID] = clamped
        if !activeDrains.contains(displayID) {
            activeDrains.insert(displayID)
            shouldStartDrain = true
        }
        stateLock.unlock()

        if shouldStartDrain {
            scheduleDrain(for: displayID)
        }
    }

    private func scheduleDrain(for displayID: CGDirectDisplayID) {
        ddcQueue.async { [weak self] in
            guard let self else { return }

            while true {
                self.stateLock.lock()
                let nextValue = self.pendingWrites.removeValue(forKey: displayID)
                if nextValue == nil {
                    self.activeDrains.remove(displayID)
                    self.stateLock.unlock()
                    return
                }
                self.stateLock.unlock()

                guard let target = nextValue, let service = self.matchedServices[displayID] else {
                    continue
                }

                let maxVal = self.maxValues[displayID] ?? 100
                let rawValue = UInt16((target * Float(maxVal)).rounded())
                self.writeLuminanceSync(service: service, value: rawValue)

                // Space out DDC writes slightly so monitors process every command cleanly
                usleep(45_000)
            }
        }
    }

    // MARK: - Low-level IOKit & DDC/CI

    private func enumerateExternalAVServices() -> [ServiceEntry] {
        guard let avCreate else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var results: [ServiceEntry] = []
        var ioService = IOIteratorNext(iterator)
        while ioService != 0 {
            defer {
                IOObjectRelease(ioService)
                ioService = IOIteratorNext(iterator)
            }

            var propsRef: Unmanaged<CFMutableDictionary>?
            IORegistryEntryCreateCFProperties(ioService, &propsRef, kCFAllocatorDefault, 0)
            let props = propsRef?.takeRetainedValue() as? [String: Any]
            let location = props?["Location"] as? String

            guard location == "External",
                  let avService = avCreate(kCFAllocatorDefault, ioService)?.takeRetainedValue() else {
                continue
            }

            let edid = readEDIDIdentity(service: avService)
            results.append(ServiceEntry(service: avService, edid: edid))
        }

        return results
    }

    private func readEDIDIdentity(service: AnyObject) -> EDIDIdentity? {
        if let avCopyEDID {
            var dataRef: Unmanaged<CFData>?
            if avCopyEDID(service, &dataRef) == KERN_SUCCESS,
               let data = dataRef?.takeRetainedValue() as Data?,
               let parsed = parseEDID(data) {
                return parsed
            }
        }

        if let avRead {
            var buffer = [UInt8](repeating: 0, count: 128)
            if avRead(service, 0x50, 0x00, &buffer, UInt32(buffer.count)) == KERN_SUCCESS,
               let parsed = parseEDID(Data(buffer)) {
                return parsed
            }
        }

        return nil
    }

    private func parseEDID(_ data: Data) -> EDIDIdentity? {
        guard data.count >= 16 else { return nil }
        // Standard EDID header: 00 FF FF FF FF FF FF 00
        let expectedHeader: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
        if Array(data[0..<8]) != expectedHeader {
            return nil
        }
        let vendor = (UInt32(data[8]) << 8) | UInt32(data[9])
        let product = UInt32(data[10]) | (UInt32(data[11]) << 8)
        let serial = UInt32(data[12])
            | (UInt32(data[13]) << 8)
            | (UInt32(data[14]) << 16)
            | (UInt32(data[15]) << 24)
        return EDIDIdentity(vendor: vendor, product: product, serial: serial)
    }

    private func readLuminanceSync(service: AnyObject) -> MonitorReading? {
        guard let avWrite, let avRead else { return nil }

        // DDC/CI Get VCP Feature (0x01) for VCP 0x10 (Luminance)
        var send: [UInt8] = [0x82, 0x01, vcpLuminance, 0]
        send[3] = checksum(chipWriteAddr: 0x6E, dataAddr: UInt8(ddcDataAddress), payload: send[0..<3])

        for attempt in 0..<3 {
            if attempt > 0 {
                usleep(50_000)
            }
            let writeStatus = avWrite(service, ddcChipAddress, ddcDataAddress, &send, UInt32(send.count))
            guard writeStatus == KERN_SUCCESS else { continue }

            usleep(45_000)

            var recv = [UInt8](repeating: 0, count: 12)
            let readStatus = avRead(service, ddcChipAddress, ddcDataAddress, &recv, UInt32(recv.count))
            guard readStatus == KERN_SUCCESS else { continue }

            // Expected reply: [0x6e, 0x88, 0x02 (VCP reply), 0x00 (no error), 0x10 (VCP), type, maxH, maxL, curH, curL, chk]
            guard recv[2] == 0x02, recv[3] == 0x00, recv[4] == vcpLuminance else { continue }

            var expectedChk: UInt8 = 0x50
            for i in 0..<10 {
                expectedChk ^= recv[i]
            }
            guard expectedChk == recv[10] else { continue }

            let maxVal = (UInt16(recv[6]) << 8) | UInt16(recv[7])
            let curVal = (UInt16(recv[8]) << 8) | UInt16(recv[9])
            guard maxVal > 0 else { continue }

            return MonitorReading(current: min(curVal, maxVal), max: maxVal)
        }

        return nil
    }

    private func writeLuminanceSync(service: AnyObject, value: UInt16) {
        guard let avWrite else { return }

        let high = UInt8((value >> 8) & 0xFF)
        let low = UInt8(value & 0xFF)
        var send: [UInt8] = [0x84, 0x03, vcpLuminance, high, low, 0]
        send[5] = checksum(chipWriteAddr: 0x6E, dataAddr: UInt8(ddcDataAddress), payload: send[0..<5])

        // Apple Silicon IOAVService writes occasionally drop a single frame; sending twice with a tiny delay is standard practice
        for attempt in 0..<2 {
            var packet = send
            let res = avWrite(service, ddcChipAddress, ddcDataAddress, &packet, UInt32(packet.count))
            if res == KERN_SUCCESS && attempt == 0 {
                usleep(10_000)
            } else if res != KERN_SUCCESS {
                usleep(20_000)
            }
        }
    }

    private func checksum(chipWriteAddr: UInt8, dataAddr: UInt8, payload: ArraySlice<UInt8>) -> UInt8 {
        var result = chipWriteAddr ^ dataAddr
        for byte in payload {
            result ^= byte
        }
        return result
    }
}
