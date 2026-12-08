import CoreGraphics
import Foundation
import OrviosCore

/// Keyboard commands emitted by `WindowSwitcherEventTap` while the switcher HUD is open.
public enum WindowSwitcherKeyCommand: Equatable, Sendable {
    case cycleNext
    case cyclePrevious
    case moveLeft
    case moveRight
    case moveUp
    case moveDown
    case confirm
    case cancel
    case performAction(WindowSwitcherAction)
}

/// Self-healing `CGEventTap` intercepting the Window Switcher trigger shortcut (`⌥Tab` by default)
/// and driving keyboard navigation / quick actions / modifier-release confirmation while the HUD is open.
@MainActor
public final class WindowSwitcherEventTap {
    public var configuration: WindowSwitcherConfiguration {
        didSet {
            if !configuration.isEnabled && isSwitcherOpen {
                isSwitcherOpen = false
                confirmOnModifierRelease = false
            }
        }
    }

    public var isSwitcherOpen: Bool = false
    public var confirmOnModifierRelease: Bool = false

    public var onTapRunningChanged: ((Bool) -> Void)?
    public var onTrigger: ((Bool) -> Void)?
    public var onKeyCommand: ((WindowSwitcherKeyCommand) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    private nonisolated(unsafe) var eventTap: CFMachPort?
    private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?

    public init(configuration: WindowSwitcherConfiguration) {
        self.configuration = configuration
    }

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
        if isRunning {
            return true
        }

        let mask: CGEventMask =
            (1 << UInt64(CGEventType.keyDown.rawValue)) |
            (1 << UInt64(CGEventType.flagsChanged.rawValue))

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
        isSwitcherOpen = false
        confirmOnModifierRelease = false
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        isRunning = false
    }

    // MARK: - Event Handling

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                if !CGEvent.tapIsEnabled(tap: tap) {
                    let wasOpen = isSwitcherOpen
                    stop()
                    if wasOpen {
                        onKeyCommand?(.cancel)
                    }
                    return Unmanaged.passUnretained(event)
                }
            }
            if isSwitcherOpen {
                onKeyCommand?(.cancel)
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == OrviosSyntheticEvent.tag {
            return Unmanaged.passUnretained(event)
        }

        guard configuration.isEnabled || isSwitcherOpen else {
            return Unmanaged.passUnretained(event)
        }

        let modifiers = Self.modifiers(from: event.flags)

        switch type {
        case .flagsChanged:
            if isSwitcherOpen && confirmOnModifierRelease {
                if WindowSwitcherEngine.areHoldModifiersReleased(
                    currentModifiers: modifiers,
                    trigger: configuration.triggerShortcut
                ) {
                    onKeyCommand?(.confirm)
                }
            }
            // Never swallow modifier transitions so macOS modifier key state remains consistent.
            return Unmanaged.passUnretained(event)

        case .keyDown:
            let rawKeyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard rawKeyCode >= 0 else {
                return Unmanaged.passUnretained(event)
            }
            let keyCode = UInt32(rawKeyCode)
            let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

            if !isSwitcherOpen {
                let triggerMatch = WindowSwitcherEngine.matchTrigger(
                    keyCode: keyCode,
                    modifiers: modifiers,
                    trigger: configuration.triggerShortcut
                )
                if triggerMatch.matched {
                    let reverse = triggerMatch.reverse
                    Task { @MainActor [weak self] in
                        self?.onTrigger?(reverse)
                    }
                    return nil
                }
                return Unmanaged.passUnretained(event)
            }

            // Switcher HUD is currently open: handle trigger cycling, arrows, and quick actions.
            let triggerMatch = WindowSwitcherEngine.matchTrigger(
                keyCode: keyCode,
                modifiers: modifiers,
                trigger: configuration.triggerShortcut
            )
            if triggerMatch.matched {
                onKeyCommand?(triggerMatch.reverse ? .cyclePrevious : .cycleNext)
                return nil
            }

            // Allow bare Tab / Shift+Tab cycling when opened manually from the popover.
            if !confirmOnModifierRelease && keyCode == 48 {
                if modifiers.isEmpty {
                    onKeyCommand?(.cycleNext)
                    return nil
                }
                if modifiers == .shift {
                    onKeyCommand?(.cyclePrevious)
                    return nil
                }
            }

            switch keyCode {
            case 53: // Escape
                onKeyCommand?(.cancel)
            case 36, 76, 49: // Return, Keypad Enter, Space
                if !isAutoRepeat {
                    onKeyCommand?(.confirm)
                }
            case 123: // Left Arrow
                onKeyCommand?(.moveLeft)
            case 124: // Right Arrow
                onKeyCommand?(.moveRight)
            case 126: // Up Arrow
                onKeyCommand?(.moveUp)
            case 125: // Down Arrow
                onKeyCommand?(.moveDown)
            case 13: // W — Close window
                if !isAutoRepeat {
                    onKeyCommand?(.performAction(.close))
                }
            case 46: // M — Minimize window
                if !isAutoRepeat {
                    onKeyCommand?(.performAction(.minimize))
                }
            case 4: // H — Hide app
                if !isAutoRepeat {
                    onKeyCommand?(.performAction(.hideApp))
                }
            case 12: // Q — Quit app
                if !isAutoRepeat {
                    onKeyCommand?(.performAction(.quitApp))
                }
            default:
                break
            }

            // Swallow keystrokes while the HUD is open so background apps are not affected.
            return nil

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    static func modifiers(from flags: CGEventFlags) -> GlobalHotkey.Modifiers {
        var result: GlobalHotkey.Modifiers = []
        if flags.contains(.maskCommand)   { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl)   { result.insert(.control) }
        if flags.contains(.maskShift)     { result.insert(.shift) }
        return result
    }

    private nonisolated static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let tap = Unmanaged<WindowSwitcherEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        return MainActor.assumeIsolated {
            tap.handleEvent(type: type, event: event)
        }
    }
}
