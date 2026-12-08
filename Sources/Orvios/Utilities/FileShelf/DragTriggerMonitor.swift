import AppKit
import Foundation
import OrviosCore

enum DragRevealTrigger: Equatable {
    case shake
    case modifier
    case edgeHover
}

/// Monitors active system drag operations to auto-reveal the File Shelf without requiring
/// Accessibility permission.
///
/// Combines `NSPasteboard(name: .drag).changeCount`, global mouse-drag / flags monitors,
/// and a lightweight tracking timer (which keeps gesture detection alive even while Finder's
/// nested Cocoa drag loop swallows global `leftMouseDragged` callbacks).
@MainActor
final class DragTriggerMonitor {
    var onRevealTriggered: ((NSPoint, DragRevealTrigger) -> Void)?
    var onDragSessionEndedAfterReveal: (() -> Void)?

    /// Set to `true` while a drag session originated from inside the File Shelf itself,
    /// preventing self-drag-out from re-triggering reveal.
    var isInternalDragActive: Bool = false

    private var configuration: FileShelfConfiguration
    private var shakeDetector = DragShakeDetector()

    private var isStarted: Bool = false
    private var isDragSessionActive: Bool = false
    private var hasTriggeredForCurrentDrag: Bool = false
    private var lastDragPasteboardChangeCount: Int = 0

    private nonisolated(unsafe) var globalEventMonitor: Any?
    private nonisolated(unsafe) var pollTimer: Timer?
    private var currentPollInterval: TimeInterval = 0

    private static let idlePollInterval: TimeInterval = 0.22
    private static let activeDragPollInterval: TimeInterval = 1.0 / 30.0

    init(configuration: FileShelfConfiguration) {
        self.configuration = configuration
    }

    deinit {
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
        }
        pollTimer?.invalidate()
    }

    func updateConfiguration(_ newConfiguration: FileShelfConfiguration) {
        configuration = newConfiguration
        if isStarted && (!configuration.isEnabled || !configuration.hasAnyDragTriggerEnabled) {
            stop()
        }
    }

    func start() {
        guard !isStarted, configuration.isEnabled, configuration.hasAnyDragTriggerEnabled else {
            return
        }
        isStarted = true
        lastDragPasteboardChangeCount = NSPasteboard(name: .drag).changeCount
        resetDragSession()

        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp, .flagsChanged]
        ) { [weak self] event in
            let eventType = event.type
            Task { @MainActor [weak self] in
                self?.handleGlobalEvent(type: eventType)
            }
        }

        scheduleTimer(interval: Self.idlePollInterval)
    }

    func stop() {
        isStarted = false
        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
        }
        pollTimer?.invalidate()
        pollTimer = nil
        currentPollInterval = 0
        resetDragSession()
    }

    // MARK: - Event Handling

    private func handleGlobalEvent(type: NSEvent.EventType) {
        guard isStarted, configuration.isEnabled else { return }

        switch type {
        case .leftMouseUp:
            endDragSession()
        case .leftMouseDragged, .flagsChanged:
            sampleDragState()
        default:
            break
        }
    }

    private func sampleDragState() {
        guard isStarted, configuration.isEnabled, configuration.hasAnyDragTriggerEnabled else {
            return
        }

        let leftButtonDown = (NSEvent.pressedMouseButtons & 1) != 0
        let dragPasteboardCount = NSPasteboard(name: .drag).changeCount

        if !leftButtonDown {
            if isDragSessionActive {
                endDragSession()
            }
            if dragPasteboardCount != lastDragPasteboardChangeCount {
                lastDragPasteboardChangeCount = dragPasteboardCount
            }
            return
        }

        if isInternalDragActive {
            if dragPasteboardCount != lastDragPasteboardChangeCount {
                lastDragPasteboardChangeCount = dragPasteboardCount
            }
            return
        }

        if !isDragSessionActive {
            // Confirm an actual drag-and-drop pasteboard payload started rather than a window drag or text selection.
            guard dragPasteboardCount != lastDragPasteboardChangeCount else { return }
            lastDragPasteboardChangeCount = dragPasteboardCount
            beginDragSession()
        }

        guard isDragSessionActive, !hasTriggeredForCurrentDrag else { return }

        let cursor = NSEvent.mouseLocation
        let flags = NSEvent.modifierFlags

        if let trigger = evaluateTriggers(cursor: cursor, modifierFlags: flags) {
            hasTriggeredForCurrentDrag = true
            onRevealTriggered?(cursor, trigger)
        }
    }

    private func beginDragSession() {
        isDragSessionActive = true
        hasTriggeredForCurrentDrag = false
        shakeDetector.reset(preserveCooldown: true)
        scheduleTimer(interval: Self.activeDragPollInterval)
    }

    private func endDragSession() {
        guard isDragSessionActive || hasTriggeredForCurrentDrag else { return }
        let hadTriggered = hasTriggeredForCurrentDrag
        resetDragSession()
        if isStarted {
            scheduleTimer(interval: Self.idlePollInterval)
        }
        if hadTriggered {
            onDragSessionEndedAfterReveal?()
        }
    }

    private func resetDragSession() {
        isDragSessionActive = false
        hasTriggeredForCurrentDrag = false
        shakeDetector.reset(preserveCooldown: false)
    }

    private func scheduleTimer(interval: TimeInterval) {
        guard abs(currentPollInterval - interval) > 0.001 || pollTimer == nil else { return }
        pollTimer?.invalidate()
        currentPollInterval = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sampleDragState()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    // MARK: - Trigger Evaluation

    private func evaluateTriggers(cursor: NSPoint, modifierFlags: NSEvent.ModifierFlags) -> DragRevealTrigger? {
        if configuration.revealOnModifierDuringDrag,
           Self.matchesModifier(configuration.dragRevealModifier, flags: modifierFlags)
        {
            return .modifier
        }

        if configuration.revealOnEdgeHoverDuringDrag,
           isCursorNearTriggerEdge(cursor)
        {
            return .edgeHover
        }

        if configuration.revealOnShakeDuringDrag {
            let now = ProcessInfo.processInfo.systemUptime
            if shakeDetector.record(x: Double(cursor.x), y: Double(cursor.y), timestamp: now) {
                return .shake
            }
        }

        return nil
    }

    private func isCursorNearTriggerEdge(_ cursor: NSPoint) -> Bool {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return false }

        let point = ShelfPoint(x: Double(cursor.x), y: Double(cursor.y))
        let screenRects = screens.map {
            ShelfRect(
                x: Double($0.frame.origin.x),
                y: Double($0.frame.origin.y),
                width: Double($0.frame.size.width),
                height: Double($0.frame.size.height)
            )
        }

        let targetIndex: Int
        switch configuration.displayFollowMode {
        case .followCursor:
            targetIndex = ShelfPlacementCalculator.screenIndex(for: point, in: screenRects) ?? 0
        case .primaryDisplay:
            targetIndex = 0
        }

        return ShelfPlacementCalculator.isPointNearEdge(
            point,
            edge: configuration.preferredEdge,
            in: screenRects[targetIndex],
            threshold: configuration.edgeHoverThresholdPoints
        )
    }

    private static func matchesModifier(
        _ modifier: ShelfDragModifier,
        flags: NSEvent.ModifierFlags
    ) -> Bool {
        switch modifier {
        case .option:
            return flags.contains(.option)
        case .command:
            return flags.contains(.command)
        case .shift:
            return flags.contains(.shift)
        case .control:
            return flags.contains(.control)
        }
    }
}
