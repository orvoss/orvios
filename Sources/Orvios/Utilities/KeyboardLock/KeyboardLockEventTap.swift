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
        var eventTap: CFMachPort?
        var runLoopSource: CFRunLoopSource?
        var isRunning: Bool = false
        var onBlockedKeystroke: (@Sendable () -> Void)?
        var onToggleHotkeyPressed: (@Sendable () -> Void)?
        var onTapRunningChanged: (@Sendable (Bool) -> Void)?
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
        onBlockedKeystroke: (@Sendable () -> Void)?,
        onToggleHotkeyPressed: (@Sendable () -> Void)?,
        onTapRunningChanged: (@Sendable (Bool) -> Void)?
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
        toggleHotkey: GlobalHotkey?
    ) {
        withLock {
            state.isLocked = isLocked
            state.scope = scope
            state.hardwareSnapshot = hardwareSnapshot
            state.toggleHotkey = toggleHotkey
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
        }
    }

    @discardableResult
    public func start() -> Bool {
        let alreadyRunning = withLock { state.isRunning }
        if alreadyRunning {
            return true
        }

        let mask: CGEventMask =
            (CGEventMask(1) << UInt64(CGEventType.keyDown.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.keyUp.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.flagsChanged.rawValue)) |
            (CGEventMask(1) << UInt64(Self.nxSysDefinedRawValue))

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.eventTapCallback,
            userInfo: userInfo
        ) else {
            let callback = withLock { () -> (@Sendable (Bool) -> Void)? in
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
            let callback = withLock { () -> (@Sendable (Bool) -> Void)? in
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

        let callback = withLock { () -> (@Sendable (Bool) -> Void)? in
            state.eventTap = tap
            state.runLoopSource = source
            state.isRunning = true
            return state.onTapRunningChanged
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        if let callback {
            Task { @MainActor in
                callback(true)
            }
        }
        return true
    }

    public func stop() {
        let teardown: (source: CFRunLoopSource?, tap: CFMachPort?, wasRunning: Bool, callback: (@Sendable (Bool) -> Void)?) = withLock {
            let s = state.runLoopSource
            let t = state.eventTap
            let running = state.isRunning
            let cb = state.onTapRunningChanged
            state.runLoopSource = nil
            state.eventTap = nil
            state.isRunning = false
            state.isLocked = false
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
                CGEvent.tapEnable(tap: tapToReenable, enable: true)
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
            onBlockedKeystroke: (@Sendable () -> Void)?,
            onToggleHotkeyPressed: (@Sendable () -> Void)?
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

        if Self.shouldCountAsBlockedKeystroke(type: type, event: event),
           let onBlocked = snapshot.onBlockedKeystroke {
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
            let modifierMask: CGEventFlags = [
                .maskAlphaShift,
                .maskShift,
                .maskControl,
                .maskAlternate,
                .maskCommand,
                .maskSecondaryFn
            ]
            return !event.flags.intersection(modifierMask).isEmpty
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
