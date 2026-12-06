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

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var stateMachine = ForceClickStateMachine()
    private var frontmostBundleIdentifier: String?
    private var workspaceObserver: NSObjectProtocol?

    public var configuration: ForceClickConfiguration {
        didSet {
            if !configuration.isEnabled {
                stateMachine.reset()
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
        installWorkspaceObserver()
    }

    deinit {
        stop()
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    @discardableResult
    public func start() -> Bool {
        assert(Thread.isMainThread, "ForceClickEventTap.start() must be called on the main thread.")
        if isRunning {
            return true
        }

        frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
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

    private func installWorkspaceObserver() {
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.frontmostBundleIdentifier = app?.bundleIdentifier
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

        let decision = stateMachine.process(
            event: inputEvent,
            configuration: configuration,
            frontmostBundleIdentifier: frontmostBundleIdentifier
        )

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
            return .leftMouseDown(
                location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                timestamp: timestamp
            )

        case .leftMouseDragged:
            let loc = event.location
            return .leftMouseDragged(
                location: PointerPoint(x: Double(loc.x), y: Double(loc.y)),
                timestamp: timestamp
            )

        case .leftMouseUp:
            let loc = event.location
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
                let loc = CGEvent(source: nil)?.location ?? event.location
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
