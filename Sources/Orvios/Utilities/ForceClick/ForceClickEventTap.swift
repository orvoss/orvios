import AppKit
import CoreGraphics
import Foundation
import OrviosCore

/// Manages the Quartz `CGEventTap` for translating Force Touch Stage 2 clicks into middle clicks.
/// Must be created, configured, started, and stopped on the main thread.
public final class ForceClickEventTap {
    private static let syntheticEventTag: Int64 = 0x4F525649 // "ORVI"
    private static let gestureRawValue: UInt32 = UInt32(NSEvent.EventType.gesture.rawValue)   // 29
    private static let pressureRawValue: UInt32 = UInt32(NSEvent.EventType.pressure.rawValue) // 34
    private static let offScreenCancelPoint = CGPoint(x: -100_000, y: -100_000)

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var stateMachine = ForceClickStateMachine()
    private var frontmostBundleIdentifier: String?
    private var activePressBundleIdentifier: String?
    private var lastMouseLocation: CGPoint?
    private var workspaceObservers: [NSObjectProtocol] = []

    public var configuration: ForceClickConfiguration {
        didSet {
            if !configuration.isEnabled {
                stateMachine.reset()
                activePressBundleIdentifier = nil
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
        activePressBundleIdentifier = nil
        lastMouseLocation = nil
        stateMachine.reset()

        let eventMask: CGEventMask =
            (1 << UInt64(CGEventType.leftMouseDown.rawValue)) |
            (1 << UInt64(CGEventType.leftMouseUp.rawValue)) |
            (1 << UInt64(CGEventType.leftMouseDragged.rawValue)) |
            (1 << UInt64(Self.gestureRawValue)) |
            (1 << UInt64(Self.pressureRawValue))

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: Self.eventTapCallback,
            userInfo: userInfo
        ) else {
            isRunning = false
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            isRunning = false
            return false
        }

        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isRunning = true
        return true
    }

    public func stop() {
        stateMachine.reset()
        activePressBundleIdentifier = nil
        lastMouseLocation = nil

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }

        eventTap = nil
        runLoopSource = nil
        isRunning = false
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
        stateMachine.reset()
        activePressBundleIdentifier = nil
        lastMouseLocation = nil
        frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        guard let tap = eventTap else { return }
        if !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            if !CGEvent.tapIsEnabled(tap: tap) {
                stop()
                _ = start()
            }
        }
    }

    private static let eventTapCallback: CGEventTapCallBack = { proxy, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let instance = Unmanaged<ForceClickEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        return instance.handleEvent(proxy: proxy, type: type, event: event)
    }

    private func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            activePressBundleIdentifier = nil
            lastMouseLocation = nil
            _ = stateMachine.process(
                event: .tapReset,
                configuration: configuration,
                frontmostBundleIdentifier: frontmostBundleIdentifier
            )
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Ignore synthetic events created by orvios itself.
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        let timestamp = Double(event.timestamp) / 1_000_000_000.0
        guard let inputEvent = translateEvent(type: type, event: event, timestamp: timestamp) else {
            return Unmanaged.passUnretained(event)
        }

        let targetBundleID: String?
        switch inputEvent {
        case .leftMouseDown(let loc, _):
            if configuration.excludedBundleIdentifiers.isEmpty {
                activePressBundleIdentifier = frontmostBundleIdentifier
            } else {
                activePressBundleIdentifier = Self.bundleIdentifierUnderCursor(
                    at: CGPoint(x: loc.x, y: loc.y)
                ) ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? frontmostBundleIdentifier
            }
            targetBundleID = activePressBundleIdentifier

        case .leftMouseUp:
            targetBundleID = activePressBundleIdentifier ?? frontmostBundleIdentifier
            activePressBundleIdentifier = nil

        case .tapReset:
            activePressBundleIdentifier = nil
            targetBundleID = frontmostBundleIdentifier

        case .leftMouseDragged, .pressure:
            targetBundleID = activePressBundleIdentifier ?? frontmostBundleIdentifier
        }

        let decision = stateMachine.process(
            event: inputEvent,
            configuration: configuration,
            frontmostBundleIdentifier: targetBundleID
        )

        if decision.cancelPendingLeftClick {
            postSyntheticLeftMouseUpOffScreen()
        }

        if let target = decision.emitMiddleClickAt {
            postMiddleClick(at: CGPoint(x: target.x, y: target.y), flags: event.flags)
            onMiddleClickEmitted?()
        }

        if decision.performHapticFeedback {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }

        if decision.consumeOriginalEvent {
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func translateEvent(
        type: CGEventType,
        event: CGEvent,
        timestamp: TimeInterval
    ) -> ForceClickInputEvent? {
        switch type {
        case .leftMouseDown:
            let loc = event.location
            lastMouseLocation = loc
            return .leftMouseDown(
                location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                timestamp: timestamp
            )

        case .leftMouseDragged:
            let loc = event.location
            lastMouseLocation = loc
            return .leftMouseDragged(
                location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                timestamp: timestamp
            )

        case .leftMouseUp:
            let loc = event.location
            lastMouseLocation = loc
            return .leftMouseUp(
                location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                timestamp: timestamp
            )

        default:
            if type.rawValue == Self.pressureRawValue || type.rawValue == Self.gestureRawValue {
                // Only access `.stage` and `.pressure` after verifying `nsEvent.type == .pressure`;
                // AppKit raises an exception if `.stage` is accessed on non-pressure events.
                guard let nsEvent = NSEvent(cgEvent: event), nsEvent.type == .pressure else {
                    return nil
                }
                let rawLoc = event.location
                let loc = (rawLoc == .zero ? lastMouseLocation : nil) ?? rawLoc
                return .pressure(
                    stage: nsEvent.stage,
                    pressure: Double(nsEvent.pressure),
                    location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                    timestamp: timestamp
                )
            }
            return nil
        }
    }

    /// Resolves the bundle identifier of the topmost visible window under `point` (in CG global coordinates).
    /// Handles both background-window clicks and first-click-to-focus on excluded apps.
    private static func bundleIdentifierUnderCursor(at point: CGPoint) -> String? {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier

        for windowInfo in infoList {
            guard let pidNumber = windowInfo[kCGWindowOwnerPID as String] as? NSNumber else {
                continue
            }
            let pid = pid_t(pidNumber.int32Value)
            if pid == ownPID {
                continue
            }

            // Skip invisible or non-normal overlay windows (e.g. menu bar extras, cursors).
            if let alpha = windowInfo[kCGWindowAlpha as String] as? Double, alpha <= 0 {
                continue
            }
            if let layer = windowInfo[kCGWindowLayer as String] as? Int, layer < 0 {
                continue
            }

            guard let boundsDict = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  !bounds.isEmpty,
                  bounds.contains(point)
            else {
                continue
            }

            if let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
                return bundleID
            }
        }

        return nil
    }

    /// Posts a tagged synthetic `leftMouseUp` far off-screen so target applications cleanly clear
    /// their left-button pressed state without triggering link navigation or leaving drag-select stuck.
    private func postSyntheticLeftMouseUpOffScreen() {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let up = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseUp,
            mouseCursorPosition: Self.offScreenCancelPoint,
            mouseButton: .left
        ) else {
            return
        }
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        up.post(tap: .cgSessionEventTap)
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
        }

        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}
