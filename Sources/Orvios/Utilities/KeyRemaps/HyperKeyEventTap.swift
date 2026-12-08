import CoreGraphics
import Foundation
import OrviosCore

/// Self-healing `CGEventTap` implementing the dual-role Hyper Key (`⌃⌥⇧⌘`) / Tap-for-Escape layer.
///
/// Caps Lock is remapped at the hardware HID layer to `F18` (`0x70000006D`, virtual keyCode `79`)
/// so macOS never toggles the Caps Lock LED. This tap intercepts `F18`, injects Hyper modifiers
/// onto chorded keystrokes, and emits a tagged synthetic Escape on quick tap when enabled.
@MainActor
public final class HyperKeyEventTap {
    private nonisolated static let hyperModifierFlags: CGEventFlags = [
        .maskControl,
        .maskAlternate,
        .maskShift,
        .maskCommand
    ]

    private nonisolated static let escapePreservedModifierMask: CGEventFlags = [
        .maskControl,
        .maskAlternate,
        .maskShift,
        .maskCommand,
        .maskSecondaryFn
    ]

    private final class LockedState: @unchecked Sendable {
        let lock = NSLock()
        var isActive: Bool = false
        var tapForEscapeEnabled: Bool
        var tapThresholdMs: Int
        var stateMachine: HyperKeyStateMachine
        var eventTap: CFMachPort?

        init(tapForEscapeEnabled: Bool, tapThresholdMs: Int) {
            self.tapForEscapeEnabled = tapForEscapeEnabled
            self.tapThresholdMs = tapThresholdMs
            self.stateMachine = HyperKeyStateMachine(
                triggerKeyCode: HIDKeyMappingCompiler.hyperTriggerCGKeyCode
            )
        }
    }

    public var onTapRunningChanged: ((Bool) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    private nonisolated let lockedState: LockedState
    private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?

    public init(
        tapForEscapeEnabled: Bool = true,
        tapThresholdMs: Int = KeyRemapsConfiguration.defaultHyperTapThresholdMs
    ) {
        self.lockedState = LockedState(
            tapForEscapeEnabled: tapForEscapeEnabled,
            tapThresholdMs: tapThresholdMs
        )
    }

    deinit {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        lockedState.lock.lock()
        let tap = lockedState.eventTap
        lockedState.eventTap = nil
        lockedState.isActive = false
        lockedState.stateMachine.reset()
        lockedState.lock.unlock()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
    }

    public func updateSettings(
        isActive: Bool,
        tapForEscapeEnabled: Bool,
        tapThresholdMs: Int
    ) {
        lockedState.lock.lock()
        lockedState.isActive = isActive
        lockedState.tapForEscapeEnabled = tapForEscapeEnabled
        lockedState.tapThresholdMs = tapThresholdMs
        if !isActive {
            lockedState.stateMachine.reset()
        }
        lockedState.lock.unlock()
    }

    /// Resets any in-flight Hyper Key hold state cleanly (e.g. when Keyboard Clean Lock engages or disengages).
    public func resetState() {
        lockedState.lock.lock()
        lockedState.stateMachine.reset()
        lockedState.lock.unlock()
    }

    /// Verifies the underlying `CGEventTap` Mach port is still enabled; attempts re-enable once,
    /// and stops the tap cleanly if macOS refuses to re-enable it.
    @discardableResult
    public func verifyTapHealth() -> Bool {
        lockedState.lock.lock()
        let tap = lockedState.eventTap
        lockedState.lock.unlock()

        guard isRunning, let tap else {
            if isRunning {
                stop()
            }
            return false
        }

        if CGEvent.tapIsEnabled(tap: tap) {
            return true
        }

        CGEvent.tapEnable(tap: tap, enable: true)
        if CGEvent.tapIsEnabled(tap: tap) {
            return true
        }

        stop()
        return false
    }

    @discardableResult
    public func start() -> Bool {
        if isRunning {
            if verifyTapHealth() {
                return true
            }
        }

        let mask: CGEventMask =
            (CGEventMask(1) << UInt64(CGEventType.keyDown.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.keyUp.rawValue))

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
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

        lockedState.lock.lock()
        lockedState.eventTap = tap
        lockedState.stateMachine.reset()
        lockedState.lock.unlock()

        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        guard CGEvent.tapIsEnabled(tap: tap) else {
            stop()
            return false
        }

        isRunning = true
        return true
    }

    public func stop() {
        lockedState.lock.lock()
        let tap = lockedState.eventTap
        lockedState.eventTap = nil
        lockedState.isActive = false
        lockedState.stateMachine.reset()
        lockedState.lock.unlock()

        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        isRunning = false
    }

    // MARK: - Nonisolated Thread-Safe Event Callback

    private nonisolated func handleEvent(
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lockedState.lock.lock()
            let tap = lockedState.eventTap
            lockedState.lock.unlock()

            if let tap {
                if type == .tapDisabledByUserInput && CGEvent.tapIsEnabled(tap: tap) {
                    return Unmanaged.passUnretained(event)
                }

                lockedState.lock.lock()
                lockedState.stateMachine.reset()
                lockedState.lock.unlock()

                CGEvent.tapEnable(tap: tap, enable: true)
                if !CGEvent.tapIsEnabled(tap: tap) {
                    Task { @MainActor [weak self] in
                        self?.stop()
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == OrviosSyntheticEvent.tag {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let timestamp = ProcessInfo.processInfo.systemUptime

        switch type {
        case .keyDown:
            lockedState.lock.lock()
            guard lockedState.isActive else {
                lockedState.stateMachine.reset()
                lockedState.lock.unlock()
                return Unmanaged.passUnretained(event)
            }
            let action = lockedState.stateMachine.handleKeyDown(
                keyCode: keyCode,
                isRepeat: isRepeat,
                timestamp: timestamp
            )
            lockedState.lock.unlock()

            switch action {
            case .passThrough:
                return Unmanaged.passUnretained(event)
            case .suppressTrigger:
                return nil
            case .injectHyperModifiers:
                event.flags = event.flags.union(Self.hyperModifierFlags)
                return Unmanaged.passUnretained(event)
            }

        case .keyUp:
            lockedState.lock.lock()
            guard lockedState.isActive else {
                lockedState.stateMachine.reset()
                lockedState.lock.unlock()
                return Unmanaged.passUnretained(event)
            }
            let tapForEscape = lockedState.tapForEscapeEnabled
            let thresholdMs = lockedState.tapThresholdMs
            let action = lockedState.stateMachine.handleKeyUp(
                keyCode: keyCode,
                timestamp: timestamp,
                tapForEscapeEnabled: tapForEscape,
                tapThresholdMs: thresholdMs
            )
            lockedState.lock.unlock()

            switch action {
            case .passThrough:
                return Unmanaged.passUnretained(event)
            case .injectHyperModifiers:
                event.flags = event.flags.union(Self.hyperModifierFlags)
                return Unmanaged.passUnretained(event)
            case .suppressTrigger:
                return nil
            case .suppressTriggerAndEmitEscape:
                let preservedFlags = event.flags.intersection(Self.escapePreservedModifierMask)
                Self.postSyntheticEscape(flags: preservedFlags)
                return nil
            }

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private nonisolated static func postSyntheticEscape(flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        let escapeKey = CGKeyCode(HIDKeyMappingCompiler.escapeCGKeyCode)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: escapeKey, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: escapeKey, keyDown: false)
        else {
            return
        }

        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.setIntegerValueField(.eventSourceUserData, value: OrviosSyntheticEvent.tag)
        keyUp.setIntegerValueField(.eventSourceUserData, value: OrviosSyntheticEvent.tag)

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    private nonisolated static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let tap = Unmanaged<HyperKeyEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        return tap.handleEvent(type: type, event: event)
    }
}
