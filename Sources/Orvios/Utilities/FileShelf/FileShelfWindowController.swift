import AppKit
import Foundation
import OrviosCore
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
private protocol ShelfDragOrigin: AnyObject {}

// MARK: - Supporting AppKit Views

/// Flipped document container so vertical stack items anchor at the top of `NSScrollView`.
@MainActor
private final class FlippedClipDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Small pill badge used for item count and stack count.
@MainActor
private final class ShelfPillView: NSView {
    var fillColor: NSColor = NSColor.labelColor.withAlphaComponent(0.08) {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = fillColor.cgColor
    }
}

/// Translucent floating backdrop that doubles as the native AppKit `NSDraggingDestination`.
@MainActor
private final class ShelfDropBackdropView: NSVisualEffectView {
    var onDropPayload: ((ShelfDropPayload) -> Bool)?

    private var isTargetedForDrop: Bool = false {
        didSet {
            guard isTargetedForDrop != oldValue else { return }
            updateBorder()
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
        var types: [NSPasteboard.PasteboardType] = [
            .fileURL,
            .png,
            .tiff,
            .URL,
            .string
        ]
        let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map {
            NSPasteboard.PasteboardType($0)
        }
        types.append(contentsOf: promiseTypes)
        registerForDraggedTypes(types)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isTargetedForDrop {
                layer?.borderWidth = 2.0
                layer?.borderColor = NSColor.controlAccentColor.cgColor
            } else {
                layer?.borderWidth = 0.5
                layer?.borderColor = NSColor.separatorColor.cgColor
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
        return canAcceptPasteboard(sender.draggingPasteboard) ? .copy : []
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

        let pasteboard = sender.draggingPasteboard

        // 1. Prefer direct local file URLs (stored as lightweight references without duplication).
        if let fileURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !fileURLs.isEmpty {
            return onDropPayload?(.fileURLs(fileURLs)) ?? false
        }

        // 2. Promised files (Photos, Mail attachments, browser image drags, etc.).
        if let promises = pasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self],
            options: nil
        ) as? [NSFilePromiseReceiver], !promises.isEmpty {
            return onDropPayload?(.filePromises(promises)) ?? false
        }

        // 3. Web URLs (http / https).
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           let webURL = urls.first(where: {
               let scheme = $0.scheme?.lowercased()
               return scheme == "http" || scheme == "https"
           })
        {
            let title = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))
            return onDropPayload?(.webURL(webURL, title: title)) ?? false
        }

        // 4. Raw image data (PNG or TIFF).
        if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
            return onDropPayload?(.imageData(pngData, fileExtension: "png", suggestedName: nil)) ?? false
        }
        if let tiffData = pasteboard.data(forType: .tiff), !tiffData.isEmpty {
            if let bitmap = NSBitmapImageRep(data: tiffData),
               let pngData = bitmap.representation(using: .png, properties: [:])
            {
                return onDropPayload?(.imageData(pngData, fileExtension: "png", suggestedName: nil)) ?? false
            }
            return onDropPayload?(.imageData(tiffData, fileExtension: "tiff", suggestedName: nil)) ?? false
        }

        // 5. Plain text snippets.
        if let text = pasteboard.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return onDropPayload?(.textSnippet(text)) ?? false
        }

        return false
    }

    private func canAcceptPasteboard(_ pasteboard: NSPasteboard) -> Bool {
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return true
        }
        if pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil) {
            return true
        }
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: nil) {
            return true
        }
        if pasteboard.availableType(from: [.png, .tiff, .string]) != nil {
            return true
        }
        return false
    }
}

// MARK: - Draggable "Drag All" Handle

/// Header pill that lets the user drag every staged item out as a single batch.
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

        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = .controlAccentColor
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(label)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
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
            icon.size = NSSize(width: 44, height: 44)
            let offset = CGFloat(min(index, 5)) * 4
            draggingItem.setDraggingFrame(
                NSRect(x: offset, y: offset, width: 44, height: 44),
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
        context == .outsideApplication ? [.copy, .move, .generic] : [.copy, .generic]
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

// MARK: - Draggable Entry Row / Card

/// Interactive card representing either a single `ShelfItem` or a grouped `ShelfStack`.
/// Implements `NSDraggingSource` for native drag-out to Finder, Mail, browsers, and full-screen apps.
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
    private let actionsStack = NSStackView()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered: Bool = false {
        didSet {
            guard isHovered != oldValue else { return }
            needsDisplay = true
            actionsStack.isHidden = !isHovered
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
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        let alpha: CGFloat = isHovered ? 0.11 : 0.055
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
        layer?.borderWidth = isHovered ? 0.75 : 0.5
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(isHovered ? 0.8 : 0.35).cgColor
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
            let offset = CGFloat(min(index, 4)) * 4
            draggingItem.setDraggingFrame(
                NSRect(x: offset, y: offset, width: 44, height: 44),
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

    // MARK: - NSDraggingSource

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .generic] : [.copy, .generic]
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

    // MARK: - UI Construction

    private func buildUI(initialIcon: NSImage) {
        let thumbContainer = NSView()
        thumbContainer.translatesAutoresizingMaskIntoConstraints = false

        thumbnailView.image = initialIcon
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 6
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbContainer.addSubview(thumbnailView)

        NSLayoutConstraint.activate([
            thumbContainer.widthAnchor.constraint(equalToConstant: 40),
            thumbContainer.heightAnchor.constraint(equalToConstant: 40),
            thumbnailView.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor),
            thumbnailView.topAnchor.constraint(equalTo: thumbContainer.topAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor)
        ])

        if case .stack(let stack) = entry {
            let badgeLabel = NSTextField(labelWithString: "\(stack.count)")
            badgeLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
            badgeLabel.textColor = .white
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false

            let badge = ShelfPillView()
            badge.fillColor = .controlAccentColor
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(badgeLabel)
            thumbContainer.addSubview(badge)

            NSLayoutConstraint.activate([
                badgeLabel.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 5),
                badgeLabel.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -5),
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
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitleField = NSTextField(labelWithString: entrySubtitle)
        subtitleField.font = .systemFont(ofSize: 10.5)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.lineBreakMode = .byTruncatingTail
        subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [titleField, subtitleField])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        var actionButtons: [NSView] = [
            makeMiniButton(symbol: "eye", tooltip: "Quick Look", action: #selector(quickLookTapped(_:))),
            makeMiniButton(symbol: "doc.on.doc", tooltip: "Copy", action: #selector(copyTapped(_:))),
            makeMiniButton(symbol: "square.and.arrow.up", tooltip: "Share", action: #selector(shareTapped(_:))),
            makeMiniButton(symbol: "folder", tooltip: "Reveal in Finder", action: #selector(revealTapped(_:)))
        ]
        if case .stack = entry {
            actionButtons.append(
                makeMiniButton(symbol: "rectangle.stack.badge.minus", tooltip: "Ungroup stack", action: #selector(ungroupTapped(_:)))
            )
        }
        actionButtons.append(
            makeMiniButton(symbol: "xmark", tooltip: "Remove from shelf", action: #selector(removeTapped(_:)))
        )

        actionsStack.setViews(actionButtons, in: .leading)
        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = 2
        actionsStack.isHidden = true
        actionsStack.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSStackView(views: [thumbContainer, textStack])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 10
        topRow.translatesAutoresizingMaskIntoConstraints = false

        addSubview(topRow)
        addSubview(actionsStack)

        NSLayoutConstraint.activate([
            topRow.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            topRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            topRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            actionsStack.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 4),
            actionsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            actionsStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            actionsStack.heightAnchor.constraint(equalToConstant: 20)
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

    private func makeMiniButton(symbol: String, tooltip: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 20),
            button.heightAnchor.constraint(equalToConstant: 20)
        ])
        return button
    }

    private func makeMenuItem(title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    // MARK: - Actions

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

/// Owns the floating File Shelf `NSPanel`, native drag-and-drop views, Quick Look previewing,
/// and Share Sheet presentation.
@MainActor
final class FileShelfWindowController: NSObject, NSWindowDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private static let cornerRadius: CGFloat = 14
    private static let headerHeight: CGFloat = 36

    var onDropPayload: ((ShelfDropPayload) -> Bool)?
    var onDragSessionActiveChanged: ((Bool) -> Void)?
    var onDragOutCompleted: ((Set<UUID>) -> Void)?
    var onRemoveItems: ((Set<UUID>) -> Void)?
    var onGroupAll: (() -> Void)?
    var onUngroupStack: ((UUID) -> Void)?
    var onUngroupAll: (() -> Void)?
    var onClearAll: (() -> Void)?
    var onVisibilityChanged: ((Bool) -> Void)?

    private var configuration: FileShelfConfiguration
    private let stagingManager: FileShelfStagingManager

    private var panel: FileShelfPanel?
    private var backdropView: ShelfDropBackdropView?
    private var countLabel: NSTextField?
    private var dragAllHandle: ShelfDragAllHandleView?
    private var groupButton: NSButton?
    private var clearButton: NSButton?
    private var scrollView: NSScrollView?
    private var itemsStackView: NSStackView?
    private var emptyStateView: NSView?

    private var currentEntries: [ShelfDisplayEntry] = []
    private var currentItems: [ShelfItem] = []
    private var thumbnailTasks: [Task<Void, Never>] = []
    private var quickLookURLs: [URL] = []
    private var ownsQuickLookPanel: Bool = false

    init(configuration: FileShelfConfiguration, stagingManager: FileShelfStagingManager) {
        self.configuration = configuration
        self.stagingManager = stagingManager
        super.init()
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    func apply(configuration newConfiguration: FileShelfConfiguration) {
        let layoutChanged = configuration.preferredEdge != newConfiguration.preferredEdge
            || configuration.sizePreset != newConfiguration.sizePreset
            || configuration.displayFollowMode != newConfiguration.displayFollowMode
        configuration = newConfiguration

        if layoutChanged, let panel, panel.isVisible {
            rebuildLayoutOrientationIfNeeded()
            applyPlacement(to: panel, anchorCursor: nil)
            renderEntries(currentEntries, allItems: currentItems)
        }
    }

    func show(nearCursor cursor: NSPoint? = nil) {
        let panel = ensurePanel()
        let wasVisible = panel.isVisible

        rebuildLayoutOrientationIfNeeded()
        applyPlacement(to: panel, anchorCursor: cursor ?? NSEvent.mouseLocation)
        renderEntries(currentEntries, allItems: currentItems)

        // `.orderFrontRegardless()` displays the non-activating panel even over full-screen apps
        // without stealing focus from Finder or interrupting an active drag session.
        panel.orderFrontRegardless()
        if !wasVisible {
            onVisibilityChanged?(true)
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        dismissQuickLookIfOwned()
        panel.orderOut(nil)
        onVisibilityChanged?(false)
    }

    func update(entries: [ShelfDisplayEntry], allItems: [ShelfItem]) {
        currentEntries = entries
        currentItems = allItems
        guard panel != nil else { return }
        renderEntries(entries, allItems: allItems)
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
        cancelThumbnailTasks()
        dismissQuickLookIfOwned()
        hide()
        panel?.delegate = nil
        panel?.onRequestClose = nil
        panel?.onAcceptsPreviewPanelControl = nil
        panel?.onBeginPreviewPanelControl = nil
        panel?.onEndPreviewPanelControl = nil
        panel?.contentView = nil
        panel = nil
        backdropView = nil
        countLabel = nil
        dragAllHandle = nil
        groupButton = nil
        clearButton = nil
        scrollView = nil
        itemsStackView = nil
        emptyStateView = nil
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

    // MARK: - Placement

    private func applyPlacement(to panel: FileShelfPanel, anchorCursor: NSPoint?) {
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
        let width = configuration.sizePreset.panelWidth(for: configuration.preferredEdge)
        let height = configuration.sizePreset.panelHeight(for: configuration.preferredEdge)

        let target = ShelfPlacementCalculator.frame(
            edge: configuration.preferredEdge,
            width: width,
            height: height,
            visibleBounds: visibleBounds,
            cursor: cursorPoint
        )

        panel.setFrame(Self.nsRect(target), display: true)
    }

    // MARK: - Panel Construction

    private func ensurePanel() -> FileShelfPanel {
        if let existing = panel {
            return existing
        }

        let width = configuration.sizePreset.panelWidth(for: configuration.preferredEdge)
        let height = configuration.sizePreset.panelHeight(for: configuration.preferredEdge)
        let newPanel = FileShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height)
        )
        newPanel.delegate = self
        newPanel.contentMinSize = NSSize(width: 220, height: 168)
        newPanel.contentMaxSize = NSSize(width: 960, height: 820)
        newPanel.onRequestClose = { [weak self] in
            self?.hide()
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
        backdrop.material = .popover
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
        self.backdropView = backdrop

        let header = buildHeader()
        header.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let scroll = buildScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let emptyView = buildEmptyStateView()
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        self.emptyStateView = emptyView

        backdrop.addSubview(header)
        backdrop.addSubview(separator)
        backdrop.addSubview(scroll)
        backdrop.addSubview(emptyView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: backdrop.topAnchor),
            header.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),

            separator.topAnchor.constraint(equalTo: header.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),

            emptyView.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 10),
            emptyView.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 10),
            emptyView.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -10),
            emptyView.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -10)
        ])

        return backdrop
    }

    private func buildHeader() -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        icon.contentTintColor = .controlAccentColor
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let title = NSTextField(labelWithString: "File Shelf")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let countField = NSTextField(labelWithString: "0")
        countField.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        countField.textColor = .secondaryLabelColor
        countField.translatesAutoresizingMaskIntoConstraints = false
        self.countLabel = countField

        let pill = ShelfPillView()
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(countField)
        NSLayoutConstraint.activate([
            countField.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 7),
            countField.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -7),
            countField.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2),
            countField.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2)
        ])
        pill.setContentHuggingPriority(.required, for: .horizontal)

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
        dragAll.setContentHuggingPriority(.required, for: .horizontal)
        self.dragAllHandle = dragAll

        let groupBtn = makeHeaderButton(
            symbolName: "rectangle.stack",
            tooltip: "Group all items into a stack",
            action: #selector(groupToggleTapped(_:))
        )
        self.groupButton = groupBtn

        let clearBtn = makeHeaderButton(
            symbolName: "trash",
            tooltip: "Clear shelf (keeps original files)",
            action: #selector(clearTapped(_:))
        )
        self.clearButton = clearBtn

        let closeBtn = makeHeaderButton(
            symbolName: "xmark",
            tooltip: "Hide shelf",
            action: #selector(closeTapped(_:))
        )

        let stack = NSStackView(views: [icon, title, pill, dragAll, groupBtn, clearBtn, closeBtn])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 8)
        return stack
    }

    private func buildScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        let document = FlippedClipDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        document.addSubview(stack)
        scroll.documentView = document

        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])

        self.scrollView = scroll
        self.itemsStackView = stack
        rebuildLayoutOrientationIfNeeded()
        return scroll
    }

    func windowDidResize(_ notification: Notification) {
        guard !configuration.preferredEdge.isHorizontal, !currentEntries.isEmpty else { return }
        renderEntries(currentEntries, allItems: currentItems)
    }

    private func rebuildLayoutOrientationIfNeeded() {
        guard let scrollView, let itemsStackView else { return }
        if configuration.preferredEdge.isHorizontal {
            scrollView.hasHorizontalScroller = true
            scrollView.hasVerticalScroller = false
            itemsStackView.orientation = .horizontal
            itemsStackView.alignment = .top
        } else {
            scrollView.hasHorizontalScroller = false
            scrollView.hasVerticalScroller = true
            itemsStackView.orientation = .vertical
            itemsStackView.alignment = .leading
        }
    }

    private func buildEmptyStateView() -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = 10
        container.layer?.cornerCurve = .continuous
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        container.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.03).cgColor

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "arrow.down.doc", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 24, weight: .light)
        icon.contentTintColor = .secondaryLabelColor

        let title = NSTextField(labelWithString: "Drop files here to stage")
        title.font = .systemFont(ofSize: 12.5, weight: .medium)
        title.textColor = .labelColor
        title.alignment = .center

        let subtitle = NSTextField(labelWithString: "Files, folders, images, web links, or text")
        subtitle.font = .systemFont(ofSize: 10.5)
        subtitle.textColor = .secondaryLabelColor
        subtitle.alignment = .center
        subtitle.lineBreakMode = .byWordWrapping
        subtitle.maximumNumberOfLines = 2

        let stack = NSStackView(views: [icon, title, subtitle])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -12)
        ])

        return container
    }

    private func makeHeaderButton(symbolName: String, tooltip: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22)
        ])
        return button
    }

    // MARK: - Rendering

    private func renderEntries(_ entries: [ShelfDisplayEntry], allItems: [ShelfItem]) {
        cancelThumbnailTasks()

        let count = allItems.count
        countLabel?.stringValue = "\(count)"
        dragAllHandle?.isHidden = count == 0
        clearButton?.isEnabled = count > 0

        let hasStack = entries.contains { $0.isStack }
        groupButton?.isHidden = count < 2
        if hasStack {
            groupButton?.image = NSImage(
                systemSymbolName: "rectangle.stack.badge.minus",
                accessibilityDescription: "Ungroup all stacks"
            )
            groupButton?.toolTip = "Ungroup all stacks"
        } else {
            groupButton?.image = NSImage(
                systemSymbolName: "rectangle.stack",
                accessibilityDescription: "Group all items into a stack"
            )
            groupButton?.toolTip = "Group all items into a stack"
        }

        let isEmpty = entries.isEmpty
        emptyStateView?.isHidden = !isEmpty
        scrollView?.isHidden = isEmpty

        guard let stackView = itemsStackView, let scrollView else { return }
        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let isHorizontal = configuration.preferredEdge.isHorizontal
        let cardWidth: CGFloat = isHorizontal
            ? 212
            : max(200, (panel?.frame.width ?? 296) - 20)
        let backingScale = panel?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        for entry in entries {
            let leadItem = entry.items[0]
            let fallback = stagingManager.fallbackIcon(for: leadItem, size: CGSize(width: 40, height: 40))
            let callbacks = ShelfDraggableEntryView.Callbacks(
                onQuickLook: { [weak self] urls in
                    self?.previewFiles(urls)
                },
                onCopy: { [weak self] urls in
                    _ = self?.copyFilesToPasteboard(urls)
                },
                onShare: { [weak self] urls, anchor in
                    self?.shareFiles(urls, relativeTo: anchor)
                },
                onRevealInFinder: { [weak self] urls in
                    self?.revealFilesInFinder(urls)
                },
                onUngroup: { [weak self] groupID in
                    self?.onUngroupStack?(groupID)
                },
                onRemove: { [weak self] ids in
                    self?.onRemoveItems?(ids)
                },
                onDragSessionActiveChanged: { [weak self] active in
                    self?.onDragSessionActiveChanged?(active)
                },
                onDragOutCompleted: { [weak self] ids in
                    self?.onDragOutCompleted?(ids)
                }
            )

            let card = ShelfDraggableEntryView(entry: entry, initialIcon: fallback, callbacks: callbacks)
            card.translatesAutoresizingMaskIntoConstraints = false
            card.widthAnchor.constraint(equalToConstant: cardWidth).isActive = true
            stackView.addArrangedSubview(card)

            let task = Task { @MainActor [weak self, weak card] in
                guard let self, let card else { return }
                let thumb = await self.stagingManager.thumbnail(
                    for: leadItem,
                    size: CGSize(width: 40, height: 40),
                    scale: backingScale
                )
                guard !Task.isCancelled else { return }
                card.setThumbnail(thumb)
            }
            thumbnailTasks.append(task)
        }

        scrollView.documentView?.layoutSubtreeIfNeeded()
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

    // MARK: - Header Actions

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

    @objc private func closeTapped(_ sender: Any?) {
        hide()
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
