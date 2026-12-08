import AppKit
import CoreGraphics
import Foundation
import OrviosCore

/// Self-healing `CGEventTap` that blocks keyboard and system media key events (`keyDown`, `keyUp`,
/// `flagsChanged`, and `NX_SYSDEFINED` aux control keys) while leaving mouse, trackpad, and pointer
/// events completely untouched.
///
/// The tap is only active during an active lock session and is unconditionally torn down on unlock
/// or shutdown, ensuring zero idle overhead. All shared mutable state is protected by an `NSLock`
/// so the `nonisolated` `CGEventTapCallBack` is strictly thread-safe.
public final class KeyboardLockEventTap: @unchecked Sendable {
    /// macOS `NX_SYSDEFINED` raw event type value (`14`).
    public static let nxSysDefinedRawValue: UInt32 = 14
    /// `NSEvent.EventSubtype` raw value for `NX_SUBTYPE_AUX_CONTROL_BUTTONS` (volume/brightness/media keys).
    private static let auxControlButtonsSubtype: Int16 = 8

    private struct LockedState {
        var isLocked: Bool = false
        var scope: KeyboardLockScope = .allKeyboards
        var hardwareSnapshot: KeyboardHardwareSnapshot = KeyboardHardwareSnapshot(
            hasBuiltInKeyboard: true,
            hasExternalKeyboard: false
        )
        var toggleHotkey: GlobalHotkey?
        var releaseTracker = KeyboardLockInputReleaseTracker()
        var eventTap: CFMachPort?
        var runLoopSource: CFRunLoopSource?
        var isRunning: Bool = false
        var onBlockedKeystroke: (@MainActor @Sendable () -> Void)?
        var onToggleHotkeyPressed: (@MainActor @Sendable () -> Void)?
        var onTapRunningChanged: (@MainActor @Sendable (Bool) -> Void)?
    }

    private let lock = NSLock()
    private var state = LockedState()

    public var isRunning: Bool {
        withLock { state.isRunning }
    }

    public init() {}

    deinit {
        let (source, tap): (CFRunLoopSource?, CFMachPort?) = withLock {
            let s = state.runLoopSource
            let t = state.eventTap
            state.runLoopSource = nil
            state.eventTap = nil
            state.isRunning = false
            state.isLocked = false
            return (s, t)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
    }

    public func setCallbacks(
        onBlockedKeystroke: (@MainActor @Sendable () -> Void)?,
        onToggleHotkeyPressed: (@MainActor @Sendable () -> Void)?,
        onTapRunningChanged: (@MainActor @Sendable (Bool) -> Void)?
    ) {
        withLock {
            state.onBlockedKeystroke = onBlockedKeystroke
            state.onToggleHotkeyPressed = onToggleHotkeyPressed
            state.onTapRunningChanged = onTapRunningChanged
        }
    }

    public func configure(
        isLocked: Bool,
        scope: KeyboardLockScope,
        hardwareSnapshot: KeyboardHardwareSnapshot,
        toggleHotkey: GlobalHotkey?,
        lockedViaHotkey: Bool = false
    ) {
        let initialModifiers: KeyboardLockModifierFlags
        var initialHeldKeyCodes: Set<UInt32> = []
        if isLocked {
            let liveFlags = CGEventSource.flagsState(.combinedSessionState)
            initialModifiers = Self.lockModifierFlags(from: liveFlags)
            if let toggleHotkey {
                let hotkeyKeyCode = CGKeyCode(truncatingIfNeeded: toggleHotkey.keyCode)
                if lockedViaHotkey || CGEventSource.keyState(.combinedSessionState, key: hotkeyKeyCode) {
                    initialHeldKeyCodes.insert(toggleHotkey.keyCode)
                }
            }
        } else {
            initialModifiers = []
        }

        withLock {
            state.isLocked = isLocked
            state.scope = scope
            state.hardwareSnapshot = hardwareSnapshot
            state.toggleHotkey = toggleHotkey
            state.releaseTracker.reset(
                initialModifiers: initialModifiers,
                initialHeldKeyCodes: initialHeldKeyCodes
            )
        }
    }

    public func updateScope(_ scope: KeyboardLockScope, toggleHotkey: GlobalHotkey?) {
        withLock {
            state.scope = scope
            state.toggleHotkey = toggleHotkey
        }
    }

    public func setLocked(_ locked: Bool) {
        withLock {
            state.isLocked = locked
            if !locked {
                state.releaseTracker.reset()
            }
        }
    }

    @discardableResult
    public func start() -> Bool {
        let existingTap: CFMachPort? = withLock {
            state.isRunning ? state.eventTap : nil
        }
        if let existingTap {
            if CGEvent.tapIsEnabled(tap: existingTap) {
                return true
            }
            CGEvent.tapEnable(tap: existingTap, enable: true)
            if CGEvent.tapIsEnabled(tap: existingTap) {
                return true
            }
            stop()
        }

        let mask: CGEventMask =
            (CGEventMask(1) << UInt64(CGEventType.keyDown.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.keyUp.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.flagsChanged.rawValue)) |
            (CGEventMask(1) << UInt64(Self.nxSysDefinedRawValue))

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        // Install at `.tailAppendEventTap` so `HyperKeyEventTap` (`.headInsertEventTap`)
        // transforms F18 → Hyper modifiers before KeyboardLock evaluates the unlock shortcut.
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.eventTapCallback,
            userInfo: userInfo
        ) else {
            let callback = withLock { () -> (@MainActor @Sendable (Bool) -> Void)? in
                state.isRunning = false
                return state.onTapRunningChanged
            }
            if let callback {
                Task { @MainActor in
                    callback(false)
                }
            }
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            let callback = withLock { () -> (@MainActor @Sendable (Bool) -> Void)? in
                state.isRunning = false
                return state.onTapRunningChanged
            }
            if let callback {
                Task { @MainActor in
                    callback(false)
                }
            }
            return false
        }

        let callback = withLock { () -> (@MainActor @Sendable (Bool) -> Void)? in
            state.eventTap = tap
            state.runLoopSource = source
            state.isRunning = true
            return state.onTapRunningChanged
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        guard CGEvent.tapIsEnabled(tap: tap) else {
            stop()
            return false
        }

        if let callback {
            Task { @MainActor in
                callback(true)
            }
        }
        return true
    }

    public func stop() {
        let teardown: (source: CFRunLoopSource?, tap: CFMachPort?, wasRunning: Bool, callback: (@MainActor @Sendable (Bool) -> Void)?) = withLock {
            let s = state.runLoopSource
            let t = state.eventTap
            let running = state.isRunning
            let cb = state.onTapRunningChanged
            state.runLoopSource = nil
            state.eventTap = nil
            state.isRunning = false
            state.isLocked = false
            state.releaseTracker.reset()
            return (s, t, running, cb)
        }

        if let source = teardown.source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = teardown.tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }

        if teardown.wasRunning, let callback = teardown.callback {
            Task { @MainActor in
                callback(false)
            }
        }
    }

    // MARK: - Event Handling

    private nonisolated func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let tapToReenable: CFMachPort? = withLock {
                state.isRunning ? state.eventTap : nil
            }
            if let tapToReenable {
                if type == .tapDisabledByUserInput && CGEvent.tapIsEnabled(tap: tapToReenable) {
                    return Unmanaged.passUnretained(event)
                }
                CGEvent.tapEnable(tap: tapToReenable, enable: true)
                if !CGEvent.tapIsEnabled(tap: tapToReenable) {
                    Task { @MainActor [weak self] in
                        self?.stop()
                    }
                } else {
                    let liveModifiers = Self.lockModifierFlags(from: CGEventSource.flagsState(.combinedSessionState))
                    withLock {
                        state.releaseTracker.reset(initialModifiers: liveModifiers)
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == OrviosSyntheticEvent.tag {
            return Unmanaged.passUnretained(event)
        }

        let eventKind = Self.classifyEvent(type: type, event: event)
        guard eventKind != .mouseOrOther else {
            return Unmanaged.passUnretained(event)
        }

        let snapshot: (
            isLocked: Bool,
            scope: KeyboardLockScope,
            hardware: KeyboardHardwareSnapshot,
            toggleHotkey: GlobalHotkey?,
            onBlockedKeystroke: (@MainActor @Sendable () -> Void)?,
            onToggleHotkeyPressed: (@MainActor @Sendable () -> Void)?
        ) = withLock {
            (
                state.isLocked,
                state.scope,
                state.hardwareSnapshot,
                state.toggleHotkey,
                state.onBlockedKeystroke,
                state.onToggleHotkeyPressed
            )
        }

        guard snapshot.isLocked else {
            return Unmanaged.passUnretained(event)
        }

        // Allow keys and modifiers that were already held when locking via the Global Toggle Shortcut
        // to finish releasing cleanly so macOS never ends up with stuck keys or modifiers.
        if type == .keyUp {
            let keyCode = UInt32(clamping: event.getIntegerValueField(.keyboardEventKeycode))
            let isPendingRelease = withLock {
                state.releaseTracker.consumePendingKeyUpIfNeeded(keyCode: keyCode)
            }
            if isPendingRelease {
                return Unmanaged.passUnretained(event)
            }
        }

        var flagsEvaluation: KeyboardLockFlagsEvaluation?
        if type == .flagsChanged {
            let currentMods = Self.lockModifierFlags(from: event.flags)
            let evaluation = withLock {
                state.releaseTracker.evaluateFlagsChanged(currentModifiers: currentMods)
            }
            if evaluation.shouldPassThroughRelease {
                return Unmanaged.passUnretained(event)
            }
            flagsEvaluation = evaluation
        }

        // Allow the user's explicitly configured global toggle shortcut to unlock cleanly
        // without ever leaking the keystroke to the frontmost application.
        if type == .keyDown,
           event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
           let configuredHotkey = snapshot.toggleHotkey {
            let keyCode = UInt32(clamping: event.getIntegerValueField(.keyboardEventKeycode))
            let modifiers = Self.globalModifiers(from: event.flags)
            if KeyboardLockStateMachine.matchesToggleHotkey(
                keyCode: keyCode,
                modifiers: modifiers,
                configuredHotkey: configuredHotkey
            ) {
                if let onToggle = snapshot.onToggleHotkeyPressed {
                    Task { @MainActor in
                        onToggle()
                    }
                }
                return nil
            }
        }

        let keyboardTypeID = event.getIntegerValueField(.keyboardEventKeyboardType)
        let isBuiltIn = snapshot.hardware.classifyIsBuiltIn(
            keyboardTypeID: keyboardTypeID,
            eventKind: eventKind
        )

        let shouldBlock = KeyboardLockStateMachine.shouldBlockEventWhenLocked(
            kind: eventKind,
            scope: snapshot.scope,
            keyboardIsBuiltIn: isBuiltIn
        )

        guard shouldBlock else {
            return Unmanaged.passUnretained(event)
        }

        let shouldCount: Bool
        if let flagsEvaluation {
            shouldCount = flagsEvaluation.shouldCountAsBlockedPress
        } else {
            shouldCount = Self.shouldCountAsBlockedKeystroke(type: type, event: event)
        }

        if shouldCount, let onBlocked = snapshot.onBlockedKeystroke {
            Task { @MainActor in
                onBlocked()
            }
        }

        return nil
    }

    private nonisolated static func classifyEvent(type: CGEventType, event: CGEvent) -> KeyboardLockEventKind {
        switch type {
        case .keyDown:
            return .keyDown
        case .keyUp:
            return .keyUp
        case .flagsChanged:
            return .flagsChanged
        default:
            if type.rawValue == nxSysDefinedRawValue {
                // Only intercept aux control button events (volume, brightness, playback, backlight, eject),
                // leaving mouse aux buttons (subtype 7) and internal WindowServer system events untouched.
                if let nsEvent = NSEvent(cgEvent: event),
                   nsEvent.subtype.rawValue == auxControlButtonsSubtype {
                    return .systemDefined
                }
            }
            return .mouseOrOther
        }
    }

    private nonisolated static func shouldCountAsBlockedKeystroke(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .keyDown:
            return event.getIntegerValueField(.keyboardEventAutorepeat) == 0
        case .keyUp:
            return false
        case .flagsChanged:
            return false
        default:
            if type.rawValue == nxSysDefinedRawValue,
               let nsEvent = NSEvent(cgEvent: event),
               nsEvent.subtype.rawValue == auxControlButtonsSubtype {
                let data1 = nsEvent.data1
                let keyFlags = data1 & 0x0000FFFF
                let keyState = (keyFlags & 0xFF00) >> 8
                return keyState == 0x0A
            }
            return false
        }
    }

    private nonisolated static func lockModifierFlags(from flags: CGEventFlags) -> KeyboardLockModifierFlags {
        var result: KeyboardLockModifierFlags = []
        if flags.contains(.maskAlphaShift)  { result.insert(.capsLock) }
        if flags.contains(.maskShift)       { result.insert(.shift) }
        if flags.contains(.maskControl)     { result.insert(.control) }
        if flags.contains(.maskAlternate)   { result.insert(.option) }
        if flags.contains(.maskCommand)     { result.insert(.command) }
        if flags.contains(.maskSecondaryFn) { result.insert(.fn) }
        return result
    }

    private nonisolated static func globalModifiers(from flags: CGEventFlags) -> GlobalHotkey.Modifiers {
        var result: GlobalHotkey.Modifiers = []
        if flags.contains(.maskCommand)   { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl)   { result.insert(.control) }
        if flags.contains(.maskShift)     { result.insert(.shift) }
        return result
    }

    private nonisolated func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private nonisolated static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let tap = Unmanaged<KeyboardLockEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        return tap.handleEvent(type: type, event: event)
    }
}
