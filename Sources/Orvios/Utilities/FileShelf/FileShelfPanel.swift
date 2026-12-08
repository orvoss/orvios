import AppKit
import QuickLookUI

/// Floating, borderless, non-activating panel hosting the File Shelf.
///
/// Configured with `.nonactivatingPanel`, `.floating`, `.canJoinAllSpaces`, and
/// `.fullScreenAuxiliary` so it hovers over full-screen apps and follows across Spaces
/// without stealing focus from Finder or the active app during drag-and-drop.
final class FileShelfPanel: NSPanel {
    var onRequestClose: (() -> Void)?
    var onRequestQuickLook: (() -> Void)?
    var onRequestCopyAll: (() -> Void)?
    var onRequestClearAll: (() -> Void)?
    var onAcceptsPreviewPanelControl: (() -> Bool)?
    var onBeginPreviewPanelControl: ((QLPreviewPanel) -> Void)?
    var onEndPreviewPanelControl: ((QLPreviewPanel) -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onRequestClose?()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Space -> Quick Look staged items
        if event.keyCode == 49 && flags.isEmpty {
            onRequestQuickLook?()
            return
        }

        // Escape -> Hide shelf
        if event.keyCode == 53 {
            onRequestClose?()
            return
        }

        // ⌘C -> Copy all staged items
        if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "c" {
            onRequestCopyAll?()
            return
        }

        // ⌘⌫ -> Clear shelf (keeps original files)
        if flags == [.command], event.keyCode == 51 {
            onRequestClearAll?()
            return
        }

        super.keyDown(with: event)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        onAcceptsPreviewPanelControl?() ?? false
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let panel else { return }
        onBeginPreviewPanelControl?(panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let panel else { return }
        onEndPreviewPanelControl?(panel)
    }
}
