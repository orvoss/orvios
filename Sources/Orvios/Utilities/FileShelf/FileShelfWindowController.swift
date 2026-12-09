import AppKit
import Foundation
import OrviosCore
import QuartzCore
import QuickLookUI

// MARK: - Drop Payload

enum ShelfDropPayload {
    case fileURLs([URL])
    case filePromises([NSFilePromiseReceiver])
    case imageData(Data, fileExtension: String, suggestedName: String?)
    case webURL(URL, title: String?)
    case textSnippet(String)
}

/// Marker protocol implemented by drag sources inside the File Shelf so the drop container
/// ignores drags that originated from the shelf itself.
@MainActor
protocol ShelfDragOrigin: AnyObject {}

// MARK: - Supporting AppKit Views

/// Flipped document container so vertical stack items anchor at the top of `NSScrollView`.
@MainActor
private final class FlippedClipDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Small pill badge used for item count and stack count.
@MainActor
private final class ShelfPillView: NSView {
    var fillColor: NSColor = NSColor.labelColor.withAlphaComponent(0.10) {
        didSet { needsDisplay = true }
    }

    var onClicked: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = bounds.height / 2
            layer?.backgroundColor = fillColor.cgColor
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let onClicked {
            onClicked()
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// Subtle circular translucent icon button used for floating corner and quick-action controls.
@MainActor
private final class ShelfCircleIconButton: NSButton {
    private var trackingAreaRef: NSTrackingArea?
    private var isPointerInside: Bool = false {
        didSet {
            guard isPointerInside != oldValue else { return }
            needsDisplay = true
        }
    }

    var baseFillAlpha: CGFloat = 0.08 {
        didSet { needsDisplay = true }
    }

    var hoverFillAlpha: CGFloat = 0.18 {
        didSet { needsDisplay = true }
    }

    var isDestructive: Bool = false {
        didSet { needsDisplay = true }
    }

    init(
        symbolName: String,
        pointSize: CGFloat = 10.5,
        weight: NSFont.Weight = .semibold,
        diameter: CGFloat = 22,
        tooltip: String,
        target: AnyObject?,
        action: Selector
    ) {
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        imagePosition = .imageOnly
        self.target = target
        self.action = action
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip) ?? NSImage()
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        contentTintColor = .secondaryLabelColor
        toolTip = tooltip
        setAccessibilityLabel(tooltip)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = bounds.height / 2
            if isPointerInside && isEnabled {
                if isDestructive {
                    layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.18).cgColor
                    contentTintColor = .systemRed
                } else {
                    layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hoverFillAlpha).cgColor
                    contentTintColor = .labelColor
                }
            } else {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(baseFillAlpha).cgColor
                contentTintColor = .secondaryLabelColor
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
    }
}

/// Soft frosted glass pill container for hover quick-action bars.
@MainActor
private final class ShelfFloatingPillBar: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.cornerRadius = bounds.height / 2
            layer?.backgroundColor = (isDark
                ? NSColor.black.withAlphaComponent(0.42)
                : NSColor.white.withAlphaComponent(0.76)).cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.14)
                : NSColor.black.withAlphaComponent(0.08)).cgColor
        }
    }
}

/// Translucent floating frosted-glass backdrop that doubles as the native AppKit `NSDraggingDestination`.
@MainActor
private final class ShelfDropBackdropView: NSVisualEffectView {
    var onDropPayload: ((ShelfDropPayload) -> Bool)?
    var onDropTargetChanged: ((Bool) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    private var trackingAreaRef: NSTrackingArea?

    private(set) var isTargetedForDrop: Bool = false {
        didSet {
            guard isTargetedForDrop != oldValue else { return }
            updateBorder()
            onDropTargetChanged?(isTargetedForDrop)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureDropTypes()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureDropTypes() {
        registerForDraggedTypes(ShelfPasteboardPayloadExtractor.draggedTypes)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if isTargetedForDrop {
                layer?.borderWidth = 2.0
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.95).cgColor
            } else {
                layer?.borderWidth = 0.75
                layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.16)
                    : NSColor.black.withAlphaComponent(0.10)).cgColor
            }
        }
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingSource is ShelfDragOrigin {
            isTargetedForDrop = false
            return []
        }
        guard canAcceptPasteboard(sender.draggingPasteboard) else {
            isTargetedForDrop = false
            return []
        }
        isTargetedForDrop = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingSource is ShelfDragOrigin {
            return []
        }
        return isTargetedForDrop ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargetedForDrop = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isTargetedForDrop = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargetedForDrop = false
        if sender.draggingSource is ShelfDragOrigin {
            return false
        }

        guard let payload = ShelfPasteboardPayloadExtractor.extractPayload(from: sender.draggingPasteboard) else {
            return false
        }
        return onDropPayload?(payload) ?? false
    }

    private func canAcceptPasteboard(_ pasteboard: NSPasteboard) -> Bool {
        ShelfPasteboardPayloadExtractor.canAccept(pasteboard)
    }
}

// MARK: - Empty Drop Target (Dropover-Style Dashed Well)

@MainActor
private final class ShelfEmptyDropView: NSView {
    private let dashedBorderLayer = CAShapeLayer()
    private let iconWell = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Drop Here")
    private let subtitleLabel = NSTextField(labelWithString: "Files, images, links, text")

    var isDropTargeted: Bool = false {
        didSet {
            guard isDropTargeted != oldValue else { return }
            updateDropTargetAppearance(animated: true)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        updateDashedPath()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateDropTargetAppearance(animated: false)
    }

    private func buildUI() {
        dashedBorderLayer.fillColor = NSColor.clear.cgColor
        dashedBorderLayer.lineDashPattern = [5, 4]
        dashedBorderLayer.lineCap = .round
        layer?.addSublayer(dashedBorderLayer)

        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = 22
        iconWell.translatesAutoresizingMaskIntoConstraints = false

        iconView.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(iconView)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center

        subtitleLabel.font = .systemFont(ofSize: 10.5)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.alignment = .center
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.maximumNumberOfLines = 2

        let stack = NSStackView(views: [iconWell, titleLabel, subtitleLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(10, after: iconWell)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            iconWell.widthAnchor.constraint(equalToConstant: 44),
            iconWell.heightAnchor.constraint(equalToConstant: 44),
            iconView.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),

            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14)
        ])

        updateDropTargetAppearance(animated: false)
    }

    private func updateDashedPath() {
        let insetRect = bounds.insetBy(dx: 1, dy: 1)
        guard insetRect.width > 4, insetRect.height > 4 else { return }
        dashedBorderLayer.frame = bounds
        dashedBorderLayer.path = CGPath(
            roundedRect: insetRect,
            cornerWidth: 14,
            cornerHeight: 14,
            transform: nil
        )
    }

    private func updateDropTargetAppearance(animated: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isDropTargeted {
                dashedBorderLayer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.90).cgColor
                dashedBorderLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
                dashedBorderLayer.lineWidth = 2.0
                iconWell.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
                iconView.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
                iconView.contentTintColor = .controlAccentColor
                titleLabel.stringValue = "Release to Stage"
                titleLabel.textColor = .controlAccentColor
                subtitleLabel.alphaValue = 0.0
            } else {
                dashedBorderLayer.strokeColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
                dashedBorderLayer.fillColor = NSColor.labelColor.withAlphaComponent(0.025).cgColor
                dashedBorderLayer.lineWidth = 1.25
                iconWell.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
                iconView.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil)
                iconView.contentTintColor = .secondaryLabelColor
                titleLabel.stringValue = "Drop Here"
                titleLabel.textColor = .labelColor
                subtitleLabel.alphaValue = 1.0
            }
        }

        if animated, let wellLayer = iconWell.layer {
            let animation = CABasicAnimation(keyPath: "transform")
            let midX = iconWell.bounds.midX
            let midY = iconWell.bounds.midY
            let scale: CGFloat = isDropTargeted ? 1.12 : 1.0
            let fromScale: CGFloat = isDropTargeted ? 0.96 : 1.08
            animation.fromValue = NSValue(caTransform3D: Self.centeredScaleTransform(scale: fromScale, midX: midX, midY: midY))
            animation.toValue = NSValue(caTransform3D: Self.centeredScaleTransform(scale: scale, midX: midX, midY: midY))
            animation.duration = 0.16
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            wellLayer.transform = Self.centeredScaleTransform(scale: scale, midX: midX, midY: midY)
            wellLayer.add(animation, forKey: "dropPulse")
        }
    }

    private static func centeredScaleTransform(scale: CGFloat, midX: CGFloat, midY: CGFloat) -> CATransform3D {
        let toOrigin = CATransform3DMakeTranslation(-midX, -midY, 0)
        let scaled = CATransform3DScale(toOrigin, scale, scale, 1)
        return CATransform3DTranslate(scaled, midX, midY, 0)
    }
}

// MARK: - Non-Empty Drop Highlight Overlay

@MainActor
private final class ShelfDropOverlayView: NSView {
    private let pill = ShelfPillView()
    private let label = NSTextField(labelWithString: "Drop to Add")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true

        pill.fillColor = .controlAccentColor
        pill.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false

        pill.addSubview(label)
        addSubview(pill)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -4),

            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

// MARK: - Tilted Thumbnail Card (for Dropover-Style Fanned Stacks)

@MainActor
private final class ShelfPreviewCardLayerView: NSView {
    private let imageContainer = NSView()
    private let imageView = NSImageView()

    var rotationDegrees: CGFloat = 0 {
        didSet { applyTransform() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        imageContainer.wantsLayer = true
        imageContainer.layer?.cornerRadius = 11
        imageContainer.layer?.cornerCurve = .continuous
        imageContainer.layer?.masksToBounds = true
        imageContainer.translatesAutoresizingMaskIntoConstraints = false

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false

        imageContainer.addSubview(imageView)
        addSubview(imageContainer)

        NSLayoutConstraint.activate([
            imageContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageContainer.topAnchor.constraint(equalTo: topAnchor),
            imageContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            imageView.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: imageContainer.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: imageContainer.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: imageContainer.bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setImage(_ image: NSImage, framed: Bool) {
        imageView.image = image
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if framed {
                imageContainer.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.28).cgColor
                imageContainer.layer?.borderWidth = 0.75
                imageContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
            } else {
                imageContainer.layer?.backgroundColor = NSColor.clear.cgColor
                imageContainer.layer?.borderWidth = 0
                imageContainer.layer?.borderColor = nil
            }
        }
    }

    override func layout() {
        super.layout()
        updateShadow()
        applyTransform()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateShadow()
    }

    private func updateShadow() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.28
            layer?.shadowRadius = 9
            layer?.shadowOffset = CGSize(width: 0, height: -4)
        }
    }

    private func applyTransform() {
        guard let layer else { return }
        if abs(rotationDegrees) < 0.01 {
            layer.transform = CATransform3DIdentity
            return
        }
        let radians = rotationDegrees * .pi / 180.0
        let midX = bounds.midX
        let midY = bounds.midY
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, midX, midY, 0)
        t = CATransform3DRotate(t, radians, 0, 0, 1)
        t = CATransform3DTranslate(t, -midX, -midY, 0)
        layer.transform = t
    }
}

// MARK: - Hero Floating Shelf Card (Dropover-Style Compact Mode)

@MainActor
private final class ShelfHeroCardView: NSView, NSDraggingSource, ShelfDragOrigin {
    struct Callbacks {
        let onQuickLook: ([URL]) -> Void
        let onCopy: ([URL]) -> Void
        let onShare: ([URL], NSView) -> Void
        let onRevealInFinder: ([URL]) -> Void
        let onToggleExpand: () -> Void
        let onClearAll: () -> Void
        let onDragSessionActiveChanged: (Bool) -> Void
        let onDragOutCompleted: (Set<UUID>) -> Void
    }

    private let callbacks: Callbacks
    private let stageView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let countBadge = ShelfPillView()
    private let countBadgeLabel = NSTextField(labelWithString: "")
    private let quickActionsBar = ShelfFloatingPillBar()

    private var previewCardViews: [ShelfPreviewCardLayerView] = []
    private var currentItems: [ShelfItem] = []
    private var currentImages: [UUID: NSImage] = [:]
    private var mouseDownPoint: NSPoint?
    private var draggingItemIDs: Set<UUID> = []

    var isHovered: Bool = false {
        didSet {
            guard isHovered != oldValue else { return }
            updateHoverChrome(animated: true)
        }
    }

    init(callbacks: Callbacks) {
        self.callbacks = callbacks
        super.init(frame: .zero)
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(items: [ShelfItem], fallbackIcons: [UUID: NSImage], sizePreset: ShelfSizePreset) {
        currentItems = items
        currentImages = fallbackIcons
        rebuildStage(items: items, sizePreset: sizePreset)

        if let first = items.first, items.count == 1 {
            titleLabel.stringValue = first.displayName
            var parts = [first.kind.displayName]
            if let size = first.formattedByteSize {
                parts.append(size)
            }
            subtitleLabel.stringValue = parts.joined(separator: " · ")
            countBadge.isHidden = true
        } else {
            titleLabel.stringValue = "\(items.count) Items"
            let totalBytes = items.reduce(Int64(0)) { $0 + ($1.byteSize ?? 0) }
            if totalBytes > 0 {
                subtitleLabel.stringValue = "\(ShelfItem.formatByteCount(totalBytes)) · Drag out"
            } else {
                subtitleLabel.stringValue = "Drag anywhere to move"
            }
            countBadgeLabel.stringValue = "\(items.count)"
            countBadge.isHidden = false
        }

        updateHoverChrome(animated: false)
    }

    func updateThumbnail(_ image: NSImage, for itemID: UUID, at cardIndex: Int, framed: Bool) {
        currentImages[itemID] = image
        guard previewCardViews.indices.contains(cardIndex) else { return }
        previewCardViews[cardIndex].setImage(image, framed: framed)
    }

    // MARK: - Pointer & Drag-Out

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, !currentItems.isEmpty {
            callbacks.onQuickLook(currentItems.map(\.fileURL))
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        guard !currentItems.isEmpty else { return }
        mouseDownPoint = nil

        let draggingItems: [NSDraggingItem] = currentItems.enumerated().map { index, item in
            let draggingItem = NSDraggingItem(pasteboardWriter: item.fileURL as NSURL)
            let image = currentImages[item.id] ?? NSWorkspace.shared.icon(forFile: item.fileURL.path)
            let side: CGFloat = 48
            let offset = CGFloat(min(index, 5)) * 4
            draggingItem.setDraggingFrame(
                NSRect(
                    x: start.x - side / 2 + offset,
                    y: start.y - side / 2 + offset,
                    width: side,
                    height: side
                ),
                contents: image
            )
            return draggingItem
        }

        draggingItemIDs = Set(currentItems.map(\.id))
        callbacks.onDragSessionActiveChanged(true)
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !currentItems.isEmpty else { return nil }
        let menu = NSMenu()
        menu.addItem(makeMenuItem(title: "Quick Look", action: #selector(quickLookTapped(_:))))
        menu.addItem(makeMenuItem(title: currentItems.count > 1 ? "Copy All" : "Copy", action: #selector(copyTapped(_:))))
        menu.addItem(makeMenuItem(title: "Share…", action: #selector(shareFromMenuTapped(_:))))
        menu.addItem(makeMenuItem(title: "Reveal in Finder", action: #selector(revealTapped(_:))))
        if currentItems.count >= 2 {
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(title: "Browse Individual Items", action: #selector(expandTapped(_:))))
        }
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(title: "Clear Shelf", action: #selector(clearTapped(_:))))
        return menu
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy, .generic]
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        callbacks.onDragSessionActiveChanged(false)
        let ids = draggingItemIDs
        draggingItemIDs.removeAll()
        if operation != [] && !ids.isEmpty {
            callbacks.onDragOutCompleted(ids)
        }
    }

    // MARK: - UI Construction

    private func buildUI() {
        stageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stageView)

        countBadge.fillColor = .controlAccentColor
        countBadge.translatesAutoresizingMaskIntoConstraints = false
        countBadge.toolTip = "Click to browse individual items"
        countBadge.onClicked = { [weak self] in
            self?.callbacks.onToggleExpand()
        }

        countBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
        countBadgeLabel.textColor = .white
        countBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        countBadge.addSubview(countBadgeLabel)

        NSLayoutConstraint.activate([
            countBadgeLabel.leadingAnchor.constraint(equalTo: countBadge.leadingAnchor, constant: 7),
            countBadgeLabel.trailingAnchor.constraint(equalTo: countBadge.trailingAnchor, constant: -7),
            countBadgeLabel.topAnchor.constraint(equalTo: countBadge.topAnchor, constant: 2),
            countBadgeLabel.bottomAnchor.constraint(equalTo: countBadge.bottomAnchor, constant: -2)
        ])

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = .systemFont(ofSize: 10.5)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.alignment = .center
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(countBadge)

        let clearBtn = ShelfCircleIconButton(
            symbolName: "trash",
            pointSize: 10,
            weight: .medium,
            diameter: 24,
            tooltip: "Clear Shelf (keeps original files)",
            target: self,
            action: #selector(clearTapped(_:))
        )
        clearBtn.isDestructive = true

        let buttons: [ShelfCircleIconButton] = [
            ShelfCircleIconButton(
                symbolName: "eye",
                pointSize: 10.5,
                weight: .medium,
                diameter: 24,
                tooltip: "Quick Look (Space)",
                target: self,
                action: #selector(quickLookTapped(_:))
            ),
            ShelfCircleIconButton(
                symbolName: "doc.on.doc",
                pointSize: 10,
                weight: .medium,
                diameter: 24,
                tooltip: "Copy (⌘C)",
                target: self,
                action: #selector(copyTapped(_:))
            ),
            ShelfCircleIconButton(
                symbolName: "square.and.arrow.up",
                pointSize: 10,
                weight: .medium,
                diameter: 24,
                tooltip: "Share",
                target: self,
                action: #selector(shareTapped(_:))
            ),
            ShelfCircleIconButton(
                symbolName: "folder",
                pointSize: 10,
                weight: .medium,
                diameter: 24,
                tooltip: "Reveal in Finder",
                target: self,
                action: #selector(revealTapped(_:))
            ),
            clearBtn
        ]
        for btn in buttons {
            btn.baseFillAlpha = 0.0
            btn.hoverFillAlpha = 0.14
        }

        let actionStack = NSStackView(views: buttons)
        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 2
        actionStack.translatesAutoresizingMaskIntoConstraints = false

        quickActionsBar.translatesAutoresizingMaskIntoConstraints = false
        quickActionsBar.alphaValue = 0
        quickActionsBar.addSubview(actionStack)
        addSubview(quickActionsBar)

        NSLayoutConstraint.activate([
            stageView.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stageView.bottomAnchor.constraint(equalTo: titleLabel.topAnchor, constant: -8),

            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            titleLabel.bottomAnchor.constraint(equalTo: subtitleLabel.topAnchor, constant: -2),

            subtitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            subtitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            subtitleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -13),

            countBadge.centerXAnchor.constraint(equalTo: stageView.centerXAnchor, constant: 34),
            countBadge.centerYAnchor.constraint(equalTo: stageView.centerYAnchor, constant: -34),

            actionStack.leadingAnchor.constraint(equalTo: quickActionsBar.leadingAnchor, constant: 4),
            actionStack.trailingAnchor.constraint(equalTo: quickActionsBar.trailingAnchor, constant: -4),
            actionStack.topAnchor.constraint(equalTo: quickActionsBar.topAnchor, constant: 3),
            actionStack.bottomAnchor.constraint(equalTo: quickActionsBar.bottomAnchor, constant: -3),

            quickActionsBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            quickActionsBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    private func rebuildStage(items: [ShelfItem], sizePreset: ShelfSizePreset) {
        for view in previewCardViews {
            view.removeFromSuperview()
        }
        previewCardViews.removeAll()

        let baseSide: CGFloat
        switch sizePreset {
        case .compact: baseSide = items.count == 1 ? 74 : 66
        case .standard: baseSide = items.count == 1 ? 86 : 76
        case .large: baseSide = items.count == 1 ? 102 : 88
        }

        let visibleItems = Array(items.prefix(3))
        guard !visibleItems.isEmpty else { return }

        // Render back-to-front so `visibleItems[0]` sits cleanly on top of the fanned stack.
        let orderedForDisplay: [(sourceIndex: Int, item: ShelfItem, angle: CGFloat, dx: CGFloat, dy: CGFloat)]
        switch visibleItems.count {
        case 1:
            orderedForDisplay = [
                (0, visibleItems[0], 0, 0, 0)
            ]
        case 2:
            orderedForDisplay = [
                (1, visibleItems[1], 8.5, 11, 2),
                (0, visibleItems[0], -3.5, -5, -1)
            ]
        default:
            orderedForDisplay = [
                (2, visibleItems[2], -10.0, -13, 3),
                (1, visibleItems[1], 9.5, 13, 2),
                (0, visibleItems[0], 0, 0, -2)
            ]
        }

        // Keep `previewCardViews` indexed by `sourceIndex` so async thumbnail updates hit the right card.
        var byIndex: [Int: ShelfPreviewCardLayerView] = [:]
        for spec in orderedForDisplay {
            let card = ShelfPreviewCardLayerView()
            card.translatesAutoresizingMaskIntoConstraints = false
            card.rotationDegrees = spec.angle
            let icon = currentImages[spec.item.id] ?? NSWorkspace.shared.icon(forFile: spec.item.fileURL.path)
            let isFramed = spec.item.kind == .image || visibleItems.count > 1
            card.setImage(icon, framed: isFramed)
            stageView.addSubview(card)

            NSLayoutConstraint.activate([
                card.widthAnchor.constraint(equalToConstant: baseSide),
                card.heightAnchor.constraint(equalToConstant: baseSide),
                card.centerXAnchor.constraint(equalTo: stageView.centerXAnchor, constant: spec.dx),
                card.centerYAnchor.constraint(equalTo: stageView.centerYAnchor, constant: spec.dy)
            ])
            byIndex[spec.sourceIndex] = card
        }

        previewCardViews = (0..<visibleItems.count).compactMap { byIndex[$0] }
    }

    private func updateHoverChrome(animated: Bool) {
        let showActions = isHovered && !currentItems.isEmpty
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                quickActionsBar.animator().alphaValue = showActions ? 1.0 : 0.0
                subtitleLabel.animator().alphaValue = showActions ? 0.0 : 1.0
            }
        } else {
            quickActionsBar.alphaValue = showActions ? 1.0 : 0.0
            subtitleLabel.alphaValue = showActions ? 0.0 : 1.0
        }
    }

    private func makeMenuItem(title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func quickLookTapped(_ sender: Any?) {
        callbacks.onQuickLook(currentItems.map(\.fileURL))
    }

    @objc private func copyTapped(_ sender: Any?) {
        callbacks.onCopy(currentItems.map(\.fileURL))
    }

    @objc private func shareTapped(_ sender: Any?) {
        let anchor = (sender as? NSView) ?? self
        callbacks.onShare(currentItems.map(\.fileURL), anchor)
    }

    @objc private func shareFromMenuTapped(_ sender: Any?) {
        callbacks.onShare(currentItems.map(\.fileURL), self)
    }

    @objc private func revealTapped(_ sender: Any?) {
        callbacks.onRevealInFinder(currentItems.map(\.fileURL))
    }

    @objc private func expandTapped(_ sender: Any?) {
        callbacks.onToggleExpand()
    }

    @objc private func clearTapped(_ sender: Any?) {
        callbacks.onClearAll()
    }
}

// MARK: - Draggable "Drag All" Footer Handle (Expanded / Horizontal Mode)

@MainActor
private final class ShelfDragAllHandleView: NSView, NSDraggingSource, ShelfDragOrigin {
    var itemsProvider: (() -> [ShelfItem])?
    var onDragSessionActiveChanged: ((Bool) -> Void)?
    var onDragOutCompleted: ((Set<UUID>) -> Void)?

    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "Drag All")
    private var mouseDownPoint: NSPoint?
    private var draggingItemIDs: Set<UUID> = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        toolTip = "Drag all staged items out at once"

        iconView.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Drag all")
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        iconView.contentTintColor = .controlAccentColor
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .controlAccentColor
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(label)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = bounds.height / 2
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 3 else { return }

        let items = itemsProvider?() ?? []
        guard !items.isEmpty else { return }
        mouseDownPoint = nil

        let draggingItems: [NSDraggingItem] = items.enumerated().map { index, item in
            let draggingItem = NSDraggingItem(pasteboardWriter: item.fileURL as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: item.fileURL.path)
            let side: CGFloat = 44
            icon.size = NSSize(width: side, height: side)
            let offset = CGFloat(min(index, 5)) * 4
            draggingItem.setDraggingFrame(
                NSRect(
                    x: start.x - side / 2 + offset,
                    y: start.y - side / 2 + offset,
                    width: side,
                    height: side
                ),
                contents: icon
            )
            return draggingItem
        }

        draggingItemIDs = Set(items.map(\.id))
        onDragSessionActiveChanged?(true)
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy, .generic]
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        onDragSessionActiveChanged?(false)
        let ids = draggingItemIDs
        draggingItemIDs.removeAll()
        if operation != [] && !ids.isEmpty {
            onDragOutCompleted?(ids)
        }
    }
}

// MARK: - Compact Draggable Entry Row (Expanded List & Horizontal Strip Mode)

@MainActor
private final class ShelfDraggableEntryView: NSView, NSDraggingSource, ShelfDragOrigin {
    struct Callbacks {
        let onQuickLook: ([URL]) -> Void
        let onCopy: ([URL]) -> Void
        let onShare: ([URL], NSView) -> Void
        let onRevealInFinder: ([URL]) -> Void
        let onUngroup: ((UUID) -> Void)?
        let onRemove: (Set<UUID>) -> Void
        let onDragSessionActiveChanged: (Bool) -> Void
        let onDragOutCompleted: (Set<UUID>) -> Void
    }

    let entry: ShelfDisplayEntry

    private let callbacks: Callbacks
    private let thumbnailView = NSImageView()
    private let hoverActionsPill = ShelfFloatingPillBar()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered: Bool = false {
        didSet {
            guard isHovered != oldValue else { return }
            needsDisplay = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                hoverActionsPill.animator().alphaValue = isHovered ? 1.0 : 0.0
            }
        }
    }
    private var mouseDownPoint: NSPoint?

    init(entry: ShelfDisplayEntry, initialIcon: NSImage, callbacks: Callbacks) {
        self.entry = entry
        self.callbacks = callbacks
        super.init(frame: .zero)
        wantsLayer = true
        buildUI(initialIcon: initialIcon)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 11
            layer?.cornerCurve = .continuous
            let alpha: CGFloat = isHovered ? 0.10 : 0.045
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(isHovered ? 0.55 : 0.22).cgColor
        }
    }

    func setThumbnail(_ image: NSImage) {
        thumbnailView.image = image
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            callbacks.onQuickLook(entry.items.map(\.fileURL))
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        mouseDownPoint = nil

        let draggingItems: [NSDraggingItem] = entry.items.enumerated().map { index, item in
            let draggingItem = NSDraggingItem(pasteboardWriter: item.fileURL as NSURL)
            let image: NSImage
            if index == 0, let thumb = thumbnailView.image {
                image = thumb
            } else {
                image = NSWorkspace.shared.icon(forFile: item.fileURL.path)
            }
            let side: CGFloat = 44
            let offset = CGFloat(min(index, 4)) * 4
            draggingItem.setDraggingFrame(
                NSRect(
                    x: start.x - side / 2 + offset,
                    y: start.y - side / 2 + offset,
                    width: side,
                    height: side
                ),
                contents: image
            )
            return draggingItem
        }

        callbacks.onDragSessionActiveChanged(true)
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(makeMenuItem(title: "Quick Look", action: #selector(quickLookTapped(_:))))
        menu.addItem(makeMenuItem(title: "Copy", action: #selector(copyTapped(_:))))
        menu.addItem(makeMenuItem(title: "Share…", action: #selector(shareFromMenuTapped(_:))))
        menu.addItem(makeMenuItem(title: "Reveal in Finder", action: #selector(revealTapped(_:))))

        if case .stack = entry {
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(title: "Ungroup Stack", action: #selector(ungroupTapped(_:))))
        }

        menu.addItem(.separator())
        let removeTitle = entry.isStack ? "Remove Stack from Shelf" : "Remove from Shelf"
        menu.addItem(makeMenuItem(title: removeTitle, action: #selector(removeTapped(_:))))
        return menu
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy, .generic]
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        callbacks.onDragSessionActiveChanged(false)
        if operation != [] {
            callbacks.onDragOutCompleted(Set(entry.items.map(\.id)))
        }
    }

    private func buildUI(initialIcon: NSImage) {
        let thumbContainer = NSView()
        thumbContainer.translatesAutoresizingMaskIntoConstraints = false

        thumbnailView.image = initialIcon
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 7
        thumbnailView.layer?.cornerCurve = .continuous
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbContainer.addSubview(thumbnailView)

        NSLayoutConstraint.activate([
            thumbContainer.widthAnchor.constraint(equalToConstant: 36),
            thumbContainer.heightAnchor.constraint(equalToConstant: 36),
            thumbnailView.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor),
            thumbnailView.topAnchor.constraint(equalTo: thumbContainer.topAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor)
        ])

        if case .stack(let stack) = entry {
            let badgeLabel = NSTextField(labelWithString: "\(stack.count)")
            badgeLabel.font = .monospacedDigitSystemFont(ofSize: 9, weight: .bold)
            badgeLabel.textColor = .white
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false

            let badge = ShelfPillView()
            badge.fillColor = .controlAccentColor
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(badgeLabel)
            thumbContainer.addSubview(badge)

            NSLayoutConstraint.activate([
                badgeLabel.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 4.5),
                badgeLabel.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -4.5),
                badgeLabel.topAnchor.constraint(equalTo: badge.topAnchor, constant: 1),
                badgeLabel.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -1),
                badge.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor, constant: 2),
                badge.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor, constant: 2)
            ])
        }

        let titleField = NSTextField(labelWithString: entryTitle)
        titleField.font = .systemFont(ofSize: 12, weight: .medium)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.maximumNumberOfLines = 1
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitleField = NSTextField(labelWithString: entrySubtitle)
        subtitleField.font = .systemFont(ofSize: 10.5)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.lineBreakMode = .byTruncatingTail
        subtitleField.maximumNumberOfLines = 1
        subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [titleField, subtitleField])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1.5
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let rowStack = NSStackView(views: [thumbContainer, textStack])
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 10
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowStack)

        let removeBtn = ShelfCircleIconButton(
            symbolName: "xmark",
            pointSize: 9.5,
            weight: .semibold,
            diameter: 22,
            tooltip: "Remove from shelf",
            target: self,
            action: #selector(removeTapped(_:))
        )
        removeBtn.isDestructive = true

        let buttons: [ShelfCircleIconButton] = [
            ShelfCircleIconButton(
                symbolName: "eye",
                pointSize: 10,
                weight: .medium,
                diameter: 22,
                tooltip: "Quick Look",
                target: self,
                action: #selector(quickLookTapped(_:))
            ),
            ShelfCircleIconButton(
                symbolName: "doc.on.doc",
                pointSize: 9.5,
                weight: .medium,
                diameter: 22,
                tooltip: "Copy",
                target: self,
                action: #selector(copyTapped(_:))
            ),
            ShelfCircleIconButton(
                symbolName: "square.and.arrow.up",
                pointSize: 9.5,
                weight: .medium,
                diameter: 22,
                tooltip: "Share",
                target: self,
                action: #selector(shareTapped(_:))
            ),
            removeBtn
        ]
        for btn in buttons {
            btn.baseFillAlpha = 0.0
            btn.hoverFillAlpha = 0.14
        }

        let actionsRow = NSStackView(views: buttons)
        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.spacing = 1
        actionsRow.translatesAutoresizingMaskIntoConstraints = false

        hoverActionsPill.translatesAutoresizingMaskIntoConstraints = false
        hoverActionsPill.alphaValue = 0
        hoverActionsPill.addSubview(actionsRow)
        addSubview(hoverActionsPill)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 52),

            rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            rowStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            rowStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            actionsRow.leadingAnchor.constraint(equalTo: hoverActionsPill.leadingAnchor, constant: 3),
            actionsRow.trailingAnchor.constraint(equalTo: hoverActionsPill.trailingAnchor, constant: -3),
            actionsRow.topAnchor.constraint(equalTo: hoverActionsPill.topAnchor, constant: 2),
            actionsRow.bottomAnchor.constraint(equalTo: hoverActionsPill.bottomAnchor, constant: -2),

            hoverActionsPill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            hoverActionsPill.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    private var entryTitle: String {
        switch entry {
        case .single(let item):
            return item.displayName
        case .stack(let stack):
            return stack.title
        }
    }

    private var entrySubtitle: String {
        switch entry {
        case .single(let item):
            var parts: [String] = [item.kind.displayName]
            if let size = item.formattedByteSize {
                parts.append(size)
            }
            if item.isManagedTemporaryFile {
                parts.append("Temporary")
            }
            return parts.joined(separator: " · ")
        case .stack(let stack):
            return stack.subtitle
        }
    }

    private func makeMenuItem(title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func quickLookTapped(_ sender: Any?) {
        callbacks.onQuickLook(entry.items.map(\.fileURL))
    }

    @objc private func copyTapped(_ sender: Any?) {
        callbacks.onCopy(entry.items.map(\.fileURL))
    }

    @objc private func shareTapped(_ sender: Any?) {
        let anchor = (sender as? NSView) ?? self
        callbacks.onShare(entry.items.map(\.fileURL), anchor)
    }

    @objc private func shareFromMenuTapped(_ sender: Any?) {
        callbacks.onShare(entry.items.map(\.fileURL), self)
    }

    @objc private func revealTapped(_ sender: Any?) {
        callbacks.onRevealInFinder(entry.items.map(\.fileURL))
    }

    @objc private func ungroupTapped(_ sender: Any?) {
        if case .stack(let stack) = entry {
            callbacks.onUngroup?(stack.id)
        }
    }

    @objc private func removeTapped(_ sender: Any?) {
        callbacks.onRemove(Set(entry.items.map(\.id)))
    }
}

// MARK: - Window Controller

/// Owns the floating Dropover-style File Shelf `NSPanel`, native drag-and-drop views,
/// fanned stack preview, expandable item list, Quick Look previewing, and Share Sheet presentation.
@MainActor
final class FileShelfWindowController: NSObject, NSWindowDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private static let cornerRadius: CGFloat = 20

    var onDropPayload: ((ShelfDropPayload) -> Bool)?
    var onDragSessionActiveChanged: ((Bool) -> Void)?
    var onDragOutCompleted: ((Set<UUID>) -> Void)?
    var onRemoveItems: ((Set<UUID>) -> Void)?
    var onGroupAll: (() -> Void)?
    var onUngroupStack: ((UUID) -> Void)?
    var onUngroupAll: (() -> Void)?
    var onClearAll: (() -> Void)?
    var onVisibilityChanged: ((Bool) -> Void)?
    var onQuickActionClicked: ((ShelfQuickAction, NSView) -> Bool)?
    var onQuickActionDropPayload: ((ShelfDropPayload, ShelfQuickAction, NSView, Bool) -> Bool)?
    var onQuickSendAddApps: (() -> Void)?
    var onQuickSendRemoveAction: ((String) -> Void)?
    var onQuickSendResetActions: (() -> Void)?
    var onQuickSendHideDock: (() -> Void)?

    private var configuration: FileShelfConfiguration
    private let stagingManager: FileShelfStagingManager
    private let quickActionsDock: FileShelfQuickActionsDockController

    private var panel: FileShelfPanel?
    private var backdropView: ShelfDropBackdropView?
    private var closeButton: ShelfCircleIconButton?
    private var expandButton: ShelfCircleIconButton?
    private var moreButton: ShelfCircleIconButton?
    private var gripPill: ShelfPillView?
    private var emptyDropView: ShelfEmptyDropView?
    private var heroCardView: ShelfHeroCardView?
    private var dropOverlayView: ShelfDropOverlayView?

    private var listContainerView: NSView?
    private var scrollView: NSScrollView?
    private var itemsStackView: NSStackView?
    private var verticalDocumentWidthConstraint: NSLayoutConstraint?
    private var listFooterView: NSView?
    private var dragAllHandle: ShelfDragAllHandleView?
    private var listCountLabel: NSTextField?

    private var currentEntries: [ShelfDisplayEntry] = []
    private var currentItems: [ShelfItem] = []
    private var activeEffectiveEdge: ShelfEdge?
    private var isExpandedList: Bool = false
    private var isPanelHovered: Bool = false
    private var visibilityGeneration: UInt64 = 0
    private var thumbnailTasks: [Task<Void, Never>] = []
    private var quickLookURLs: [URL] = []
    private var ownsQuickLookPanel: Bool = false

    init(
        configuration: FileShelfConfiguration,
        stagingManager: FileShelfStagingManager,
        quickActionExecutor: FileShelfQuickActionExecutor
    ) {
        self.configuration = configuration
        self.stagingManager = stagingManager
        self.quickActionsDock = FileShelfQuickActionsDockController(
            actions: configuration.quickSendActions,
            isDockEnabled: configuration.showQuickSendDock,
            executor: quickActionExecutor
        )
        super.init()
        wireQuickActionsDock()
    }

    private func wireQuickActionsDock() {
        quickActionsDock.onClickAction = { [weak self] action, anchor in
            self?.onQuickActionClicked?(action, anchor) ?? false
        }
        quickActionsDock.onDropPayloadToAction = { [weak self] payload, action, anchor, isFromShelf in
            self?.onQuickActionDropPayload?(payload, action, anchor, isFromShelf) ?? false
        }
        quickActionsDock.onAddAppsRequested = { [weak self] in
            self?.onQuickSendAddApps?()
        }
        quickActionsDock.onRemoveActionRequested = { [weak self] actionID in
            self?.onQuickSendRemoveAction?(actionID)
        }
        quickActionsDock.onResetActionsRequested = { [weak self] in
            self?.onQuickSendResetActions?()
        }
        quickActionsDock.onHideDockRequested = { [weak self] in
            self?.onQuickSendHideDock?()
        }
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    var isDropTargeted: Bool {
        backdropView?.isTargetedForDrop == true || quickActionsDock.isDragActive
    }

    func apply(configuration newConfiguration: FileShelfConfiguration) {
        let layoutChanged = configuration.preferredEdge != newConfiguration.preferredEdge
            || configuration.sizePreset != newConfiguration.sizePreset
            || configuration.displayFollowMode != newConfiguration.displayFollowMode
        configuration = newConfiguration

        if configuration.preferredEdge.isHorizontal {
            isExpandedList = false
        }

        quickActionsDock.update(
            actions: configuration.quickSendActions,
            isDockEnabled: configuration.showQuickSendDock,
            hasStagedItems: !currentItems.isEmpty
        )

        if layoutChanged, let panel, panel.isVisible {
            activeEffectiveEdge = configuration.preferredEdge
            rebuildLayoutOrientationIfNeeded(effectiveEdge: configuration.preferredEdge)
            let anchor = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
            applyPlacement(to: panel, anchorCursor: anchor, effectiveEdge: configuration.preferredEdge)
            renderCurrentState(effectiveEdge: configuration.preferredEdge)
            quickActionsDock.reposition(relativeTo: panel, animated: false)
        }
    }

    func show(nearCursor cursor: NSPoint? = nil, forceNearCursor: Bool = false) {
        let panel = ensurePanel()
        let wasVisible = panel.isVisible
        visibilityGeneration &+= 1

        if currentItems.count < 2 {
            isExpandedList = false
        }

        let effectiveEdge: ShelfEdge = forceNearCursor ? .nearCursor : configuration.preferredEdge
        activeEffectiveEdge = effectiveEdge
        rebuildLayoutOrientationIfNeeded(effectiveEdge: effectiveEdge)
        applyPlacement(
            to: panel,
            anchorCursor: cursor ?? NSEvent.mouseLocation,
            effectiveEdge: effectiveEdge
        )
        renderCurrentState(effectiveEdge: effectiveEdge)
        quickActionsDock.update(
            actions: configuration.quickSendActions,
            isDockEnabled: configuration.showQuickSendDock,
            hasStagedItems: !currentItems.isEmpty
        )

        if !wasVisible {
            panel.alphaValue = 0.0
            // `.orderFrontRegardless()` displays the non-activating panel even over full-screen apps
            // without stealing focus from Finder or interrupting an active drag session.
            panel.orderFrontRegardless()
            animateEntrance(panel: panel)
            quickActionsDock.attach(to: panel, animated: true)
            onVisibilityChanged?(true)
        } else {
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
            quickActionsDock.attach(to: panel, animated: false)
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        dismissQuickLookIfOwned()
        visibilityGeneration &+= 1
        let expectedGeneration = visibilityGeneration

        quickActionsDock.fadeOut(duration: 0.12)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let self, let panel, self.visibilityGeneration == expectedGeneration else { return }
                self.quickActionsDock.detachAndOrderOut()
                panel.orderOut(nil)
                panel.alphaValue = 1.0
                self.isPanelHovered = false
                self.activeEffectiveEdge = nil
                self.updateFloatingChromeVisibility(animated: false)
                self.onVisibilityChanged?(false)
            }
        })
    }

    func update(entries: [ShelfDisplayEntry], allItems: [ShelfItem]) {
        currentEntries = entries
        currentItems = allItems

        quickActionsDock.update(
            actions: configuration.quickSendActions,
            isDockEnabled: configuration.showQuickSendDock,
            hasStagedItems: !allItems.isEmpty
        )

        if allItems.count < 2 && isExpandedList {
            isExpandedList = false
            if let panel, panel.isVisible {
                resizePanelInPlace(panel, expanded: false, animated: true)
            }
        }

        guard panel != nil else { return }
        renderCurrentState()
    }

    func previewFiles(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            NSSound.beep()
            return
        }
        quickLookURLs = existing

        if let previewPanel = QLPreviewPanel.shared() {
            NSApp.activate(ignoringOtherApps: true)
            let hostPanel = ensurePanel()
            if !hostPanel.isVisible {
                show(nearCursor: nil)
            }
            hostPanel.makeKeyAndOrderFront(nil)
            previewPanel.updateController()
            previewPanel.currentPreviewItemIndex = 0
            previewPanel.reloadData()
            previewPanel.makeKeyAndOrderFront(nil)
        } else {
            launchQLManageFallback(urls: existing)
        }
    }

    func copyFilesToPasteboard(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.writeObjects(urls as [NSURL])
    }

    func revealFilesInFinder(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
    }

    func shareFiles(_ urls: [URL], relativeTo anchorView: NSView) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            NSSound.beep()
            return
        }
        let picker = NSSharingServicePicker(items: existing)
        picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
    }

    func tearDown() {
        visibilityGeneration &+= 1
        activeEffectiveEdge = nil
        cancelThumbnailTasks()
        dismissQuickLookIfOwned()
        quickActionsDock.tearDown()
        panel?.orderOut(nil)
        panel?.delegate = nil
        panel?.onRequestClose = nil
        panel?.onRequestQuickLook = nil
        panel?.onRequestCopyAll = nil
        panel?.onRequestClearAll = nil
        panel?.onAcceptsPreviewPanelControl = nil
        panel?.onBeginPreviewPanelControl = nil
        panel?.onEndPreviewPanelControl = nil
        panel?.contentView = nil
        panel = nil
        backdropView = nil
        closeButton = nil
        expandButton = nil
        moreButton = nil
        gripPill = nil
        emptyDropView = nil
        heroCardView = nil
        dropOverlayView = nil
        listContainerView = nil
        scrollView = nil
        itemsStackView = nil
        verticalDocumentWidthConstraint = nil
        listFooterView = nil
        dragAllHandle = nil
        listCountLabel = nil
    }

    // MARK: - QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            quickLookURLs.count
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated {
            guard quickLookURLs.indices.contains(index) else { return nil }
            return quickLookURLs[index] as NSURL
        }
    }

    // MARK: - Animations & Placement

    private func animateEntrance(panel: FileShelfPanel) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
        }

        guard let layer = backdropView?.layer else { return }
        let midX = backdropView?.bounds.midX ?? 0
        let midY = backdropView?.bounds.midY ?? 0
        var fromTransform = CATransform3DIdentity
        fromTransform = CATransform3DTranslate(fromTransform, midX, midY, 0)
        fromTransform = CATransform3DScale(fromTransform, 0.92, 0.92, 1)
        fromTransform = CATransform3DTranslate(fromTransform, -midX, -midY, 0)

        let scaleAnim = CABasicAnimation(keyPath: "transform")
        scaleAnim.fromValue = NSValue(caTransform3D: fromTransform)
        scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        scaleAnim.duration = 0.18
        scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(scaleAnim, forKey: "shelfEntranceScale")
    }

    private func panelDimensions(for edge: ShelfEdge, expanded: Bool) -> (width: Double, height: Double) {
        if expanded && !edge.isHorizontal {
            return (
                configuration.sizePreset.expandedPanelWidth(for: edge),
                configuration.sizePreset.expandedPanelHeight(for: edge)
            )
        }
        return (
            configuration.sizePreset.panelWidth(for: edge),
            configuration.sizePreset.panelHeight(for: edge)
        )
    }

    private func applyPlacement(to panel: FileShelfPanel, anchorCursor: NSPoint?, effectiveEdge: ShelfEdge) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let cursorPoint: ShelfPoint? = anchorCursor.map {
            ShelfPoint(x: Double($0.x), y: Double($0.y))
        }

        let screenFrames = screens.map { Self.shelfRect($0.frame) }
        let targetIndex: Int
        switch configuration.displayFollowMode {
        case .followCursor:
            if let cursorPoint {
                targetIndex = ShelfPlacementCalculator.screenIndex(for: cursorPoint, in: screenFrames) ?? 0
            } else {
                targetIndex = 0
            }
        case .primaryDisplay:
            targetIndex = 0
        }

        let visibleBounds = Self.shelfRect(screens[targetIndex].visibleFrame)
        let dims = panelDimensions(for: effectiveEdge, expanded: isExpandedList)

        let target = ShelfPlacementCalculator.frame(
            edge: effectiveEdge,
            width: dims.width,
            height: dims.height,
            visibleBounds: visibleBounds,
            cursor: cursorPoint
        )

        panel.setFrame(Self.nsRect(target), display: true)
    }

    private func resizePanelInPlace(_ panel: FileShelfPanel, expanded: Bool, animated: Bool) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let currentRect = Self.shelfRect(panel.frame)
        let screenFrames = screens.map { Self.shelfRect($0.frame) }
        let center = ShelfPoint(x: currentRect.midX, y: currentRect.midY)
        let targetIndex = ShelfPlacementCalculator.screenIndex(for: center, in: screenFrames) ?? 0
        let visibleBounds = Self.shelfRect(screens[targetIndex].visibleFrame)
        let edge = activeEffectiveEdge ?? configuration.preferredEdge
        let dims = panelDimensions(for: edge, expanded: expanded)

        let nextRect = ShelfPlacementCalculator.resizedInPlace(
            from: currentRect,
            newWidth: dims.width,
            newHeight: dims.height,
            visibleBounds: visibleBounds
        )
        panel.setFrame(Self.nsRect(nextRect), display: true, animate: animated)
        quickActionsDock.reposition(relativeTo: panel, animated: animated)
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        guard let panel, notification.object as AnyObject? === panel, panel.isVisible else { return }
        quickActionsDock.reposition(relativeTo: panel, animated: false)
    }

    func windowDidResize(_ notification: Notification) {
        guard let panel, notification.object as AnyObject? === panel, panel.isVisible else { return }
        quickActionsDock.reposition(relativeTo: panel, animated: false)
    }

    // MARK: - Panel Construction

    private func ensurePanel() -> FileShelfPanel {
        if let existing = panel {
            return existing
        }

        let dims = panelDimensions(for: configuration.preferredEdge, expanded: isExpandedList)
        let newPanel = FileShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: dims.width, height: dims.height)
        )
        newPanel.delegate = self
        newPanel.contentMinSize = NSSize(width: 164, height: 150)
        newPanel.contentMaxSize = NSSize(width: 820, height: 740)
        newPanel.onRequestClose = { [weak self] in
            guard let self else { return }
            if self.quickActionsDock.isExpanded {
                self.quickActionsDock.collapse(animated: true)
            } else {
                self.hide()
            }
        }
        newPanel.onRequestQuickLook = { [weak self] in
            guard let self, !self.currentItems.isEmpty else { return }
            self.previewFiles(self.currentItems.map(\.fileURL))
        }
        newPanel.onRequestCopyAll = { [weak self] in
            guard let self, !self.currentItems.isEmpty else { return }
            _ = self.copyFilesToPasteboard(self.currentItems.map(\.fileURL))
        }
        newPanel.onRequestClearAll = { [weak self] in
            guard let self, !self.currentItems.isEmpty else { return }
            self.onClearAll?()
        }
        newPanel.onAcceptsPreviewPanelControl = { [weak self] in
            !(self?.quickLookURLs.isEmpty ?? true)
        }
        newPanel.onBeginPreviewPanelControl = { [weak self] previewPanel in
            guard let self else { return }
            self.ownsQuickLookPanel = true
            previewPanel.dataSource = self
            previewPanel.delegate = self
            previewPanel.reloadData()
        }
        newPanel.onEndPreviewPanelControl = { [weak self] previewPanel in
            guard let self else { return }
            self.ownsQuickLookPanel = false
            previewPanel.dataSource = nil
            previewPanel.delegate = nil
        }
        newPanel.contentView = buildContentView()
        self.panel = newPanel
        return newPanel
    }

    private func buildContentView() -> NSView {
        let backdrop = ShelfDropBackdropView()
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = Self.cornerRadius
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.masksToBounds = true
        backdrop.updateBorder()
        backdrop.onDropPayload = { [weak self] payload in
            self?.onDropPayload?(payload) ?? false
        }
        backdrop.onDropTargetChanged = { [weak self] targeted in
            self?.handleDropTargetChanged(targeted)
        }
        backdrop.onHoverChanged = { [weak self] hovered in
            self?.handleHoverChanged(hovered)
        }
        self.backdropView = backdrop

        // 1. Empty state drop zone
        let emptyView = ShelfEmptyDropView()
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        self.emptyDropView = emptyView

        // 2. Compact Dropover hero card (single item or fanned stack)
        let hero = ShelfHeroCardView(
            callbacks: ShelfHeroCardView.Callbacks(
                onQuickLook: { [weak self] urls in self?.previewFiles(urls) },
                onCopy: { [weak self] urls in _ = self?.copyFilesToPasteboard(urls) },
                onShare: { [weak self] urls, anchor in self?.shareFiles(urls, relativeTo: anchor) },
                onRevealInFinder: { [weak self] urls in self?.revealFilesInFinder(urls) },
                onToggleExpand: { [weak self] in self?.toggleExpandedListMode() },
                onClearAll: { [weak self] in self?.onClearAll?() },
                onDragSessionActiveChanged: { [weak self] active in self?.onDragSessionActiveChanged?(active) },
                onDragOutCompleted: { [weak self] ids in self?.onDragOutCompleted?(ids) }
            )
        )
        hero.translatesAutoresizingMaskIntoConstraints = false
        self.heroCardView = hero

        // 3. Expanded item list / horizontal strip container
        let listContainer = buildListContainer()
        listContainer.translatesAutoresizingMaskIntoConstraints = false
        self.listContainerView = listContainer

        // 4. Drop highlight overlay for occupied shelf
        let overlay = ShelfDropOverlayView()
        overlay.translatesAutoresizingMaskIntoConstraints = false
        self.dropOverlayView = overlay

        // 5. Minimal floating top controls (no heavy header bar or separator!)
        let closeBtn = ShelfCircleIconButton(
            symbolName: "xmark",
            pointSize: 9.0,
            weight: .bold,
            diameter: 20,
            tooltip: "Hide shelf (Esc)",
            target: self,
            action: #selector(closeTapped(_:))
        )
        self.closeButton = closeBtn

        let grip = ShelfPillView()
        grip.fillColor = NSColor.labelColor.withAlphaComponent(0.16)
        grip.translatesAutoresizingMaskIntoConstraints = false
        self.gripPill = grip

        let expandBtn = ShelfCircleIconButton(
            symbolName: "list.bullet",
            pointSize: 9.5,
            weight: .semibold,
            diameter: 20,
            tooltip: "Browse individual items",
            target: self,
            action: #selector(expandToggleTapped(_:))
        )
        self.expandButton = expandBtn

        let moreBtn = ShelfCircleIconButton(
            symbolName: "ellipsis",
            pointSize: 10.0,
            weight: .semibold,
            diameter: 20,
            tooltip: "Shelf actions",
            target: self,
            action: #selector(moreMenuTapped(_:))
        )
        self.moreButton = moreBtn

        let topRightControls = NSStackView(views: [expandBtn, moreBtn])
        topRightControls.orientation = .horizontal
        topRightControls.alignment = .centerY
        topRightControls.spacing = 4
        topRightControls.translatesAutoresizingMaskIntoConstraints = false

        backdrop.addSubview(emptyView)
        backdrop.addSubview(hero)
        backdrop.addSubview(listContainer)
        backdrop.addSubview(overlay)
        backdrop.addSubview(closeBtn)
        backdrop.addSubview(grip)
        backdrop.addSubview(topRightControls)

        NSLayoutConstraint.activate([
            emptyView.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 28),
            emptyView.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 12),
            emptyView.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -12),
            emptyView.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -12),

            hero.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 28),
            hero.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            hero.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            hero.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),

            listContainer.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 28),
            listContainer.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            listContainer.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            listContainer.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),

            overlay.topAnchor.constraint(equalTo: backdrop.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),

            closeBtn.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 9),
            closeBtn.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 9),

            grip.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
            grip.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
            grip.widthAnchor.constraint(equalToConstant: 28),
            grip.heightAnchor.constraint(equalToConstant: 4),

            topRightControls.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
            topRightControls.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -9)
        ])

        return backdrop
    }

    private func buildListContainer() -> NSView {
        let container = NSView()

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let document = FlippedClipDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 8, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        document.addSubview(stack)
        scroll.documentView = document

        let docWidthConstraint = document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        self.verticalDocumentWidthConstraint = docWidthConstraint

        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])

        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false

        let countLabel = NSTextField(labelWithString: "0 items")
        countLabel.font = .systemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        self.listCountLabel = countLabel

        let dragAll = ShelfDragAllHandleView()
        dragAll.itemsProvider = { [weak self] in
            self?.currentItems ?? []
        }
        dragAll.onDragSessionActiveChanged = { [weak self] active in
            self?.onDragSessionActiveChanged?(active)
        }
        dragAll.onDragOutCompleted = { [weak self] ids in
            self?.onDragOutCompleted?(ids)
        }
        dragAll.translatesAutoresizingMaskIntoConstraints = false
        self.dragAllHandle = dragAll

        let clearBtn = ShelfCircleIconButton(
            symbolName: "trash",
            pointSize: 10,
            weight: .medium,
            diameter: 24,
            tooltip: "Clear shelf (keeps original files)",
            target: self,
            action: #selector(clearTapped(_:))
        )
        clearBtn.isDestructive = true

        footer.addSubview(countLabel)
        footer.addSubview(dragAll)
        footer.addSubview(clearBtn)

        container.addSubview(scroll)
        container.addSubview(footer)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),

            footer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 36),

            countLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 12),
            countLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

            dragAll.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
            dragAll.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

            clearBtn.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -10),
            clearBtn.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])

        self.scrollView = scroll
        self.itemsStackView = stack
        self.listFooterView = footer
        rebuildLayoutOrientationIfNeeded()
        return container
    }

    private func rebuildLayoutOrientationIfNeeded(effectiveEdge: ShelfEdge? = nil) {
        guard let scrollView, let itemsStackView else { return }
        let edge = effectiveEdge ?? activeEffectiveEdge ?? configuration.preferredEdge
        if edge.isHorizontal {
            verticalDocumentWidthConstraint?.isActive = false
            scrollView.hasHorizontalScroller = true
            scrollView.hasVerticalScroller = false
            itemsStackView.orientation = .horizontal
            itemsStackView.alignment = .top
        } else {
            verticalDocumentWidthConstraint?.isActive = true
            scrollView.hasHorizontalScroller = false
            scrollView.hasVerticalScroller = true
            itemsStackView.orientation = .vertical
            itemsStackView.alignment = .leading
        }
    }

    // MARK: - Rendering

    private func renderCurrentState(effectiveEdge: ShelfEdge? = nil) {
        cancelThumbnailTasks()

        let edge = effectiveEdge ?? activeEffectiveEdge ?? configuration.preferredEdge
        let isEmpty = currentItems.isEmpty
        let useListMode = !isEmpty && (isExpandedList || edge.isHorizontal)

        emptyDropView?.isHidden = !isEmpty
        heroCardView?.isHidden = isEmpty || useListMode
        listContainerView?.isHidden = !useListMode
        dropOverlayView?.isHidden = !(backdropView?.isTargetedForDrop == true && !isEmpty)

        // Update top corner controls
        let canToggleExpand = currentItems.count >= 2 && !edge.isHorizontal
        expandButton?.isHidden = !canToggleExpand
        if isExpandedList {
            expandButton?.image = NSImage(
                systemSymbolName: "square.stack",
                accessibilityDescription: "Compact shelf card"
            )
            expandButton?.toolTip = "Compact shelf card"
        } else {
            expandButton?.image = NSImage(
                systemSymbolName: "list.bullet",
                accessibilityDescription: "Browse individual items"
            )
            expandButton?.toolTip = "Browse individual items"
        }

        moreButton?.isHidden = isEmpty
        updateFloatingChromeVisibility(animated: false)

        if isEmpty {
            return
        }

        if useListMode {
            let itemWord = currentItems.count == 1 ? "item" : "items"
            listCountLabel?.stringValue = "\(currentItems.count) \(itemWord)"
            dragAllHandle?.isHidden = currentItems.isEmpty
            renderListEntries(currentEntries, effectiveEdge: edge)
        } else {
            renderHeroCard()
        }
    }

    private func renderHeroCard() {
        guard let heroCardView else { return }
        let backingScale = panel?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let previewItems = Array(currentItems.prefix(3))
        let thumbSide: CGFloat
        switch configuration.sizePreset {
        case .compact: thumbSide = 74
        case .standard: thumbSide = 86
        case .large: thumbSide = 102
        }
        let thumbSize = CGSize(width: thumbSide, height: thumbSide)

        var fallbacks: [UUID: NSImage] = [:]
        for item in previewItems {
            fallbacks[item.id] = stagingManager.fallbackIcon(for: item, size: thumbSize)
        }

        heroCardView.configure(
            items: currentItems,
            fallbackIcons: fallbacks,
            sizePreset: configuration.sizePreset
        )

        let multiCard = previewItems.count > 1
        for (index, item) in previewItems.enumerated() {
            let itemID = item.id
            let isFramed = item.kind == .image || multiCard
            let task = Task { @MainActor [weak self, weak heroCardView] in
                guard let self, let heroCardView else { return }
                let thumb = await self.stagingManager.thumbnail(
                    for: item,
                    size: thumbSize,
                    scale: backingScale
                )
                guard !Task.isCancelled else { return }
                heroCardView.updateThumbnail(thumb, for: itemID, at: index, framed: isFramed)
            }
            thumbnailTasks.append(task)
        }
    }

    private func renderListEntries(_ entries: [ShelfDisplayEntry], effectiveEdge: ShelfEdge? = nil) {
        guard let stackView = itemsStackView, let scrollView else { return }
        cancelThumbnailTasks()
        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let edge = effectiveEdge ?? activeEffectiveEdge ?? configuration.preferredEdge
        let isHorizontal = edge.isHorizontal
        let backingScale = panel?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        for entry in entries {
            let leadItem = entry.items[0]
            let fallback = stagingManager.fallbackIcon(for: leadItem, size: CGSize(width: 36, height: 36))
            let callbacks = ShelfDraggableEntryView.Callbacks(
                onQuickLook: { [weak self] urls in self?.previewFiles(urls) },
                onCopy: { [weak self] urls in _ = self?.copyFilesToPasteboard(urls) },
                onShare: { [weak self] urls, anchor in self?.shareFiles(urls, relativeTo: anchor) },
                onRevealInFinder: { [weak self] urls in self?.revealFilesInFinder(urls) },
                onUngroup: { [weak self] groupID in self?.onUngroupStack?(groupID) },
                onRemove: { [weak self] ids in self?.onRemoveItems?(ids) },
                onDragSessionActiveChanged: { [weak self] active in self?.onDragSessionActiveChanged?(active) },
                onDragOutCompleted: { [weak self] ids in self?.onDragOutCompleted?(ids) }
            )

            let row = ShelfDraggableEntryView(entry: entry, initialIcon: fallback, callbacks: callbacks)
            row.translatesAutoresizingMaskIntoConstraints = false
            stackView.addArrangedSubview(row)
            if isHorizontal {
                row.widthAnchor.constraint(equalToConstant: 204).isActive = true
            } else {
                row.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -20).isActive = true
            }

            let task = Task { @MainActor [weak self, weak row] in
                guard let self, let row else { return }
                let thumb = await self.stagingManager.thumbnail(
                    for: leadItem,
                    size: CGSize(width: 36, height: 36),
                    scale: backingScale
                )
                guard !Task.isCancelled else { return }
                row.setThumbnail(thumb)
            }
            thumbnailTasks.append(task)
        }

        scrollView.documentView?.layoutSubtreeIfNeeded()
    }

    private func handleDropTargetChanged(_ targeted: Bool) {
        emptyDropView?.isDropTargeted = targeted
        dropOverlayView?.isHidden = !(targeted && !currentItems.isEmpty)
    }

    private func handleHoverChanged(_ hovered: Bool) {
        isPanelHovered = hovered
        heroCardView?.isHovered = hovered
        updateFloatingChromeVisibility(animated: true)
    }

    private func updateFloatingChromeVisibility(animated: Bool) {
        let isEmpty = currentItems.isEmpty
        let closeAlpha: CGFloat = isPanelHovered ? 1.0 : (isEmpty ? 0.55 : 0.25)
        let rightAlpha: CGFloat = isPanelHovered ? 1.0 : (isExpandedList ? 0.75 : 0.25)
        let gripAlpha: CGFloat = isPanelHovered ? 0.95 : 0.45

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                closeButton?.animator().alphaValue = closeAlpha
                expandButton?.animator().alphaValue = rightAlpha
                moreButton?.animator().alphaValue = rightAlpha
                gripPill?.animator().alphaValue = gripAlpha
            }
        } else {
            closeButton?.alphaValue = closeAlpha
            expandButton?.alphaValue = rightAlpha
            moreButton?.alphaValue = rightAlpha
            gripPill?.alphaValue = gripAlpha
        }
    }

    private func toggleExpandedListMode() {
        let edge = activeEffectiveEdge ?? configuration.preferredEdge
        guard currentItems.count >= 2, !edge.isHorizontal else { return }
        isExpandedList.toggle()
        if let panel, panel.isVisible {
            resizePanelInPlace(panel, expanded: isExpandedList, animated: true)
        }
        renderCurrentState(effectiveEdge: edge)
    }

    private func cancelThumbnailTasks() {
        for task in thumbnailTasks {
            task.cancel()
        }
        thumbnailTasks.removeAll()
    }

    // MARK: - Quick Look Helpers

    private func dismissQuickLookIfOwned() {
        quickLookURLs.removeAll()
        guard ownsQuickLookPanel,
              QLPreviewPanel.sharedPreviewPanelExists(),
              let previewPanel = QLPreviewPanel.shared()
        else { return }
        ownsQuickLookPanel = false
        previewPanel.orderOut(nil)
    }

    private func launchQLManageFallback(urls: [URL]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        process.arguments = ["-p"] + urls.map(\.path)
        try? process.run()
    }

    // MARK: - Top Control Actions

    @objc private func closeTapped(_ sender: Any?) {
        hide()
    }

    @objc private func expandToggleTapped(_ sender: Any?) {
        toggleExpandedListMode()
    }

    @objc private func moreMenuTapped(_ sender: NSButton) {
        let menu = NSMenu()

        if !currentItems.isEmpty {
            menu.addItem(makeActionMenuItem(title: "Quick Look", action: #selector(quickLookAllTapped(_:))))
            menu.addItem(makeActionMenuItem(title: currentItems.count > 1 ? "Copy All" : "Copy", action: #selector(copyAllTapped(_:))))
            menu.addItem(makeActionMenuItem(title: "Share…", action: #selector(shareAllTapped(_:))))
            menu.addItem(makeActionMenuItem(title: "Reveal in Finder", action: #selector(revealAllTapped(_:))))
        }

        if currentItems.count >= 2 {
            menu.addItem(.separator())
            let edge = activeEffectiveEdge ?? configuration.preferredEdge
            if !edge.isHorizontal {
                let title = isExpandedList ? "Compact Card View" : "Browse Individual Items"
                menu.addItem(makeActionMenuItem(title: title, action: #selector(expandToggleTapped(_:))))
            }
            let hasStack = currentEntries.contains { $0.isStack }
            let groupTitle = hasStack ? "Ungroup All Stacks" : "Group All into Stack"
            menu.addItem(makeActionMenuItem(title: groupTitle, action: #selector(groupToggleTapped(_:))))
        }

        if !currentItems.isEmpty {
            menu.addItem(.separator())
            menu.addItem(makeActionMenuItem(title: "Clear Shelf", action: #selector(clearTapped(_:))))
        }

        menu.addItem(makeActionMenuItem(title: "Hide Shelf", action: #selector(closeTapped(_:))))

        let location = NSPoint(x: 0, y: sender.bounds.height + 4)
        menu.popUp(positioning: nil, at: location, in: sender)
    }

    private func makeActionMenuItem(title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func quickLookAllTapped(_ sender: Any?) {
        previewFiles(currentItems.map(\.fileURL))
    }

    @objc private func copyAllTapped(_ sender: Any?) {
        _ = copyFilesToPasteboard(currentItems.map(\.fileURL))
    }

    @objc private func shareAllTapped(_ sender: Any?) {
        guard let anchor = moreButton ?? backdropView else { return }
        shareFiles(currentItems.map(\.fileURL), relativeTo: anchor)
    }

    @objc private func revealAllTapped(_ sender: Any?) {
        revealFilesInFinder(currentItems.map(\.fileURL))
    }

    @objc private func groupToggleTapped(_ sender: Any?) {
        if currentEntries.contains(where: { $0.isStack }) {
            onUngroupAll?()
        } else {
            onGroupAll?()
        }
    }

    @objc private func clearTapped(_ sender: Any?) {
        onClearAll?()
    }

    // MARK: - Geometry Conversions

    private static func shelfRect(_ rect: NSRect) -> ShelfRect {
        ShelfRect(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )
    }

    private static func nsRect(_ rect: ShelfRect) -> NSRect {
        NSRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }
}
