import AppKit
import CoreGraphics
import Foundation
import OrviosCore

/// Parsed macOS media key event from `NX_SYSDEFINED`.
public struct DisplayMediaKeyEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case brightnessUp
        case brightnessDown
        case volumeUp
        case volumeDown
        case volumeMute
    }

    public let kind: Kind
    public let fineStep: Bool

    public init(kind: Kind, fineStep: Bool) {
        self.kind = kind
        self.fineStep = fineStep
    }
}

/// Self-healing `CGEventTap` intercepting macOS `NX_SYSDEFINED` brightness and volume media keys
/// so external monitors respond natively to Apple keyboard brightness/volume keys.
@MainActor
public final class DisplayMediaKeyEventTap {
    private static let sysDefinedRawValue: UInt32 = 14 // NX_SYSDEFINED
    private static let auxControlButtonsSubtype: Int16 = 8

    // IOKit/hidsystem/ev_keymap.h NX_KEYTYPE_* constants
    private static let keySoundUp: Int = 0
    private static let keySoundDown: Int = 1
    private static let keyBrightnessUp: Int = 2
    private static let keyBrightnessDown: Int = 3
    private static let keyMute: Int = 7

    /// Return `true` from this callback if the event was handled for an external display (swallowing it),
    /// or `false` to pass it through to macOS natively (e.g. for the built-in display or AirPods).
    public var onMediaKey: ((DisplayMediaKeyEvent) -> Bool)?
    public var onTapRunningChanged: ((Bool) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    private nonisolated(unsafe) var eventTap: CFMachPort?
    private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?
    private var swallowedKeyCodes: Set<Int> = []

    public init() {}

    deinit {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
    }

    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }

        let mask: CGEventMask = (1 << UInt64(Self.sysDefinedRawValue))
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

        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isRunning = true
        return true
    }

    public func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        swallowedKeyCodes.removeAll()
        isRunning = false
    }

    // MARK: - Event Handling

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            swallowedKeyCodes.removeAll()
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == OrviosSyntheticEvent.tag {
            return Unmanaged.passUnretained(event)
        }

        guard type.rawValue == Self.sysDefinedRawValue,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == Self.auxControlButtonsSubtype
        else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let keyCode = (data1 & 0xFFFF0000) >> 16
        let keyFlags = data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isKeyDown = (keyState == 0x0A)
        let isKeyUp = (keyState == 0x0B)

        guard isKeyDown || isKeyUp else {
            return Unmanaged.passUnretained(event)
        }

        let kind: DisplayMediaKeyEvent.Kind
        switch keyCode {
        case Self.keyBrightnessUp:
            kind = .brightnessUp
        case Self.keyBrightnessDown:
            kind = .brightnessDown
        case Self.keySoundUp:
            kind = .volumeUp
        case Self.keySoundDown:
            kind = .volumeDown
        case Self.keyMute:
            kind = .volumeMute
        default:
            return Unmanaged.passUnretained(event)
        }

        let fineStep = event.flags.contains(.maskAlternate) && event.flags.contains(.maskShift)

        // Trigger action on keyDown (and key repeat), and swallow the matching keyUp
        // whenever keyDown was handled so macOS doesn't act on an orphaned release event.
        if isKeyDown {
            let handled = onMediaKey?(DisplayMediaKeyEvent(kind: kind, fineStep: fineStep)) ?? false
            if handled {
                swallowedKeyCodes.insert(keyCode)
                return nil
            } else {
                swallowedKeyCodes.remove(keyCode)
                return Unmanaged.passUnretained(event)
            }
        }

        if isKeyUp, swallowedKeyCodes.remove(keyCode) != nil {
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    private nonisolated static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let tap = Unmanaged<DisplayMediaKeyEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        return MainActor.assumeIsolated {
            tap.handleEvent(type: type, event: event)
        }
    }
}
