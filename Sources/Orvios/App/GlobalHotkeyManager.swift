import AppKit
import Carbon
import Foundation
import OrviosCore

/// Registers a single Carbon global hotkey for toggling a utility from anywhere in macOS.
/// Does not require Accessibility permission and adds zero overhead to pointer events.
@MainActor
public final class GlobalHotkeyManager {
    private nonisolated static let signature: OSType = 0x4F525648 // "ORVH"
    private static var nextHotKeyID: UInt32 = 1

    public var onHotKeyPressed: (() -> Void)?

    private nonisolated let hotKeyID: UInt32
    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    private var registeredHotkey: GlobalHotkey?

    public init() {
        self.hotKeyID = Self.nextHotKeyID
        Self.nextHotKeyID &+= 1
        installEventHandler()
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    @discardableResult
    public func register(_ hotkey: GlobalHotkey?) -> Bool {
        if hotkey == registeredHotkey {
            return true
        }

        unregister()

        guard let hotkey, hotkey.isValidGlobalShortcut else {
            return true
        }

        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: hotKeyID)
        let status = RegisterEventHotKey(
            hotkey.keyCode,
            Self.carbonModifiers(from: hotkey.modifiers),
            id,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        guard status == noErr, let ref else {
            return false
        }

        hotKeyRef = ref
        registeredHotkey = hotkey
        return true
    }

    public func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        registeredHotkey = nil
    }

    private func installEventHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handler: EventHandlerRef?

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonCallback,
            1,
            &eventType,
            userData,
            &handler
        )

        if status == noErr {
            eventHandlerRef = handler
        }
    }

    private nonisolated static let carbonCallback: EventHandlerUPP = { _, eventRef, userData in
        guard let eventRef, let userData else {
            return OSStatus(eventNotHandledErr)
        }

        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            eventRef,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
        guard status == noErr,
              hotKeyID.signature == GlobalHotkeyManager.signature,
              hotKeyID.id == manager.hotKeyID
        else {
            return OSStatus(eventNotHandledErr)
        }

        Task { @MainActor in
            manager.onHotKeyPressed?()
        }
        return noErr
    }

    private static func carbonModifiers(from modifiers: GlobalHotkey.Modifiers) -> UInt32 {
        var result: UInt32 = 0
        if modifiers.contains(.command) { result |= UInt32(cmdKey) }
        if modifiers.contains(.option)  { result |= UInt32(optionKey) }
        if modifiers.contains(.control) { result |= UInt32(controlKey) }
        if modifiers.contains(.shift)   { result |= UInt32(shiftKey) }
        return result
    }
}

public extension GlobalHotkey.Modifiers {
    init(nsEventFlags flags: NSEvent.ModifierFlags) {
        var result: GlobalHotkey.Modifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option)  { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.shift)   { result.insert(.shift) }
        self = result
    }
}
