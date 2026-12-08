import AppKit
import CoreGraphics
import Foundation
import OrviosCore

/// Manages Quartz `CGEventTap`s for translating Force Touch Stage 2 clicks into middle clicks.
///
/// Uses a two-tap design for minimal energy usage:
/// 1. `clickEventTap` stays enabled and listens only to `leftMouseDown` / `leftMouseUp`
///    (zero wakeups during cursor movement, scrolling, swiping, or pinching).
/// 2. `pressureEventTap` listens to `leftMouseDragged`, `gesture` (29), and `pressure` (34),
///    and is dynamically enabled **only** while an active left click can still trigger or
///    suppress a Force Click — remaining disabled at idle and after drags exceed tolerance.
///
/// Must be created, configured, started, and stopped on the main thread.
public final class ForceClickEventTap {
    private static let syntheticEventTag: Int64 = OrviosSyntheticEvent.tag
    private static let gestureRawValue: UInt32 = UInt32(NSEvent.EventType.gesture.rawValue)   // 29
    private static let pressureRawValue: UInt32 = UInt32(NSEvent.EventType.pressure.rawValue) // 34

    private var clickEventTap: CFMachPort?
    private var clickRunLoopSource: CFRunLoopSource?
    private var pressureEventTap: CFMachPort?
    private var pressureRunLoopSource: CFRunLoopSource?
    private var isPressureTapEnabled = false

    private var stateMachine = ForceClickStateMachine()
    private var frontmostBundleIdentifier: String?
    private var activePressBundleIdentifier: String?
    private var pressOrigin: CGPoint?
    private var lastMouseLocation: CGPoint?
    private var workspaceObservers: [NSObjectProtocol] = []

    public var configuration: ForceClickConfiguration {
        didSet {
            if !configuration.isEnabled {
                resetPressTracking()
            }
        }
    }

    public var onMiddleClickEmitted: (() -> Void)?
    public var onTapRunningChanged: ((Bool) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    public init(configuration: ForceClickConfiguration) {
        self.configuration = configuration
        self.frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        installWorkspaceObservers()
    }

    deinit {
        stop()
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    @discardableResult
    public func start() -> Bool {
        assert(Thread.isMainThread, "ForceClickEventTap.start() must be called on the main thread.")
        if isRunning {
            return true
        }

        frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        resetPressTracking()

        let clickMask: CGEventMask =
            (1 << UInt64(CGEventType.leftMouseDown.rawValue)) |
            (1 << UInt64(CGEventType.leftMouseUp.rawValue))

        let pressureMask: CGEventMask =
            (1 << UInt64(CGEventType.leftMouseDragged.rawValue)) |
            (1 << UInt64(Self.gestureRawValue)) |
            (1 << UInt64(Self.pressureRawValue))

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let clickTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: clickMask,
            callback: Self.clickEventTapCallback,
            userInfo: userInfo
        ) else {
            isRunning = false
            return false
        }

        guard let clickSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, clickTap, 0) else {
            CFMachPortInvalidate(clickTap)
            isRunning = false
            return false
        }

        guard let pressureTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: pressureMask,
            callback: Self.pressureEventTapCallback,
            userInfo: userInfo
        ) else {
            CFMachPortInvalidate(clickTap)
            isRunning = false
            return false
        }

        guard let pressureSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, pressureTap, 0) else {
            CFMachPortInvalidate(pressureTap)
            CFMachPortInvalidate(clickTap)
            isRunning = false
            return false
        }

        clickEventTap = clickTap
        clickRunLoopSource = clickSource
        pressureEventTap = pressureTap
        pressureRunLoopSource = pressureSource

        let mainRunLoop = CFRunLoopGetMain()
        CFRunLoopAddSource(mainRunLoop, clickSource, .commonModes)
        CFRunLoopAddSource(mainRunLoop, pressureSource, .commonModes)

        // Keep the pressure/gesture tap disabled while idle so trackpad gestures never wake us.
        isPressureTapEnabled = false
        CGEvent.tapEnable(tap: pressureTap, enable: false)
        CGEvent.tapEnable(tap: clickTap, enable: true)

        isRunning = true
        return true
    }

    public func stop() {
        let mainRunLoop = CFRunLoopGetMain()
        let pressureTap = pressureEventTap
        let pressureSource = pressureRunLoopSource
        let clickTap = clickEventTap
        let clickSource = clickRunLoopSource

        pressureEventTap = nil
        pressureRunLoopSource = nil
        clickEventTap = nil
        clickRunLoopSource = nil
        isPressureTapEnabled = false

        stateMachine.reset()
        activePressBundleIdentifier = nil
        pressOrigin = nil
        lastMouseLocation = nil

        if let pressureTap {
            CGEvent.tapEnable(tap: pressureTap, enable: false)
            CFMachPortInvalidate(pressureTap)
        }
        if let pressureSource {
            CFRunLoopRemoveSource(mainRunLoop, pressureSource, .commonModes)
        }

        if let clickTap {
            CGEvent.tapEnable(tap: clickTap, enable: false)
            CFMachPortInvalidate(clickTap)
        }
        if let clickSource {
            CFRunLoopRemoveSource(mainRunLoop, clickSource, .commonModes)
        }

        isRunning = false
    }

    private func resetPressTracking() {
        stateMachine.reset()
        activePressBundleIdentifier = nil
        pressOrigin = nil
        lastMouseLocation = nil
        setPressureTapEnabled(false)
    }

    private func setPressureTapEnabled(_ enabled: Bool) {
        guard enabled != isPressureTapEnabled else { return }
        isPressureTapEnabled = enabled
        if let pressureEventTap {
            CGEvent.tapEnable(tap: pressureEventTap, enable: enabled)
        }
    }

    private func syncPressureTapState() {
        setPressureTapEnabled(configuration.isEnabled && stateMachine.needsActiveGestureMonitoring)
    }

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter

        let activateObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.frontmostBundleIdentifier = app?.bundleIdentifier
        }

        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.recoverAfterSystemResume()
        }

        let sessionObserver = center.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.recoverAfterSystemResume()
        }

        workspaceObservers = [activateObserver, wakeObserver, sessionObserver]
    }

    private func recoverAfterSystemResume() {
        resetPressTracking()
        frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        guard isRunning else { return }
        guard let clickTap = clickEventTap, let pressureTap = pressureEventTap else {
            stop()
            _ = start()
            return
        }

        // Always keep the secondary pressure/gesture tap off until the next left-click begins.
        isPressureTapEnabled = false
        CGEvent.tapEnable(tap: pressureTap, enable: false)

        if !CGEvent.tapIsEnabled(tap: clickTap) {
            CGEvent.tapEnable(tap: clickTap, enable: true)
            if !CGEvent.tapIsEnabled(tap: clickTap) {
                stop()
                _ = start()
            }
        }
    }

    private static let clickEventTapCallback: CGEventTapCallBack = { proxy, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let instance = Unmanaged<ForceClickEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        return instance.handleClickEvent(proxy: proxy, type: type, event: event)
    }

    private static let pressureEventTapCallback: CGEventTapCallBack = { proxy, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let instance = Unmanaged<ForceClickEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        return instance.handlePressureEvent(proxy: proxy, type: type, event: event)
    }

    private func handleClickEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByUserInput {
            if let clickEventTap, CGEvent.tapIsEnabled(tap: clickEventTap) {
                return Unmanaged.passUnretained(event)
            }
            resetPressTracking()
            if isRunning, let clickEventTap {
                CGEvent.tapEnable(tap: clickEventTap, enable: true)
                if !CGEvent.tapIsEnabled(tap: clickEventTap) {
                    DispatchQueue.main.async { [weak self] in
                        self?.stop()
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .tapDisabledByTimeout {
            resetPressTracking()
            if isRunning, let clickEventTap {
                CGEvent.tapEnable(tap: clickEventTap, enable: true)
                if !CGEvent.tapIsEnabled(tap: clickEventTap) {
                    DispatchQueue.main.async { [weak self] in
                        self?.stop()
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        // Ignore synthetic events created by orvios itself.
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        guard configuration.isEnabled else {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .leftMouseDown:
            let loc = event.location
            pressOrigin = loc
            lastMouseLocation = loc
            activePressBundleIdentifier = nil

            if configuration.disableDuringScreenCapture,
               isFastScreenCaptureActive() {
                // O(1) screen-capture fast path (own overlay or known frontmost screenshot app).
                // Full WindowServer window-list inspection is deferred to Stage 2 pressure so
                // normal OS-wide left clicks never incur CGWindowListCopyWindowInfo IPC.
                resetPressTracking()
                return Unmanaged.passUnretained(event)
            }

            let timestamp = Double(event.timestamp) / 1_000_000_000.0
            let decision = stateMachine.process(
                event: .leftMouseDown(
                    location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                    timestamp: timestamp
                ),
                configuration: configuration,
                // Defer excluded-app window lookup until Stage 2 pressure actually fires so
                // normal left clicks never pay for a WindowServer window-list IPC call.
                frontmostBundleIdentifier: nil
            )
            syncPressureTapState()
            return apply(decision: decision, to: event)

        case .leftMouseUp:
            guard stateMachine.phase != .idle else {
                activePressBundleIdentifier = nil
                pressOrigin = nil
                setPressureTapEnabled(false)
                return Unmanaged.passUnretained(event)
            }

            let loc = event.location
            lastMouseLocation = loc
            let timestamp = Double(event.timestamp) / 1_000_000_000.0
            let bundleID = activePressBundleIdentifier
            activePressBundleIdentifier = nil
            pressOrigin = nil

            let decision = stateMachine.process(
                event: .leftMouseUp(
                    location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                    timestamp: timestamp
                ),
                configuration: configuration,
                frontmostBundleIdentifier: bundleID
            )
            syncPressureTapState()
            return apply(decision: decision, to: event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handlePressureEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByUserInput {
            // Disabling the pressure tap ourselves triggers `.tapDisabledByUserInput` asynchronously.
            // Ignore it when we expect it disabled OR when a rapid next click has already re-enabled it.
            if !isPressureTapEnabled {
                return Unmanaged.passUnretained(event)
            }
            if let pressureEventTap, CGEvent.tapIsEnabled(tap: pressureEventTap) {
                return Unmanaged.passUnretained(event)
            }
            resetPressTracking()
            return Unmanaged.passUnretained(event)
        }

        if type == .tapDisabledByTimeout {
            resetPressTracking()
            if isRunning, let pressureEventTap {
                // Probe whether the tap can still be re-enabled (e.g. Accessibility not revoked),
                // then immediately disable again since press tracking was just reset.
                CGEvent.tapEnable(tap: pressureEventTap, enable: true)
                let canReenable = CGEvent.tapIsEnabled(tap: pressureEventTap)
                CGEvent.tapEnable(tap: pressureEventTap, enable: false)
                if !canReenable {
                    DispatchQueue.main.async { [weak self] in
                        self?.stop()
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        // Ultra-cheap idle guard: avoid NSEvent bridging or struct work for any queued event
        // that arrives just as we turn the pressure tap back off.
        guard isPressureTapEnabled,
              configuration.isEnabled,
              stateMachine.needsActiveGestureMonitoring
        else {
            return Unmanaged.passUnretained(event)
        }

        // Ignore synthetic events created by orvios itself.
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        let timestamp = Double(event.timestamp) / 1_000_000_000.0
        guard let inputEvent = translatePressureOrDragEvent(type: type, event: event, timestamp: timestamp) else {
            return Unmanaged.passUnretained(event)
        }

        // Resolve screen-capture suppression and excluded app once a Stage 2 pressure event arrives.
        let targetBundleID: String?
        if case .pressure(let stage, _, let loc, _) = inputEvent,
           stage >= 2,
           configuration.disableDuringScreenCapture || !configuration.excludedBundleIdentifiers.isEmpty {
            let lookupCGPoint = pressOrigin ?? CGPoint(x: loc.x, y: loc.y)
            let lookupPoint = PointerPoint(x: Double(lookupCGPoint.x), y: Double(lookupCGPoint.y))
            let windows = Self.windowSnapshots(containing: lookupPoint)

            if configuration.disableDuringScreenCapture {
                let activeFrontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                    ?? frontmostBundleIdentifier
                let isOwnOverlay = MainActor.assumeIsolated {
                    RegionSelectionOverlayController.isAnySelectionActive
                }
                if ForceClickScreenCaptureDetector.isScreenCaptureActive(
                    at: lookupPoint,
                    windows: windows,
                    displayBounds: Self.activeDisplayBounds(),
                    frontmostBundleIdentifier: activeFrontmost,
                    isOwnRegionSelectionActive: isOwnOverlay
                ) {
                    resetPressTracking()
                    return Unmanaged.passUnretained(event)
                }
            }

            if !configuration.excludedBundleIdentifiers.isEmpty {
                if activePressBundleIdentifier == nil {
                    activePressBundleIdentifier = ForceClickScreenCaptureDetector.topmostBundleIdentifier(
                        at: lookupPoint,
                        windows: windows
                    )
                        ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                        ?? frontmostBundleIdentifier
                }
                targetBundleID = activePressBundleIdentifier
            } else {
                targetBundleID = nil
            }
        } else {
            targetBundleID = activePressBundleIdentifier
        }

        let decision = stateMachine.process(
            event: inputEvent,
            configuration: configuration,
            frontmostBundleIdentifier: targetBundleID
        )
        syncPressureTapState()
        return apply(decision: decision, to: event)
    }

    private func apply(decision: ForceClickDecision, to event: CGEvent) -> Unmanaged<CGEvent>? {
        if let target = decision.emitMiddleClickAt {
            postMiddleClick(at: CGPoint(x: target.x, y: target.y), flags: event.flags)
            DispatchQueue.main.async { [weak self] in
                self?.onMiddleClickEmitted?()
            }
        }

        if decision.performHapticFeedback {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }

        if decision.consumeOriginalEvent {
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func translatePressureOrDragEvent(
        type: CGEventType,
        event: CGEvent,
        timestamp: TimeInterval
    ) -> ForceClickInputEvent? {
        if type == .leftMouseDragged {
            let loc = event.location
            lastMouseLocation = loc
            return .leftMouseDragged(
                location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                timestamp: timestamp
            )
        }

        if type.rawValue == Self.pressureRawValue || type.rawValue == Self.gestureRawValue {
            // Only access `.stage` and `.pressure` after verifying `nsEvent.type == .pressure`;
            // AppKit raises an exception if `.stage` is accessed on non-pressure events.
            guard let nsEvent = NSEvent(cgEvent: event), nsEvent.type == .pressure else {
                return nil
            }
            let rawLoc = event.location
            let loc = rawLoc == .zero ? (lastMouseLocation ?? CGEvent(source: nil)?.location ?? rawLoc) : rawLoc
            return .pressure(
                stage: nsEvent.stage,
                pressure: Double(nsEvent.pressure),
                location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                timestamp: timestamp
            )
        }

        return nil
    }

    /// O(1) screen-capture check safe for every `leftMouseDown` (zero WindowServer IPC).
    /// Full window-list overlay detection runs only when a Stage 2 pressure event arrives.
    private func isFastScreenCaptureActive() -> Bool {
        let isOwnOverlay = MainActor.assumeIsolated {
            RegionSelectionOverlayController.isAnySelectionActive
        }
        if isOwnOverlay {
            return true
        }

        return ForceClickScreenCaptureDetector.isKnownScreenshotApp(
            bundleIdentifier: frontmostBundleIdentifier,
            ownerName: nil
        )
    }

    /// Collects front-to-back on-screen window snapshots covering `point`, stopping once the first
    /// normal third-party application window under `point` has been recorded.
    private static func windowSnapshots(containing point: PointerPoint) -> [ForceClickWindowSnapshot] {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let cgPoint = CGPoint(x: point.x, y: point.y)
        var bundleCache: [pid_t: String] = [:]
        var snapshots: [ForceClickWindowSnapshot] = []
        snapshots.reserveCapacity(8)

        for windowInfo in infoList {
            guard let pidNumber = windowInfo[kCGWindowOwnerPID as String] as? NSNumber else {
                continue
            }
            let layer = (windowInfo[kCGWindowLayer as String] as? Int) ?? 0
            if layer < 0 {
                continue
            }

            guard let boundsDict = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  !bounds.isEmpty,
                  bounds.contains(cgPoint)
            else {
                continue
            }

            let pid = pid_t(pidNumber.int32Value)
            let alpha = (windowInfo[kCGWindowAlpha as String] as? Double) ?? 1.0
            let ownerName = windowInfo[kCGWindowOwnerName as String] as? String
            let isOwn = (pid == ownPID)

            let bundleID: String?
            if let cached = bundleCache[pid] {
                bundleID = cached.isEmpty ? nil : cached
            } else {
                let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                bundleCache[pid] = resolved
                bundleID = resolved.isEmpty ? nil : resolved
            }

            snapshots.append(
                ForceClickWindowSnapshot(
                    ownerPID: pid,
                    ownerName: ownerName,
                    bundleIdentifier: bundleID,
                    layer: layer,
                    alpha: alpha,
                    bounds: ForceClickRect(
                        x: Double(bounds.origin.x),
                        y: Double(bounds.origin.y),
                        width: Double(bounds.size.width),
                        height: Double(bounds.size.height)
                    ),
                    isOwnProcess: isOwn
                )
            )

            // No need to inspect windows buried beneath the topmost visible normal application window.
            if layer == 0, alpha > 0, !isOwn {
                break
            }
        }

        return snapshots
    }

    /// Returns active display bounds in Quartz global coordinates (top-left origin),
    /// matching `CGEvent.location` and `kCGWindowBounds`.
    private static func activeDisplayBounds() -> [ForceClickRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displayIDs, &count) == .success else {
            return []
        }
        return displayIDs.prefix(Int(count)).map { displayID in
            let rect = CGDisplayBounds(displayID)
            return ForceClickRect(
                x: Double(rect.origin.x),
                y: Double(rect.origin.y),
                width: Double(rect.size.width),
                height: Double(rect.size.height)
            )
        }
    }

    private func postMiddleClick(at location: CGPoint, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard
            let down = CGEvent(
                mouseEventSource: source,
                mouseType: .otherMouseDown,
                mouseCursorPosition: location,
                mouseButton: .center
            ),
            let up = CGEvent(
                mouseEventSource: source,
                mouseType: .otherMouseUp,
                mouseCursorPosition: location,
                mouseButton: .center
            )
        else {
            return
        }

        down.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)

        up.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)

        if configuration.preserveModifierKeys {
            let modifierMask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
            let preserved = flags.intersection(modifierMask)
            down.flags = preserved
            up.flags = preserved
        } else {
            down.flags = []
            up.flags = []
        }

        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}
