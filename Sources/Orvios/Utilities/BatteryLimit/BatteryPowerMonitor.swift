import AppKit
import Foundation
import IOKit.ps
import OrviosCore

/// Event-driven internal battery monitor backed by `IOPSNotificationCreateRunLoopSource`.
/// Zero polling timers: macOS wakes this monitor only when battery percentage or AC adapter state changes.
/// Must be created, started, and stopped on the main thread.
public final class BatteryPowerMonitor {
    public var onSnapshotChanged: ((BatterySnapshot) -> Void)?
    public var onDidWake: (() -> Void)?

    private var runLoopSource: CFRunLoopSource?
    private var wakeObserver: NSObjectProtocol?
    private var lastSnapshot: BatterySnapshot?

    public init() {}

    deinit {
        stop()
    }

    public func start() {
        assert(Thread.isMainThread, "BatteryPowerMonitor.start() must be called on the main thread.")
        guard runLoopSource == nil else { return }

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let unmanagedSource = IOPSNotificationCreateRunLoopSource(Self.powerSourceCallback, context) {
            let source = unmanagedSource.takeRetainedValue()
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.refresh(forceNotify: true)
            self.onDidWake?()
        }

        refresh(forceNotify: true)
    }

    public func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        lastSnapshot = nil
    }

    @discardableResult
    public func refresh(forceNotify: Bool = false) -> BatterySnapshot {
        let snapshot = Self.readCurrentSnapshot()
        if forceNotify || snapshot != lastSnapshot {
            lastSnapshot = snapshot
            onSnapshotChanged?(snapshot)
        }
        return snapshot
    }

    public static func readCurrentSnapshot() -> BatterySnapshot {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return .noBattery
        }

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }

            let sourceType = desc[kIOPSTypeKey as String] as? String
            guard sourceType == kIOPSInternalBatteryType else {
                continue
            }

            let current = (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.doubleValue ?? 0
            let maximum = (desc[kIOPSMaxCapacityKey as String] as? NSNumber)?.doubleValue ?? 100
            let percent: Int
            if maximum > 0 {
                percent = Int(((current / maximum) * 100.0).rounded())
            } else {
                percent = Int(current.rounded())
            }

            let powerState = desc[kIOPSPowerSourceStateKey as String] as? String
            let isPluggedIn = (powerState == kIOPSACPowerValue)
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false

            return BatterySnapshot(
                hasBattery: true,
                levelPercent: percent,
                isPluggedIn: isPluggedIn,
                isCharging: isCharging
            )
        }

        return .noBattery
    }

    private static let powerSourceCallback: IOPowerSourceCallbackType = { context in
        guard let context else { return }
        let monitor = Unmanaged<BatteryPowerMonitor>.fromOpaque(context).takeUnretainedValue()
        monitor.refresh(forceNotify: false)
    }
}
