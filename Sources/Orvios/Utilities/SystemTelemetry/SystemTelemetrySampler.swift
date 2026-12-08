import Darwin
import Foundation
import IOKit
import IOKit.ps
import OrviosCore

/// Low-overhead macOS hardware telemetry sampler using IOKit (`AppleSmartBattery` + `IOPowerSources`),
/// Mach `host_statistics64` (`HOST_CPU_LOAD_INFO`, `HOST_VM_INFO64`), `sysctlbyname`, and BSD `getifaddrs`.
public actor SystemTelemetrySampler {
    /// Result of a telemetry sample including whether delta-based metrics (CPU & network) had a valid prior baseline.
    public struct SampleResult: Sendable {
        public let snapshot: SystemTelemetrySnapshot
        public let hasValidCPUDelta: Bool
        public let hasValidNetworkDelta: Bool

        public var needsWarmupSample: Bool {
            !hasValidCPUDelta || !hasValidNetworkDelta
        }
    }

    private var previousCPUTicks: CPUTicks?
    private var previousNetworkInterfaces: [String: NetworkByteCounters]?
    private var previousNetworkTimestamp: TimeInterval?
    private var previousSampleUptime: TimeInterval?

    public init() {}

    /// Clears stateful delta baselines (e.g. after system sleep/wake, polling pause, or re-enabling)
    /// so the next sample does not compute a stale cross-gap rate.
    public func resetBaselines() {
        previousCPUTicks = nil
        previousNetworkInterfaces = nil
        previousNetworkTimestamp = nil
        previousSampleUptime = nil
    }

    /// Captures a complete point-in-time snapshot of battery, CPU, memory, and network telemetry.
    public func sample(now: Date = Date()) -> SystemTelemetrySnapshot {
        sampleResult(now: now).snapshot
    }

    /// Captures a snapshot along with delta-validity flags so callers can avoid plotting synthetic
    /// cold-start `0` points and schedule an immediate short follow-up sample.
    public func sampleResult(
        now: Date = Date(),
        maxBaselineGap: TimeInterval? = nil,
        resetBaseline: Bool = false
    ) -> SampleResult {
        let uptime = ProcessInfo.processInfo.systemUptime

        if resetBaseline {
            resetBaselines()
        } else if let maxBaselineGap,
                  let previousUptime = previousSampleUptime,
                  uptime < previousUptime || (uptime - previousUptime) > maxBaselineGap {
            resetBaselines()
        }
        previousSampleUptime = uptime

        let battery = Self.readBattery()
        let (cpu, hasValidCPUDelta) = sampleCPU()
        let memory = Self.readMemory()
        let (network, hasValidNetworkDelta) = sampleNetwork(at: uptime)

        let snapshot = SystemTelemetrySnapshot(
            timestamp: now,
            battery: battery,
            cpu: cpu,
            memory: memory,
            network: network
        )
        return SampleResult(
            snapshot: snapshot,
            hasValidCPUDelta: hasValidCPUDelta,
            hasValidNetworkDelta: hasValidNetworkDelta
        )
    }

    // MARK: - Stateful Delta Samplers

    private func sampleCPU() -> (CPUTelemetry, Bool) {
        guard let currentTicks = Self.readCPUTicks() else {
            return (.zero, false)
        }
        defer { previousCPUTicks = currentTicks }

        guard let previousTicks = previousCPUTicks else {
            return (.zero, false)
        }
        return (TelemetryCalculator.cpuTelemetry(previous: previousTicks, current: currentTicks), true)
    }

    private func sampleNetwork(at uptime: TimeInterval) -> (NetworkTelemetry, Bool) {
        let currentInterfaces = Self.readNetworkInterfaceCounters(at: uptime)
        defer {
            previousNetworkInterfaces = currentInterfaces
            previousNetworkTimestamp = uptime
        }

        guard let previousInterfaces = previousNetworkInterfaces,
              let previousTimestamp = previousNetworkTimestamp
        else {
            return (
                NetworkTelemetry(
                    downloadBytesPerSecond: 0.0,
                    uploadBytesPerSecond: 0.0,
                    activeInterfaceCount: currentInterfaces.count
                ),
                false
            )
        }

        let elapsed = uptime - previousTimestamp
        guard elapsed.isFinite, elapsed > 0 else {
            return (
                NetworkTelemetry(
                    downloadBytesPerSecond: 0.0,
                    uploadBytesPerSecond: 0.0,
                    activeInterfaceCount: currentInterfaces.count
                ),
                false
            )
        }

        let telemetry = TelemetryCalculator.networkTelemetry(
            previousInterfaces: previousInterfaces,
            currentInterfaces: currentInterfaces,
            elapsedSeconds: elapsed
        )
        return (telemetry, true)
    }

    // MARK: - Battery & Power (IOKit AppleSmartBattery + IOPowerSources Fallback)

    private struct IOPSFallbackReading {
        let hasBattery: Bool
        let chargePercent: Int?
        let isPluggedIn: Bool
        let isCharging: Bool
        let timeToEmptyMinutes: Int?
        let timeToFullMinutes: Int?
    }

    public static func readBattery() -> BatteryTelemetry {
        guard let props = readAppleSmartBatteryProperties() else {
            let iops = readIOPowerSourcesFallback()
            guard iops.hasBattery else {
                return .noBattery
            }
            let timeRemaining = iops.isCharging ? iops.timeToFullMinutes : (iops.isPluggedIn ? nil : iops.timeToEmptyMinutes)
            return BatteryTelemetry(
                hasBattery: true,
                chargePercent: iops.chargePercent,
                isPluggedIn: iops.isPluggedIn,
                isCharging: iops.isCharging,
                timeRemainingMinutes: timeRemaining
            )
        }

        if let installed = boolValue(props["BatteryInstalled"]), !installed {
            return .noBattery
        }

        let rawPluggedIn = boolValue(props["ExternalConnected"])
        let rawCharging = boolValue(props["IsCharging"])
        let rawChargePercent = computeChargePercent(from: props)

        let preliminaryPluggedIn = rawPluggedIn ?? false
        let preliminaryCharging = rawCharging ?? false
        let rawTimeRemaining: Int?
        if preliminaryCharging {
            rawTimeRemaining = validMinutes(intValue(props["AvgTimeToFull"]))
                ?? validMinutes(intValue(props["TimeRemaining"]))
        } else if !preliminaryPluggedIn {
            rawTimeRemaining = validMinutes(intValue(props["AvgTimeToEmpty"]))
                ?? validMinutes(intValue(props["TimeRemaining"]))
        } else {
            rawTimeRemaining = nil
        }

        // Only invoke IOPSCopyPowerSourcesInfo XPC when AppleSmartBattery lacks power state, charge, or time data.
        let needsTimeFallback = (preliminaryCharging || !preliminaryPluggedIn) && rawTimeRemaining == nil
        let needsIOPSFallback = rawPluggedIn == nil
            || rawCharging == nil
            || rawChargePercent == nil
            || needsTimeFallback
        let iops: IOPSFallbackReading? = needsIOPSFallback ? readIOPowerSourcesFallback() : nil

        let isPluggedIn = rawPluggedIn ?? iops?.isPluggedIn ?? false
        let isCharging = rawCharging ?? iops?.isCharging ?? false

        let voltageMillivolts = intValue(props["Voltage"])
        let rawAmperageNumber = (props["InstantAmperage"] as? NSNumber) ?? (props["Amperage"] as? NSNumber)
        let amperageMilliamps = rawAmperageNumber.map { number in
            TelemetryCalculator.signedMilliamps(fromRawUnsigned: number.uint64Value)
        }

        let wattage: Double?
        if let voltage = voltageMillivolts, let amperage = amperageMilliamps {
            wattage = TelemetryCalculator.batteryWattage(
                voltageMillivolts: voltage,
                amperageMilliamps: amperage
            )
        } else {
            wattage = nil
        }

        let temperatureCelsius = intValue(props["Temperature"]).flatMap {
            TelemetryCalculator.batteryTemperatureCelsius(rawCentiDegrees: $0)
        }

        let cycleCount = intValue(props["CycleCount"])
        let designCapacity = intValue(props["DesignCapacity"])

        // Prefer AppleRawMaxCapacity / NominalChargeCapacity over MaxCapacity, because Apple Silicon
        // normalizes MaxCapacity to 100 (percentage) while AppleRawMaxCapacity holds actual mAh.
        let rawMaxCapacity = intValue(props["AppleRawMaxCapacity"]) ?? intValue(props["NominalChargeCapacity"])
        let legacyMaxCapacity = intValue(props["MaxCapacity"])
        let effectiveMaxCapacity: Int?
        if let rawMaxCapacity, rawMaxCapacity > 0 {
            effectiveMaxCapacity = rawMaxCapacity
        } else if let legacyMaxCapacity, legacyMaxCapacity > 0,
                  let design = designCapacity,
                  !(design > 200 && legacyMaxCapacity <= 100) {
            effectiveMaxCapacity = legacyMaxCapacity
        } else {
            effectiveMaxCapacity = nil
        }

        let healthPercent: Double?
        if let maxCap = effectiveMaxCapacity, let designCap = designCapacity {
            healthPercent = TelemetryCalculator.batteryHealthPercent(
                maxCapacity: maxCap,
                designCapacity: designCap
            )
        } else {
            healthPercent = nil
        }

        let adapterDetails = props["AdapterDetails"] as? [String: Any]
        let rawAdapterWatts = intValue(adapterDetails?["Watts"])
        let adapterWatts = (isPluggedIn && (rawAdapterWatts ?? 0) > 0) ? rawAdapterWatts : nil

        let chargePercent = rawChargePercent ?? iops?.chargePercent

        let timeRemainingMinutes: Int?
        if isCharging {
            timeRemainingMinutes = validMinutes(intValue(props["AvgTimeToFull"]))
                ?? validMinutes(intValue(props["TimeRemaining"]))
                ?? validMinutes(iops?.timeToFullMinutes)
        } else if !isPluggedIn {
            timeRemainingMinutes = validMinutes(intValue(props["AvgTimeToEmpty"]))
                ?? validMinutes(intValue(props["TimeRemaining"]))
                ?? validMinutes(iops?.timeToEmptyMinutes)
        } else {
            timeRemainingMinutes = nil
        }

        return BatteryTelemetry(
            hasBattery: true,
            chargePercent: chargePercent,
            isPluggedIn: isPluggedIn,
            isCharging: isCharging,
            wattage: wattage,
            voltageMillivolts: voltageMillivolts,
            amperageMilliamps: amperageMilliamps,
            adapterWatts: adapterWatts,
            temperatureCelsius: temperatureCelsius,
            cycleCount: cycleCount,
            healthPercent: healthPercent,
            designCapacityMah: designCapacity,
            maxCapacityMah: effectiveMaxCapacity,
            timeRemainingMinutes: timeRemainingMinutes
        )
    }

    private static func readAppleSmartBatteryProperties() -> [String: Any]? {
        guard let matching = IOServiceMatching("AppleSmartBattery") else {
            return nil
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else {
            return nil
        }
        defer { _ = IOObjectRelease(service) }

        var unmanagedProperties: Unmanaged<CFMutableDictionary>?
        let status = IORegistryEntryCreateCFProperties(service, &unmanagedProperties, kCFAllocatorDefault, 0)
        guard status == KERN_SUCCESS,
              let properties = unmanagedProperties?.takeRetainedValue() as? [String: Any]
        else {
            return nil
        }
        return properties
    }

    private static func readIOPowerSourcesFallback() -> IOPSFallbackReading {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return IOPSFallbackReading(
                hasBattery: false,
                chargePercent: nil,
                isPluggedIn: true,
                isCharging: false,
                timeToEmptyMinutes: nil,
                timeToFullMinutes: nil
            )
        }

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let sourceType = desc[kIOPSTypeKey as String] as? String
            guard sourceType == kIOPSInternalBatteryType else {
                continue
            }

            let current = (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.doubleValue
            let maximum = (desc[kIOPSMaxCapacityKey as String] as? NSNumber)?.doubleValue
            let percent: Int?
            if let current, let maximum, maximum > 0 {
                percent = Int(((current / maximum) * 100.0).rounded())
            } else if let current {
                percent = Int(current.rounded())
            } else {
                percent = nil
            }

            let powerState = desc[kIOPSPowerSourceStateKey as String] as? String
            let isPluggedIn = (powerState == kIOPSACPowerValue)
            let isCharging = boolValue(desc[kIOPSIsChargingKey as String]) ?? false
            let timeToEmpty = validMinutes(intValue(desc[kIOPSTimeToEmptyKey as String]))
            let timeToFull = validMinutes(intValue(desc[kIOPSTimeToFullChargeKey as String]))

            return IOPSFallbackReading(
                hasBattery: true,
                chargePercent: percent,
                isPluggedIn: isPluggedIn,
                isCharging: isCharging,
                timeToEmptyMinutes: timeToEmpty,
                timeToFullMinutes: timeToFull
            )
        }

        return IOPSFallbackReading(
            hasBattery: false,
            chargePercent: nil,
            isPluggedIn: true,
            isCharging: false,
            timeToEmptyMinutes: nil,
            timeToFullMinutes: nil
        )
    }

    private static func computeChargePercent(from props: [String: Any]) -> Int? {
        if let current = intValue(props["CurrentCapacity"]),
           let maxCap = intValue(props["MaxCapacity"]),
           maxCap > 0 {
            return Int(((Double(current) / Double(maxCap)) * 100.0).rounded())
        }
        if let current = intValue(props["AppleRawCurrentCapacity"]),
           let maxCap = intValue(props["AppleRawMaxCapacity"]),
           maxCap > 0 {
            return Int(((Double(current) / Double(maxCap)) * 100.0).rounded())
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let flag = value as? Bool {
            return flag
        }
        return (value as? NSNumber)?.boolValue
    }

    private static func validMinutes(_ value: Int?) -> Int? {
        guard let value, value >= 0, value < 65_535 else {
            return nil
        }
        return value
    }

    // MARK: - CPU (Mach host_statistics64 HOST_CPU_LOAD_INFO)

    private static func readCPUTicks() -> CPUTicks? {
        var cpuLoadInfo = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let hostPort = mach_host_self()
        defer { _ = mach_port_deallocate(mach_task_self_, hostPort) }

        let status = withUnsafeMutablePointer(to: &cpuLoadInfo) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                host_statistics64(hostPort, HOST_CPU_LOAD_INFO, intPointer, &count)
            }
        }

        guard status == KERN_SUCCESS else {
            return nil
        }

        return CPUTicks(
            user: UInt64(cpuLoadInfo.cpu_ticks.0),
            system: UInt64(cpuLoadInfo.cpu_ticks.1),
            idle: UInt64(cpuLoadInfo.cpu_ticks.2),
            nice: UInt64(cpuLoadInfo.cpu_ticks.3)
        )
    }

    // MARK: - Memory (Mach HOST_VM_INFO64 + sysctlbyname Pressure Level)

    public static func readMemory() -> MemoryTelemetry {
        let totalBytes = ProcessInfo.processInfo.physicalMemory

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let hostPort = mach_host_self()
        defer { _ = mach_port_deallocate(mach_task_self_, hostPort) }

        let status = withUnsafeMutablePointer(to: &vmStats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                host_statistics64(hostPort, HOST_VM_INFO64, intPointer, &count)
            }
        }

        var pageSize: vm_size_t = 0
        let pageSizeStatus = host_page_size(hostPort, &pageSize)
        let resolvedPageSize: UInt64 = (pageSizeStatus == KERN_SUCCESS && pageSize > 0)
            ? UInt64(pageSize)
            : UInt64(max(1, Int(getpagesize())))

        let pressure = readMemoryPressureLevel()

        guard status == KERN_SUCCESS else {
            return MemoryTelemetry(
                totalBytes: totalBytes,
                usedBytes: 0,
                appBytes: 0,
                wiredBytes: 0,
                activeBytes: 0,
                compressedBytes: 0,
                freeBytes: totalBytes,
                usagePercent: 0.0,
                pressureLevel: pressure
            )
        }

        return TelemetryCalculator.memoryTelemetry(
            totalBytes: totalBytes,
            pageSize: resolvedPageSize,
            internalPages: UInt64(vmStats.internal_page_count),
            purgeablePages: UInt64(vmStats.purgeable_count),
            wiredPages: UInt64(vmStats.wire_count),
            activePages: UInt64(vmStats.active_count),
            compressedPages: UInt64(vmStats.compressor_page_count),
            freePages: UInt64(vmStats.free_count),
            pressureLevel: pressure
        )
    }

    private static func readMemoryPressureLevel() -> MemoryPressureLevel {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        let status = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        guard status == 0 else {
            return .normal
        }
        return MemoryPressureLevel(vmPressureLevel: level)
    }

    // MARK: - Network (BSD getifaddrs AF_LINK if_data)

    private static func readNetworkInterfaceCounters(at timestamp: TimeInterval) -> [String: NetworkByteCounters] {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddress = ifaddrPointer else {
            return [:]
        }
        defer { freeifaddrs(ifaddrPointer) }

        var counters: [String: NetworkByteCounters] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddress

        while let current = cursor {
            let interface = current.pointee
            cursor = interface.ifa_next

            guard let namePointer = interface.ifa_name,
                  let addrPointer = interface.ifa_addr,
                  addrPointer.pointee.sa_family == UInt8(AF_LINK),
                  let dataPointer = interface.ifa_data
            else {
                continue
            }

            let flags = interface.ifa_flags
            let isUp = (flags & UInt32(IFF_UP)) != 0
            let isRunning = (flags & UInt32(IFF_RUNNING)) != 0
            let isLoopback = (flags & UInt32(IFF_LOOPBACK)) != 0
            guard isUp, isRunning, !isLoopback else {
                continue
            }

            let name = String(cString: namePointer)
            guard TelemetryCalculator.isTrackedNetworkInterface(name) else {
                continue
            }

            let ifData = dataPointer.assumingMemoryBound(to: if_data.self).pointee
            counters[name] = NetworkByteCounters(
                receivedBytes: UInt64(ifData.ifi_ibytes),
                sentBytes: UInt64(ifData.ifi_obytes),
                timestamp: timestamp
            )
        }

        return counters
    }
}
