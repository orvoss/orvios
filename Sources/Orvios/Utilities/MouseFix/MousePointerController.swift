import Darwin
import Foundation
import IOKit
import OrviosCore

/// Manages macOS mouse pointer sensitivity and linear (zero-acceleration) tracking using
/// dynamically loaded IOKit HID system APIs and macOS 14+ linear mouse preferences.
///
/// Snapshots the user's pre-existing system acceleration settings before applying custom values
/// and restores them cleanly whenever `.systemDefault` is selected or Mouse Fix is disabled.
@MainActor
public final class MousePointerController {
    public struct SystemPointerSnapshot: Equatable {
        public let mouseAcceleration: Double?
        public let linearPreferenceExisted: Bool
        public let linearPreferenceValue: Bool
    }

    public private(set) var lastStatusDescription: String = "Using macOS system pointer settings"
    public private(set) var hasAppliedCustomSettings: Bool = false

    private var savedSnapshot: SystemPointerSnapshot?

    public init() {}

    public func apply(configuration: MouseFixConfiguration) {
        guard configuration.isEnabled, configuration.pointerMode == .custom else {
            restoreSystemDefaultsIfNeeded()
            return
        }

        if savedSnapshot == nil {
            savedSnapshot = Self.captureSystemSnapshot()
        }

        let sensitivity = MouseFixConfiguration.clampPointerSensitivity(configuration.pointerSensitivity)
        let disableAccel = configuration.disablePointerAcceleration

        // 1. Update macOS 14+ global linear mouse preference (`com.apple.mouse.linear`).
        Self.writeLinearPreference(disableAccel)

        // 2. Apply live via IOHIDEventSystemClient to all connected mouse services (immediate effect).
        let updatedServices = Self.applyViaHIDEventSystemClient(
            sensitivity: sensitivity,
            disableAcceleration: disableAccel
        )

        // 3. Apply via IOHIDSetAccelerationWithKey for broad compatibility across macOS releases.
        let hidTargetValue: Double = disableAccel ? -1.0 : sensitivity
        let appliedLegacy = Self.setSystemMouseAcceleration(hidTargetValue)

        hasAppliedCustomSettings = true

        let speedLabel = String(format: "%.2g×", sensitivity)
        let curveLabel = disableAccel ? "Linear (no acceleration)" : "Accelerated"
        if updatedServices > 0 || appliedLegacy {
            lastStatusDescription = "Active (\(speedLabel) · \(curveLabel))"
        } else {
            lastStatusDescription = "Preference saved (\(speedLabel) · \(curveLabel))"
        }
    }

    public func restoreSystemDefaultsIfNeeded() {
        guard hasAppliedCustomSettings else {
            lastStatusDescription = "Using macOS system pointer settings"
            return
        }

        if let snapshot = savedSnapshot {
            if snapshot.linearPreferenceExisted {
                Self.writeLinearPreference(snapshot.linearPreferenceValue)
            } else {
                Self.removeLinearPreference()
            }

            if let originalAccel = snapshot.mouseAcceleration {
                _ = Self.setSystemMouseAcceleration(originalAccel)
                _ = Self.applyViaHIDEventSystemClient(
                    sensitivity: max(0.1, originalAccel),
                    disableAcceleration: snapshot.linearPreferenceExisted && snapshot.linearPreferenceValue
                )
            }
        } else {
            Self.removeLinearPreference()
            _ = Self.setSystemMouseAcceleration(1.0)
        }

        hasAppliedCustomSettings = false
        savedSnapshot = nil
        lastStatusDescription = "Using macOS system pointer settings"
    }

    // MARK: - Dynamic IOKit Bridge (No Private Headers Required)

    private struct IOKitSymbols: @unchecked Sendable {
        typealias NXOpenEventStatusFn = @convention(c) () -> UInt32
        typealias NXCloseEventStatusFn = @convention(c) (UInt32) -> Void
        typealias IOHIDGetAccelerationWithKeyFn = @convention(c) (UInt32, CFString, UnsafeMutablePointer<Double>) -> Int32
        typealias IOHIDSetAccelerationWithKeyFn = @convention(c) (UInt32, CFString, Double) -> Int32

        typealias CreateClientFn = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
        typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Void
        typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
        typealias SetPropertyFn = @convention(c) (UnsafeRawPointer, CFString, UnsafeRawPointer) -> DarwinBoolean

        let openEventStatus: NXOpenEventStatusFn?
        let closeEventStatus: NXCloseEventStatusFn?
        let getAccelerationWithKey: IOHIDGetAccelerationWithKeyFn?
        let setAccelerationWithKey: IOHIDSetAccelerationWithKeyFn?
        let createClient: CreateClientFn?
        let setMatching: SetMatchingFn?
        let copyServices: CopyServicesFn?
        let setServiceProperty: SetPropertyFn?

        static let shared = IOKitSymbols()

        private init() {
            guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
                openEventStatus = nil
                closeEventStatus = nil
                getAccelerationWithKey = nil
                setAccelerationWithKey = nil
                createClient = nil
                setMatching = nil
                copyServices = nil
                setServiceProperty = nil
                return
            }

            openEventStatus = Self.resolve(handle, "NXOpenEventStatus")
            closeEventStatus = Self.resolve(handle, "NXCloseEventStatus")
            getAccelerationWithKey = Self.resolve(handle, "IOHIDGetAccelerationWithKey")
            setAccelerationWithKey = Self.resolve(handle, "IOHIDSetAccelerationWithKey")
            createClient = Self.resolve(handle, "IOHIDEventSystemClientCreate")
            setMatching = Self.resolve(handle, "IOHIDEventSystemClientSetMatching")
            copyServices = Self.resolve(handle, "IOHIDEventSystemClientCopyServices")
            setServiceProperty = Self.resolve(handle, "IOHIDServiceClientSetProperty")
        }

        private static func resolve<T>(_ handle: UnsafeMutableRawPointer, _ name: String) -> T? {
            guard let symbol = dlsym(handle, name) else { return nil }
            return unsafeBitCast(symbol, to: T.self)
        }
    }

    private static let linearPrefKey = "com.apple.mouse.linear" as CFString
    private static let hidMouseAccelKey = "HIDMouseAcceleration" as CFString
    private static let hidUseLinearKey = "HIDUseLinearScalingMouseAcceleration" as CFString

    private static func captureSystemSnapshot() -> SystemPointerSnapshot {
        let accel = readSystemMouseAcceleration()
        let rawLinear = CFPreferencesCopyValue(
            linearPrefKey,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let existed = rawLinear != nil
        let linearBool = (rawLinear as? Bool) ?? false
        return SystemPointerSnapshot(
            mouseAcceleration: accel,
            linearPreferenceExisted: existed,
            linearPreferenceValue: linearBool
        )
    }

    private static func readSystemMouseAcceleration() -> Double? {
        let syms = IOKitSymbols.shared
        guard let openFn = syms.openEventStatus,
              let closeFn = syms.closeEventStatus,
              let getFn = syms.getAccelerationWithKey
        else {
            return nil
        }

        let handle = openFn()
        guard handle != 0 else { return nil }
        defer { closeFn(handle) }

        var current: Double = 0
        let result = getFn(handle, hidMouseAccelKey, &current)
        return result == KERN_SUCCESS ? current : nil
    }

    private static func setSystemMouseAcceleration(_ value: Double) -> Bool {
        let syms = IOKitSymbols.shared
        guard let openFn = syms.openEventStatus,
              let closeFn = syms.closeEventStatus,
              let setFn = syms.setAccelerationWithKey
        else {
            return false
        }

        let handle = openFn()
        guard handle != 0 else { return false }
        defer { closeFn(handle) }

        return setFn(handle, hidMouseAccelKey, value) == KERN_SUCCESS
    }

    private static func applyViaHIDEventSystemClient(
        sensitivity: Double,
        disableAcceleration: Bool
    ) -> Int {
        let syms = IOKitSymbols.shared
        guard let createClient = syms.createClient,
              let setMatching = syms.setMatching,
              let copyServices = syms.copyServices,
              let setProperty = syms.setServiceProperty
        else {
            return 0
        }

        guard let client = createClient(kCFAllocatorDefault) else {
            return 0
        }
        defer { Unmanaged<AnyObject>.fromOpaque(client).release() }

        let matching: [String: Any] = [
            "DeviceUsagePage": 1, // Generic Desktop
            "DeviceUsage": 2      // Mouse
        ]
        setMatching(client, matching as CFDictionary)

        guard let rawServices = copyServices(client) else {
            return 0
        }
        let services = Unmanaged<CFArray>.fromOpaque(rawServices).takeRetainedValue()
        let count = CFArrayGetCount(services)
        guard count > 0 else { return 0 }

        // IOHIDServiceClient expects 16.16 fixed-point integer for HIDMouseAcceleration.
        let fixedPointSpeed = Int(round(sensitivity * 65536.0))
        let accelNumber = NSNumber(value: disableAcceleration ? -65536 : fixedPointSpeed)
        let linearNumber = NSNumber(value: disableAcceleration ? 1 : 0)
        let accelRef = Unmanaged.passUnretained(accelNumber).toOpaque()
        let linearRef = Unmanaged.passUnretained(linearNumber).toOpaque()

        var updatedCount = 0
        withExtendedLifetime((accelNumber, linearNumber)) {
            for index in 0..<count {
                guard let rawService = CFArrayGetValueAtIndex(services, index) else { continue }
                let linearOk = setProperty(rawService, hidUseLinearKey, linearRef).boolValue
                let speedOk = setProperty(rawService, hidMouseAccelKey, accelRef).boolValue
                if linearOk || speedOk {
                    updatedCount += 1
                }
            }
        }
        return updatedCount
    }

    private static func writeLinearPreference(_ enabled: Bool) {
        CFPreferencesSetValue(
            linearPrefKey,
            enabled ? kCFBooleanTrue : kCFBooleanFalse,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }

    private static func removeLinearPreference() {
        CFPreferencesSetValue(
            linearPrefKey,
            nil,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }
}
