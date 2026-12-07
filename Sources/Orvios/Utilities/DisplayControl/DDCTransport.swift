import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.graphics
import OrviosCore
#if arch(x86_64)
import IOKit.i2c
#endif

/// Low-level DDC/CI hardware transport supporting both Apple Silicon (`IOAVService` via runtime
/// `dlsym` lookup) and Intel Macs (`IOFramebuffer` + `IOI2CInterface`), running all I2C I/O
/// on a dedicated serial background queue so UI interactions never stall.
public final class DDCTransport: @unchecked Sendable {
    private typealias IOAVServiceCreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> UnsafeMutableRawPointer?
    private typealias IOAVServiceWriteI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias IOAVServiceReadI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private struct AVServiceSymbols {
        let createWithService: IOAVServiceCreateWithServiceFn
        let writeI2C: IOAVServiceWriteI2CFn
        let readI2C: IOAVServiceReadI2CFn
    }

    private struct AppleSiliconEndpoint {
        let displayID: CGDirectDisplayID
        /// Retained CFTypeRef for the underlying `IOAVService`.
        let serviceObject: AnyObject
    }

    private let queue = DispatchQueue(label: "com.orvios.ddc.transport", qos: .userInitiated)
    private let avSymbols: AVServiceSymbols?
    private var appleSiliconEndpoints: [CGDirectDisplayID: AppleSiliconEndpoint] = [:]

    public init() {
        self.avSymbols = Self.loadAVServiceSymbols()
    }

    /// Rebuilds the mapping between external `CGDirectDisplayID`s and underlying hardware I2C services,
    /// then probes DDC/CI capability for each display.
    public func probeDisplays(
        _ displays: [(id: CGDirectDisplayID, vendor: UInt32, model: UInt32, serial: UInt32)],
        completion: @escaping @Sendable ([CGDirectDisplayID: DDCDisplayProbeResult]) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            self.rebuildAppleSiliconEndpoints(for: displays)

            var results: [CGDirectDisplayID: DDCDisplayProbeResult] = [:]
            for display in displays {
                let brightnessReply = self.readVCPBlocking(displayID: display.id, vcpCode: .brightness)
                let contrastReply = brightnessReply != nil
                    ? self.readVCPBlocking(displayID: display.id, vcpCode: .contrast)
                    : nil
                let volumeReply = brightnessReply != nil
                    ? self.readVCPBlocking(displayID: display.id, vcpCode: .audioVolume)
                    : nil

                results[display.id] = DDCDisplayProbeResult(
                    supportsDDC: brightnessReply != nil,
                    brightness: brightnessReply,
                    contrast: contrastReply,
                    volume: volumeReply
                )
            }
            completion(results)
        }
    }

    /// Asynchronously writes a DDC/CI VCP value on the serial I2C queue.
    public func writeVCP(
        displayID: CGDirectDisplayID,
        vcpCode: DDCVCPCode,
        value: UInt16,
        completion: (@Sendable (Bool) -> Void)? = nil
    ) {
        queue.async { [weak self] in
            let ok = self?.writeVCPBlocking(displayID: displayID, vcpCode: vcpCode, value: value) ?? false
            completion?(ok)
        }
    }

    /// Clears cached hardware handles (e.g. on stop).
    public func reset() {
        queue.async { [weak self] in
            self?.appleSiliconEndpoints.removeAll()
        }
    }

    // MARK: - Blocking I2C Operations (serial queue only)

    private func writeVCPBlocking(displayID: CGDirectDisplayID, vcpCode: DDCVCPCode, value: UInt16) -> Bool {
        var packet = DDCProtocol.buildWritePacket(vcpCode: vcpCode.rawValue, value: value)

        if let symbols = avSymbols, let endpoint = appleSiliconEndpoints[displayID] {
            let servicePtr = Unmanaged.passUnretained(endpoint.serviceObject).toOpaque()
            for attempt in 0..<2 {
                let status: IOReturn = packet.withUnsafeMutableBytes { buf in
                    guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                    return symbols.writeI2C(
                        servicePtr,
                        UInt32(DDCProtocol.chipAddress),
                        UInt32(DDCProtocol.dataAddress),
                        base,
                        UInt32(buf.count)
                    )
                }
                if status == kIOReturnSuccess {
                    usleep(10_000)
                    return true
                }
                if attempt == 0 {
                    usleep(15_000)
                }
            }
            return false
        }

        #if arch(x86_64)
        return writeIntelI2C(displayID: displayID, payload: packet)
        #else
        return false
        #endif
    }

    private func readVCPBlocking(displayID: CGDirectDisplayID, vcpCode: DDCVCPCode) -> DDCReadReply? {
        var requestPacket = DDCProtocol.buildReadRequestPacket(vcpCode: vcpCode.rawValue)

        if let symbols = avSymbols, let endpoint = appleSiliconEndpoints[displayID] {
            let servicePtr = Unmanaged.passUnretained(endpoint.serviceObject).toOpaque()
            for _ in 0..<2 {
                let writeStatus: IOReturn = requestPacket.withUnsafeMutableBytes { buf in
                    guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                    return symbols.writeI2C(
                        servicePtr,
                        UInt32(DDCProtocol.chipAddress),
                        UInt32(DDCProtocol.dataAddress),
                        base,
                        UInt32(buf.count)
                    )
                }
                guard writeStatus == kIOReturnSuccess else {
                    usleep(20_000)
                    continue
                }

                usleep(40_000)

                var replyBuffer = [UInt8](repeating: 0, count: 12)
                let readStatus: IOReturn = replyBuffer.withUnsafeMutableBytes { buf in
                    guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                    return symbols.readI2C(
                        servicePtr,
                        UInt32(DDCProtocol.chipAddress),
                        0,
                        base,
                        UInt32(buf.count)
                    )
                }

                if readStatus == kIOReturnSuccess,
                   let parsed = DDCProtocol.parseReadReply(replyBuffer, expectedVCPCode: vcpCode.rawValue) {
                    return parsed
                }
                usleep(20_000)
            }
            return nil
        }

        #if arch(x86_64)
        return readIntelI2C(displayID: displayID, requestPayload: requestPacket, expectedVCPCode: vcpCode.rawValue)
        #else
        return nil
        #endif
    }

    // MARK: - Apple Silicon IOAVService Discovery

    private static func loadAVServiceSymbols() -> AVServiceSymbols? {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
            return nil
        }
        guard let createSym = dlsym(handle, "IOAVServiceCreateWithService"),
              let writeSym = dlsym(handle, "IOAVServiceWriteI2C"),
              let readSym = dlsym(handle, "IOAVServiceReadI2C")
        else {
            return nil
        }

        return AVServiceSymbols(
            createWithService: unsafeBitCast(createSym, to: IOAVServiceCreateWithServiceFn.self),
            writeI2C: unsafeBitCast(writeSym, to: IOAVServiceWriteI2CFn.self),
            readI2C: unsafeBitCast(readSym, to: IOAVServiceReadI2CFn.self)
        )
    }

    private func rebuildAppleSiliconEndpoints(
        for displays: [(id: CGDirectDisplayID, vendor: UInt32, model: UInt32, serial: UInt32)]
    ) {
        appleSiliconEndpoints.removeAll()
        guard let symbols = avSymbols, !displays.isEmpty else { return }

        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("DCPAVServiceProxy"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == kIOReturnSuccess
        else {
            return
        }
        defer { IOObjectRelease(iterator) }

        var discoveredServices: [(object: AnyObject, vendor: UInt32?, product: UInt32?)] = []
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }

            let location = IORegistryEntryCreateCFProperty(
                service,
                "Location" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String

            // Only bind external display proxies (skip Embedded built-in panel).
            if let location, location.caseInsensitiveCompare("External") != .orderedSame {
                continue
            }

            guard let rawPtr = symbols.createWithService(kCFAllocatorDefault, service) else {
                continue
            }
            let obj = Unmanaged<AnyObject>.fromOpaque(rawPtr).takeRetainedValue()

            let attrs = IORegistryEntryCreateCFProperty(
                service,
                "DisplayAttributes" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any]
            let productAttrs = attrs?["ProductAttributes"] as? [String: Any]
            let vendor = (productAttrs?["LegacyManufacturerID"] as? NSNumber)?.uint32Value
            let product = (productAttrs?["ProductID"] as? NSNumber)?.uint32Value

            discoveredServices.append((object: obj, vendor: vendor, product: product))
        }

        var usedIndices: Set<Int> = []
        // First pass: match by vendor + product ID when DisplayAttributes exposes them.
        for display in displays {
            if let idx = discoveredServices.indices.first(where: { idx in
                !usedIndices.contains(idx)
                    && discoveredServices[idx].vendor == display.vendor
                    && discoveredServices[idx].product == display.model
            }) {
                usedIndices.insert(idx)
                appleSiliconEndpoints[display.id] = AppleSiliconEndpoint(
                    displayID: display.id,
                    serviceObject: discoveredServices[idx].object
                )
            }
        }

        // Second pass: assign any remaining external services in enumeration order.
        for display in displays where appleSiliconEndpoints[display.id] == nil {
            if let idx = discoveredServices.indices.first(where: { !usedIndices.contains($0) }) {
                usedIndices.insert(idx)
                appleSiliconEndpoints[display.id] = AppleSiliconEndpoint(
                    displayID: display.id,
                    serviceObject: discoveredServices[idx].object
                )
            }
        }
    }

    // MARK: - Intel IOFramebuffer / IOI2CInterface

    #if arch(x86_64)
    private func matchingIntelFramebuffer(for displayID: CGDirectDisplayID) -> io_service_t? {
        let targetVendor = CGDisplayVendorNumber(displayID)
        let targetModel = CGDisplayModelNumber(displayID)
        let targetSerial = CGDisplaySerialNumber(displayID)

        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOFramebuffer"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == kIOReturnSuccess
        else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }

            let info = IODisplayCreateInfoDictionary(service, IOOptionBits(kIODisplayOnlyPreferredName))?
                .takeRetainedValue() as? [String: Any]
            let vendor = (info?[kDisplayVendorID] as? NSNumber)?.uint32Value ?? 0
            let model = (info?[kDisplayProductID] as? NSNumber)?.uint32Value ?? 0
            let serial = (info?[kDisplaySerialNumber] as? NSNumber)?.uint32Value ?? 0

            if vendor == targetVendor && model == targetModel && (targetSerial == 0 || serial == targetSerial) {
                return service
            }
            IOObjectRelease(service)
        }
        return nil
    }

    private func writeIntelI2C(displayID: CGDirectDisplayID, payload: [UInt8]) -> Bool {
        guard let framebuffer = matchingIntelFramebuffer(for: displayID) else { return false }
        defer { IOObjectRelease(framebuffer) }

        var busCount: IOItemCount = 0
        guard IOFBGetI2CInterfaceCount(framebuffer, &busCount) == kIOReturnSuccess, busCount > 0 else {
            return false
        }

        var fullPayload = [DDCProtocol.dataAddress] + payload

        for bus in 0..<busCount {
            var interface: io_service_t = 0
            guard IOFBCopyI2CInterfaceForBus(framebuffer, IOOptionBits(bus), &interface) == kIOReturnSuccess else {
                continue
            }
            defer { IOObjectRelease(interface) }

            var connect: IOI2CConnectRef?
            guard IOI2CInterfaceOpen(interface, 0, &connect) == kIOReturnSuccess, let connect else {
                continue
            }
            defer { IOI2CInterfaceClose(connect, 0) }

            let ok: Bool = fullPayload.withUnsafeMutableBytes { sendBuf in
                guard let sendBase = sendBuf.baseAddress else { return false }
                var request = IOI2CRequest()
                request.commFlags = 0
                request.sendAddress = UInt32(DDCProtocol.writeAddressByte)
                request.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
                request.sendBuffer = vm_address_t(UInt(bitPattern: sendBase))
                request.sendBytes = UInt32(sendBuf.count)
                request.replyTransactionType = IOOptionBits(kIOI2CNoTransactionType)
                request.replyBytes = 0

                let kr = IOI2CSendRequest(connect, 0, &request)
                return kr == kIOReturnSuccess && request.result == kIOReturnSuccess
            }
            if ok {
                usleep(10_000)
                return true
            }
        }
        return false
    }

    private func readIntelI2C(
        displayID: CGDirectDisplayID,
        requestPayload: [UInt8],
        expectedVCPCode: UInt8
    ) -> DDCReadReply? {
        guard let framebuffer = matchingIntelFramebuffer(for: displayID) else { return nil }
        defer { IOObjectRelease(framebuffer) }

        var busCount: IOItemCount = 0
        guard IOFBGetI2CInterfaceCount(framebuffer, &busCount) == kIOReturnSuccess, busCount > 0 else {
            return nil
        }

        var fullSend = [DDCProtocol.dataAddress] + requestPayload

        for bus in 0..<busCount {
            var interface: io_service_t = 0
            guard IOFBCopyI2CInterfaceForBus(framebuffer, IOOptionBits(bus), &interface) == kIOReturnSuccess else {
                continue
            }
            defer { IOObjectRelease(interface) }

            var connect: IOI2CConnectRef?
            guard IOI2CInterfaceOpen(interface, 0, &connect) == kIOReturnSuccess, let connect else {
                continue
            }
            defer { IOI2CInterfaceClose(connect, 0) }

            var replyBuffer = [UInt8](repeating: 0, count: 12)
            let ok: Bool = fullSend.withUnsafeMutableBytes { sendBuf in
                replyBuffer.withUnsafeMutableBytes { replyBuf in
                    guard let sendBase = sendBuf.baseAddress, let replyBase = replyBuf.baseAddress else {
                        return false
                    }
                    var request = IOI2CRequest()
                    request.commFlags = 0
                    request.sendAddress = UInt32(DDCProtocol.writeAddressByte)
                    request.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
                    request.sendBuffer = vm_address_t(UInt(bitPattern: sendBase))
                    request.sendBytes = UInt32(sendBuf.count)
                    request.replyAddress = UInt32(DDCProtocol.readAddressByte)
                    request.replyTransactionType = IOOptionBits(kIOI2CDDCciReplyTransactionType)
                    request.replyBuffer = vm_address_t(UInt(bitPattern: replyBase))
                    request.replyBytes = UInt32(replyBuf.count)
                    request.minReplyDelay = 40_000_000

                    let kr = IOI2CSendRequest(connect, 0, &request)
                    return kr == kIOReturnSuccess && request.result == kIOReturnSuccess
                }
            }

            if ok, let parsed = DDCProtocol.parseReadReply(replyBuffer, expectedVCPCode: expectedVCPCode) {
                return parsed
            }
        }
        return nil
    }
    #endif
}

public struct DDCDisplayProbeResult: Sendable {
    public let supportsDDC: Bool
    public let brightness: DDCReadReply?
    public let contrast: DDCReadReply?
    public let volume: DDCReadReply?
}

/// Safely reads built-in MacBook display brightness via runtime `DisplayServicesGetBrightness`
/// lookup without linking private frameworks at compile time.
public final class BuiltInBrightnessReader: @unchecked Sendable {
    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32

    private let getBrightnessFn: GetBrightnessFn?

    public init() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
           let sym = dlsym(handle, "DisplayServicesGetBrightness") {
            self.getBrightnessFn = unsafeBitCast(sym, to: GetBrightnessFn.self)
        } else {
            self.getBrightnessFn = nil
        }
    }

    public func readBrightness(for displayID: CGDirectDisplayID) -> Double? {
        guard let fn = getBrightnessFn else { return nil }
        var value: Float = 0
        guard fn(displayID, &value) == 0 else { return nil }
        return min(max(Double(value), 0), 1)
    }
}
