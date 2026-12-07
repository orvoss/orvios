import AppKit

/// Borderless, resizable floating panel that hosts the quick note.
///
/// orvios runs as an `.accessory` app, so this panel is deliberately *not* a `.nonactivatingPanel`:
/// it must be able to activate the app and become the key window so typing starts immediately.
final class QuickNotePanel: NSPanel {
    /// Called for Escape (`cancelOperation:`) so the owner can save and dismiss the note.
    var onRequestClose: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .resizable],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        // `.canJoinAllSpaces` and `.moveToActiveSpace` are mutually exclusive (AppKit raises if both are set).
        // `.canJoinAllSpaces` lets the note appear on whichever Space, including full-screen ones, is active.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Escape arrives here via the responder chain, even while the text view is first responder.
    override func cancelOperation(_ sender: Any?) {
        onRequestClose?()
    }
}
