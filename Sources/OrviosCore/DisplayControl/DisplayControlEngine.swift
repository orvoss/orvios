import Foundation

/// Pure Swift display brightness curve, software gamma scaling, media-key step math,
/// built-in display sync, and DDC/CI write debouncing logic.
public enum DisplayControlEngine {
    /// Converts a normalized 0.0...1.0 value into a raw VCP integer in `0...maxRaw`.
    public static func rawVCPValue(
        fromNormalized normalized: Double,
        maxRaw: UInt16,
        usePerceptualCurve: Bool = false
    ) -> UInt16 {
        let clamped = min(max(normalized.isFinite ? normalized : 0, 0), 1)
        let curved = usePerceptualCurve ? pow(clamped, 1.35) : clamped
        let scaled = (curved * Double(maxRaw)).rounded()
        return UInt16(min(max(scaled, 0), Double(maxRaw)))
    }

    /// Converts a raw VCP integer back into a normalized 0.0...1.0 value.
    public static func normalizedValue(
        fromRaw raw: UInt16,
        maxRaw: UInt16,
        usePerceptualCurve: Bool = false
    ) -> Double {
        guard maxRaw > 0 else { return 0 }
        let ratio = min(max(Double(raw) / Double(maxRaw), 0), 1)
        if usePerceptualCurve {
            return pow(ratio, 1.0 / 1.35)
        }
        return ratio
    }

    /// Maps normalized brightness (0.0...1.0) into a safe gamma multiplier (`minimumFloor...1.0`)
    /// so software dimming never blacks out a monitor completely.
    public static func softwareGammaScale(
        forNormalizedBrightness brightness: Double,
        minimumFloor: Double = 0.15
    ) -> Double {
        let floorClamped = min(max(minimumFloor, 0.05), 0.5)
        let b = min(max(brightness.isFinite ? brightness : 1, 0), 1)
        return floorClamped + b * (1.0 - floorClamped)
    }

    /// Adjusts a normalized 0.0...1.0 brightness or volume level by one media-key step.
    /// When `fineStep` is `true` (macOS Option+Shift modifier), uses a quarter step.
    public static func adjustedLevel(
        current: Double,
        stepPercent: Int,
        increasing: Bool,
        fineStep: Bool = false
    ) -> Double {
        let baseStep = Double(DisplayControlConfiguration.clampStep(stepPercent)) / 100.0
        let step = fineStep ? (baseStep / 4.0) : baseStep
        let delta = increasing ? step : -step
        let next = (current.isFinite ? current : 0) + delta
        return min(max(next, 0), 1)
    }

    /// Computes a new external display brightness synced to built-in MacBook display changes.
    /// Applies relative deltas once an initial baseline is known, or matches built-in directly initially.
    public static func syncedExternalBrightness(
        builtInBrightness: Double,
        previousBuiltIn: Double?,
        currentExternal: Double
    ) -> Double {
        let targetBuiltIn = min(max(builtInBrightness, 0), 1)
        guard let previousBuiltIn else {
            return targetBuiltIn
        }
        let delta = targetBuiltIn - min(max(previousBuiltIn, 0), 1)
        return min(max(currentExternal + delta, 0), 1)
    }
}

/// Per-(display, VCP code) write coalescer and debouncer that prevents rapid slider drags
/// from flooding the slow DDC/CI I2C bus.
public struct DDCDebounceScheduler: Equatable, Sendable {
    public struct Key: Hashable, Sendable {
        public let displayID: UInt32
        public let vcpCode: DDCVCPCode

        public init(displayID: UInt32, vcpCode: DDCVCPCode) {
            self.displayID = displayID
            self.vcpCode = vcpCode
        }
    }

    public enum Decision: Equatable, Sendable {
        case sendNow(value: UInt16)
        case deferUntil(uptime: Double)
    }

    public let minimumIntervalSeconds: Double
    private var lastSentUptime: [Key: Double] = [:]
    private var pendingValues: [Key: UInt16] = [:]

    public init(minimumIntervalSeconds: Double = 0.04) {
        self.minimumIntervalSeconds = max(0.005, minimumIntervalSeconds)
    }

    /// Registers a new desired raw VCP value at `uptime`.
    public mutating func enqueue(
        displayID: UInt32,
        vcpCode: DDCVCPCode,
        value: UInt16,
        now uptime: Double
    ) -> Decision {
        let key = Key(displayID: displayID, vcpCode: vcpCode)
        if let last = lastSentUptime[key] {
            let elapsed = uptime - last
            if elapsed < minimumIntervalSeconds {
                pendingValues[key] = value
                return .deferUntil(uptime: last + minimumIntervalSeconds)
            }
        }
        pendingValues.removeValue(forKey: key)
        lastSentUptime[key] = uptime
        return .sendNow(value: value)
    }

    /// Flushes the latest coalesced value for `(displayID, vcpCode)` when the debounce timer fires.
    public mutating func flush(
        displayID: UInt32,
        vcpCode: DDCVCPCode,
        now uptime: Double
    ) -> UInt16? {
        let key = Key(displayID: displayID, vcpCode: vcpCode)
        guard let value = pendingValues.removeValue(forKey: key) else {
            return nil
        }
        lastSentUptime[key] = uptime
        return value
    }

    public mutating func clear(displayID: UInt32) {
        lastSentUptime = lastSentUptime.filter { $0.key.displayID != displayID }
        pendingValues = pendingValues.filter { $0.key.displayID != displayID }
    }

    public mutating func clearAll() {
        lastSentUptime.removeAll()
        pendingValues.removeAll()
    }
}
