import AppKit
import CoreGraphics
import Foundation

/// Display-local selection returned by `RegionSelectionOverlayController`.
public struct ScreenRegionSelection: Sendable, Equatable {
    /// Selected rectangle in display-local points with a top-left origin (matching `SCStreamConfiguration.sourceRect`).
    public let rect: CGRect
    public let displayID: CGDirectDisplayID
    public let backingScaleFactor: CGFloat

    public init(rect: CGRect, displayID: CGDirectDisplayID, backingScaleFactor: CGFloat) {
        self.rect = rect
        self.displayID = displayID
        self.backingScaleFactor = backingScaleFactor
    }
}

/// Presents translucent borderless overlay windows across all connected displays
/// so the user can drag a capture rectangle on any monitor, then closes every overlay
/// cleanly before delivering the selected region for screenshot capture.
@MainActor
public final class RegionSelectionOverlayController {
    private static let minimumSelectionPoints: CGFloat = 6

    /// `true` while any `RegionSelectionOverlayController` has an interactive capture overlay on screen.
    public private(set) static var isAnySelectionActive: Bool = false

    public private(set) var isSelecting: Bool = false {
        didSet {
            Self.isAnySelectionActive = isSelecting
        }
    }

    private var overlayWindows: [RegionOverlayWindow] = []
    private var completionHandler: (@MainActor (ScreenRegionSelection?) -> Void)?
    private var didPushCrosshairCursor: Bool = false
    private nonisolated(unsafe) var localEventMonitor: Any?
    private nonisolated(unsafe) var deliveryTask: Task<Void, Never>?

    public init() {}

    deinit {
        deliveryTask?.cancel()
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
        }
    }

    public func beginSelection(completion: @escaping @MainActor (ScreenRegionSelection?) -> Void) {
        if isSelecting {
            cancel()
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            completion(nil)
            return
        }

        isSelecting = true
        completionHandler = completion

        let mouseLocation = NSEvent.mouseLocation
        var keyCandidate: RegionOverlayWindow?

        for screen in screens {
            guard let displayID = Self.displayID(for: screen) else { continue }
            let window = RegionOverlayWindow(screen: screen)
            window.onCancel = { [weak self] in
                self?.cancel()
            }

            let canvas = RegionSelectionCanvasView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                displayID: displayID,
                backingScaleFactor: max(screen.backingScaleFactor, 1.0)
            )
            canvas.onComplete = { [weak self] selection in
                self?.finish(with: selection)
            }
            canvas.onCancel = { [weak self] in
                self?.cancel()
            }

            window.contentView = canvas
            window.orderFrontRegardless()
            overlayWindows.append(window)

            if NSMouseInRect(mouseLocation, screen.frame, false) {
                keyCandidate = window
            }
        }

        guard !overlayWindows.isEmpty else {
            isSelecting = false
            let pending = completionHandler
            completionHandler = nil
            pending?(nil)
            return
        }

        NSCursor.crosshair.push()
        didPushCrosshairCursor = true

        installLocalEventMonitor()

        NSApp.activate(ignoringOtherApps: true)
        (keyCandidate ?? overlayWindows.first)?.makeKeyAndOrderFront(nil)
    }

    public func cancel() {
        deliveryTask?.cancel()
        deliveryTask = nil
        tearDownOverlays()

        guard isSelecting else { return }
        isSelecting = false
        let pending = completionHandler
        completionHandler = nil
        pending?(nil)
    }

    // MARK: - Private

    private func finish(with selection: ScreenRegionSelection?) {
        guard let selection,
              selection.rect.width >= Self.minimumSelectionPoints,
              selection.rect.height >= Self.minimumSelectionPoints
        else {
            cancel()
            return
        }

        // Remove all overlays immediately before giving WindowServer a brief frame to composite
        // so the dimming scrim and border are never included in the captured image.
        tearDownOverlays()

        deliveryTask?.cancel()
        deliveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self else { return }
            self.deliveryTask = nil
            self.isSelecting = false
            let pending = self.completionHandler
            self.completionHandler = nil
            pending?(selection)
        }
    }

    private func installLocalEventMonitor() {
        removeLocalEventMonitor()
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .rightMouseDown]) { [weak self] event in
            let isCancelEvent = event.type == .rightMouseDown
                || (event.type == .keyDown && event.keyCode == 53)
            if isCancelEvent {
                MainActor.assumeIsolated {
                    guard let self, self.isSelecting else { return }
                    self.cancel()
                }
                return nil
            }
            return event
        }
    }

    private func removeLocalEventMonitor() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func tearDownOverlays() {
        removeLocalEventMonitor()

        if didPushCrosshairCursor {
            NSCursor.pop()
            didPushCrosshairCursor = false
        }

        for window in overlayWindows {
            window.onCancel = nil
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
        overlayWindows.removeAll()
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }
}

// MARK: - Overlay Window

private final class RegionOverlayWindow: NSWindow {
    var onCancel: (() -> Void)?

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        setFrame(screen.frame, display: true)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
        }
    }
}

// MARK: - Selection Canvas View

private final class RegionSelectionCanvasView: NSView {
    private let displayID: CGDirectDisplayID
    private let backingScaleFactor: CGFloat

    var onComplete: ((ScreenRegionSelection?) -> Void)?
    var onCancel: (() -> Void)?

    private var dragOrigin: CGPoint?
    private var dragCurrent: CGPoint?

    init(frame: NSRect, displayID: CGDirectDisplayID, backingScaleFactor: CGFloat) {
        self.displayID = displayID
        self.backingScaleFactor = backingScaleFactor
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Top-left origin matches `SCStreamConfiguration.sourceRect` display-local coordinates directly.
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        let point = clampedPoint(convert(event.locationInWindow, from: nil))
        dragOrigin = point
        dragCurrent = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragOrigin != nil else { return }
        dragCurrent = clampedPoint(convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard dragOrigin != nil else { return }
        dragCurrent = clampedPoint(convert(event.locationInWindow, from: nil))
        let rect = currentSelectionRect
        dragOrigin = nil
        dragCurrent = nil

        guard let rect, rect.width >= 1, rect.height >= 1 else {
            onComplete?(nil)
            return
        }

        let selection = ScreenRegionSelection(
            rect: rect.integral,
            displayID: displayID,
            backingScaleFactor: backingScaleFactor
        )
        onComplete?(selection)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard let rect = currentSelectionRect, rect.width >= 1, rect.height >= 1 else {
            NSColor.black.withAlphaComponent(0.20).setFill()
            bounds.fill()
            return
        }

        // Dim everything outside the selection rectangle while keeping the target text crisp.
        let cutout = NSBezierPath(rect: bounds)
        cutout.appendRect(rect)
        cutout.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.32).setFill()
        cutout.fill()

        // Dual hairline border stays visible on both light and dark backgrounds.
        NSColor.black.withAlphaComponent(0.45).setStroke()
        let outerPath = NSBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5))
        outerPath.lineWidth = 1.0
        outerPath.stroke()

        NSColor.white.withAlphaComponent(0.95).setStroke()
        let innerPath = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        innerPath.lineWidth = 1.5
        innerPath.stroke()

        drawDimensionsBadge(for: rect)
    }

    // MARK: - Helpers

    private var currentSelectionRect: CGRect? {
        guard let origin = dragOrigin, let current = dragCurrent else { return nil }
        let x = min(origin.x, current.x)
        let y = min(origin.y, current.y)
        let width = abs(current.x - origin.x)
        let height = abs(current.y - origin.y)
        return CGRect(x: x, y: y, width: width, height: height).intersection(bounds)
    }

    private func clampedPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX),
            y: min(max(point.y, bounds.minY), bounds.maxY)
        )
    }

    private func drawDimensionsBadge(for rect: CGRect) {
        let pixelWidth = max(1, Int((rect.width * backingScaleFactor).rounded()))
        let pixelHeight = max(1, Int((rect.height * backingScaleFactor).rounded()))
        let text = "\(pixelWidth) × \(pixelHeight)" as NSString

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let textSize = text.size(withAttributes: attributes)
        let horizontalPadding: CGFloat = 8
        let verticalPadding: CGFloat = 4
        let pillSize = CGSize(
            width: textSize.width + horizontalPadding * 2,
            height: textSize.height + verticalPadding * 2
        )

        let margin: CGFloat = 8
        var pillX = rect.maxX - pillSize.width
        var pillY = rect.maxY + 6

        if pillY + pillSize.height > bounds.maxY - margin {
            pillY = rect.minY - pillSize.height - 6
        }
        if pillY < bounds.minY + margin {
            pillY = rect.maxY - pillSize.height - 6
        }

        pillX = min(max(pillX, bounds.minX + margin), bounds.maxX - pillSize.width - margin)
        pillY = min(max(pillY, bounds.minY + margin), bounds.maxY - pillSize.height - margin)

        let pillRect = CGRect(origin: CGPoint(x: pillX, y: pillY), size: pillSize)
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 5, yRadius: 5)
        NSColor.black.withAlphaComponent(0.78).setFill()
        pillPath.fill()

        NSColor.white.withAlphaComponent(0.18).setStroke()
        pillPath.lineWidth = 0.75
        pillPath.stroke()

        let textOrigin = CGPoint(
            x: pillRect.minX + horizontalPadding,
            y: pillRect.minY + verticalPadding
        )
        text.draw(at: textOrigin, withAttributes: attributes)
    }
}
