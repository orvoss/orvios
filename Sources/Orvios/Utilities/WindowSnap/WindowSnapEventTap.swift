import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import OrviosCore

/// Self-healing `CGEventTap` powering EasyMove+Resize modifier window dragging/resizing
/// and optional drag-to-edge snapping. Listens ONLY to mouse button/drag events (never `mouseMoved`).
@MainActor
public final class WindowSnapEventTap {
    private enum ResizeButton {
        case left
        case right
    }

    private enum ActiveGesture {
        case modifierMove(window: AXUIElement, initialPointer: WindowPoint, initialFrame: WindowRect)
        case modifierResize(
            window: AXUIElement,
            button: ResizeButton,
            anchor: ResizeAnchor,
            initialPointer: WindowPoint,
            initialFrame: WindowRect,
            enhancedUIApp: AXUIElement?
        )
        case pendingWindowDrag(startPointer: WindowPoint)
        case watchingWindowDrag(
            window: AXUIElement,
            pid: pid_t,
            bundleID: String?,
            initialFrame: WindowRect,
            didMoveWindow: Bool,
            stationaryChecks: Int,
            activeZone: WindowSnapAction?,
            activeTargetRect: WindowRect?
        )
    }

    public var configuration: WindowSnapConfiguration {
        didSet {
            if !configuration.isEnabled {
                cancelActiveGesture()
            }
        }
    }

    public var onTapRunningChanged: ((Bool) -> Void)?
    public var onEdgePreviewChanged: ((WindowRect?, Double) -> Void)?
    public var onEdgeSnapCommitted: ((AXUIElement, pid_t, WindowSnapAction, WindowRect, WindowRect) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    private let windowController: AccessibilityWindowController
    private nonisolated(unsafe) var eventTap: CFMachPort?
    private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?
    private var activeGesture: ActiveGesture?
    private var lastEdgeCheckUptime: Double = 0
    private var lastResizeUpdateUptime: Double = 0

    public init(configuration: WindowSnapConfiguration, windowController: AccessibilityWindowController) {
        self.configuration = configuration
        self.windowController = windowController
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
            (1 << UInt64(CGEventType.leftMouseDown.rawValue)) |
            (1 << UInt64(CGEventType.leftMouseUp.rawValue)) |
            (1 << UInt64(CGEventType.leftMouseDragged.rawValue)) |
            (1 << UInt64(CGEventType.rightMouseDown.rawValue)) |
            (1 << UInt64(CGEventType.rightMouseUp.rawValue)) |
            (1 << UInt64(CGEventType.rightMouseDragged.rawValue))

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
        cancelActiveGesture()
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
                    stop()
                    return Unmanaged.passUnretained(event)
                }
            }
            cancelActiveGesture()
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == OrviosSyntheticEvent.tag {
            return Unmanaged.passUnretained(event)
        }

        guard configuration.isEnabled else {
            return Unmanaged.passUnretained(event)
        }

        let location = event.location
        let pointer = WindowPoint(x: Double(location.x), y: Double(location.y))
        let modifiers = Self.modifiers(from: event.flags)

        switch type {
        case .leftMouseDown:
            if case .modifierResize(_, .right, _, _, _, _) = activeGesture {
                return Unmanaged.passUnretained(event)
            }
            if configuration.modifierResizeEnabled, isLeftResizeChord(modifiers) {
                if beginModifierResize(at: location, pointer: pointer, button: .left) {
                    return nil
                }
            } else if configuration.modifierMoveEnabled, modifiers == configuration.dragModifierPreset.modifiers {
                if beginModifierMove(at: location, pointer: pointer) {
                    return nil
                }
            } else if configuration.dragToEdgeEnabled, modifiers.isEmpty {
                cancelActiveGesture()
                activeGesture = .pendingWindowDrag(startPointer: pointer)
                lastEdgeCheckUptime = 0
            }
            return Unmanaged.passUnretained(event)

        case .rightMouseDown:
            if case .modifierMove = activeGesture {
                return Unmanaged.passUnretained(event)
            }
            if case .modifierResize(_, .left, _, _, _, _) = activeGesture {
                return Unmanaged.passUnretained(event)
            }
            if configuration.modifierResizeEnabled, isRightResizeChord(modifiers) {
                if beginModifierResize(at: location, pointer: pointer, button: .right) {
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDragged:
            switch activeGesture {
            case .modifierMove(let window, let initialPointer, let initialFrame):
                let dx = pointer.x - initialPointer.x
                let dy = pointer.y - initialPointer.y
                _ = windowController.setOrigin(
                    WindowPoint(x: initialFrame.x + dx, y: initialFrame.y + dy),
                    on: window
                )
                return nil

            case .modifierResize(let window, .left, let anchor, let initialPointer, let initialFrame, _):
                applyModifierResize(
                    window: window,
                    anchor: anchor,
                    initialPointer: initialPointer,
                    initialFrame: initialFrame,
                    pointer: pointer,
                    force: false
                )
                return nil

            case .modifierResize(_, .right, _, _, _, _):
                return Unmanaged.passUnretained(event)

            case .pendingWindowDrag(let startPointer):
                if abs(pointer.x - startPointer.x) > 4 || abs(pointer.y - startPointer.y) > 4 {
                    resolveWindowForDrag()
                }
                return Unmanaged.passUnretained(event)

            case .watchingWindowDrag:
                updateWindowDragEdgeSnap(pointer: pointer)
                return Unmanaged.passUnretained(event)

            case nil:
                return Unmanaged.passUnretained(event)
            }

        case .rightMouseDragged:
            if case .modifierResize(let window, .right, let anchor, let initialPointer, let initialFrame, _) = activeGesture {
                applyModifierResize(
                    window: window,
                    anchor: anchor,
                    initialPointer: initialPointer,
                    initialFrame: initialFrame,
                    pointer: pointer,
                    force: false
                )
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp:
            switch activeGesture {
            case .modifierMove:
                activeGesture = nil
                return nil

            case .modifierResize(let window, .left, let anchor, let initialPointer, let initialFrame, let enhancedUIApp):
                applyModifierResize(
                    window: window,
                    anchor: anchor,
                    initialPointer: initialPointer,
                    initialFrame: initialFrame,
                    pointer: pointer,
                    force: true
                )
                if let enhancedUIApp {
                    windowController.restoreEnhancedUI(on: enhancedUIApp)
                }
                activeGesture = nil
                return nil

            case .modifierResize(_, .right, _, _, _, _):
                return Unmanaged.passUnretained(event)

            case .pendingWindowDrag:
                activeGesture = nil
                return Unmanaged.passUnretained(event)

            case .watchingWindowDrag(let window, let pid, _, let initialFrame, let didMove, _, let zone, let targetRect):
                activeGesture = nil
                onEdgePreviewChanged?(nil, windowController.primaryScreenHeight())
                if didMove, let zone, let targetRect {
                    onEdgeSnapCommitted?(window, pid, zone, initialFrame, targetRect)
                }
                return Unmanaged.passUnretained(event)

            case nil:
                return Unmanaged.passUnretained(event)
            }

        case .rightMouseUp:
            if case .modifierResize(let window, .right, let anchor, let initialPointer, let initialFrame, let enhancedUIApp) = activeGesture {
                applyModifierResize(
                    window: window,
                    anchor: anchor,
                    initialPointer: initialPointer,
                    initialFrame: initialFrame,
                    pointer: pointer,
                    force: true
                )
                if let enhancedUIApp {
                    windowController.restoreEnhancedUI(on: enhancedUIApp)
                }
                activeGesture = nil
                return nil
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func beginModifierMove(at cgPoint: CGPoint, pointer: WindowPoint) -> Bool {
        guard let hit = windowController.windowUnderCursor(at: cgPoint),
              !configuration.isExcluded(bundleIdentifier: hit.bundleID),
              hit.bundleID != Bundle.main.bundleIdentifier,
              !windowController.isFullScreen(hit.window),
              let currentFrame = windowController.frame(of: hit.window)
        else {
            return false
        }
        cancelActiveGesture()
        activeGesture = .modifierMove(window: hit.window, initialPointer: pointer, initialFrame: currentFrame)
        return true
    }

    private func beginModifierResize(at cgPoint: CGPoint, pointer: WindowPoint, button: ResizeButton) -> Bool {
        guard let hit = windowController.windowUnderCursor(at: cgPoint),
              !configuration.isExcluded(bundleIdentifier: hit.bundleID),
              hit.bundleID != Bundle.main.bundleIdentifier,
              !windowController.isFullScreen(hit.window),
              let currentFrame = windowController.frame(of: hit.window)
        else {
            return false
        }
        cancelActiveGesture()
        let anchor = WindowSnapLayoutEngine.resizeAnchor(pointer: pointer, windowFrame: currentFrame)
        let enhancedUIApp = windowController.disableEnhancedUIIfNeeded(for: hit.window)
        lastResizeUpdateUptime = 0
        activeGesture = .modifierResize(
            window: hit.window,
            button: button,
            anchor: anchor,
            initialPointer: pointer,
            initialFrame: currentFrame,
            enhancedUIApp: enhancedUIApp
        )
        return true
    }

    private func applyModifierResize(
        window: AXUIElement,
        anchor: ResizeAnchor,
        initialPointer: WindowPoint,
        initialFrame: WindowRect,
        pointer: WindowPoint,
        force: Bool
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        if !force && (now - lastResizeUpdateUptime) < 0.016 {
            return
        }
        lastResizeUpdateUptime = now

        let dx = pointer.x - initialPointer.x
        let dy = pointer.y - initialPointer.y
        let nextFrame = WindowSnapLayoutEngine.resizedFrame(
            initialFrame: initialFrame,
            anchor: anchor,
            deltaX: dx,
            deltaY: dy
        )
        _ = windowController.setFrame(nextFrame, on: window, manageEnhancedUI: false)
    }

    private func resolveWindowForDrag() {
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              !frontApp.isTerminated,
              frontApp.bundleIdentifier != Bundle.main.bundleIdentifier,
              !configuration.isExcluded(bundleIdentifier: frontApp.bundleIdentifier),
              let window = windowController.focusedWindow(for: frontApp.processIdentifier),
              !windowController.isFullScreen(window),
              let initialFrame = windowController.frame(of: window)
        else {
            activeGesture = nil
            return
        }

        lastEdgeCheckUptime = ProcessInfo.processInfo.systemUptime
        activeGesture = .watchingWindowDrag(
            window: window,
            pid: frontApp.processIdentifier,
            bundleID: frontApp.bundleIdentifier,
            initialFrame: initialFrame,
            didMoveWindow: false,
            stationaryChecks: 0,
            activeZone: nil,
            activeTargetRect: nil
        )
    }

    private func updateWindowDragEdgeSnap(pointer: WindowPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastEdgeCheckUptime >= 0.025 else { return }
        lastEdgeCheckUptime = now

        guard case .watchingWindowDrag(
            let window,
            let pid,
            let bundleID,
            let initialFrame,
            var didMove,
            var stationaryChecks,
            let prevZone,
            _
        ) = activeGesture else {
            return
        }

        guard let liveFrame = windowController.frame(of: window) else {
            cancelActiveGesture()
            return
        }

        if !didMove {
            let movedX = abs(liveFrame.x - initialFrame.x)
            let movedY = abs(liveFrame.y - initialFrame.y)
            let resizedW = abs(liveFrame.width - initialFrame.width)
            let resizedH = abs(liveFrame.height - initialFrame.height)

            if resizedW >= 2 || resizedH >= 2 {
                // User is manually resizing a window border; stop polling for the rest of this drag.
                activeGesture = nil
                return
            }

            // Only activate edge snapping if the window's position moved without a manual border resize.
            if movedX > 4 || movedY > 4 {
                didMove = true
            } else {
                stationaryChecks += 1
                if stationaryChecks >= 3 {
                    // Window hasn't moved across multiple drag checks (likely text selection or canvas drag).
                    activeGesture = nil
                    return
                }
                activeGesture = .watchingWindowDrag(
                    window: window,
                    pid: pid,
                    bundleID: bundleID,
                    initialFrame: initialFrame,
                    didMoveWindow: false,
                    stationaryChecks: stationaryChecks,
                    activeZone: nil,
                    activeTargetRect: nil
                )
                return
            }
        }

        let displays = windowController.availableDisplays()
        guard let display = WindowSnapLayoutEngine.displayContaining(point: pointer, in: displays) else {
            return
        }

        let zone = WindowSnapLayoutEngine.edgeSnapZone(
            cursor: pointer,
            in: display,
            threshold: configuration.edgeSnapThreshold
        )

        var targetRect: WindowRect?
        if let zone {
            targetRect = WindowSnapLayoutEngine.targetFrame(
                for: zone,
                currentFrame: liveFrame,
                display: display,
                allDisplays: displays,
                windowGap: configuration.windowGap,
                screenEdgeGap: configuration.screenEdgeGap
            )
        }

        activeGesture = .watchingWindowDrag(
            window: window,
            pid: pid,
            bundleID: bundleID,
            initialFrame: initialFrame,
            didMoveWindow: didMove,
            stationaryChecks: stationaryChecks,
            activeZone: zone,
            activeTargetRect: targetRect
        )

        if zone != prevZone || targetRect == nil {
            let preview = configuration.showSnapPreviewOverlay ? targetRect : nil
            onEdgePreviewChanged?(preview, windowController.primaryScreenHeight())
        }
    }

    private func cancelActiveGesture() {
        let previous = activeGesture
        activeGesture = nil

        switch previous {
        case .modifierResize(_, _, _, _, _, let enhancedUIApp):
            if let enhancedUIApp {
                windowController.restoreEnhancedUI(on: enhancedUIApp)
            }
        case .watchingWindowDrag(_, _, _, _, _, _, let zone, _) where zone != nil:
            onEdgePreviewChanged?(nil, windowController.primaryScreenHeight())
        default:
            break
        }
    }

    private func isRightResizeChord(_ modifiers: GlobalHotkey.Modifiers) -> Bool {
        switch configuration.resizeTrigger {
        case .rightDragWithModifiers, .both:
            return modifiers == configuration.dragModifierPreset.modifiers
        case .leftDragWithShift:
            return false
        }
    }

    private func isLeftResizeChord(_ modifiers: GlobalHotkey.Modifiers) -> Bool {
        switch configuration.resizeTrigger {
        case .leftDragWithShift, .both:
            let base = configuration.dragModifierPreset.modifiers
            guard !base.contains(.shift) else { return false }
            return modifiers == base.union(.shift)
        case .rightDragWithModifiers:
            return false
        }
    }

    private static func modifiers(from flags: CGEventFlags) -> GlobalHotkey.Modifiers {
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
        let tap = Unmanaged<WindowSnapEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        return MainActor.assumeIsolated {
            tap.handleEvent(type: type, event: event)
        }
    }
}
