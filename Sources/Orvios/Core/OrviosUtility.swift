import AppKit
import Foundation
import OrviosCore
import SwiftUI

public extension Notification.Name {
    /// Posted by a utility when it needs any open orvios menu bar popover to dismiss immediately
    /// (for example, before triggering an external popup like Maccy or focusing a floating note).
    static let orviosRequestDismissPopover = Notification.Name("orvios.requestDismissPopover")
}

@MainActor
public protocol OrviosUtility: AnyObject {
    var descriptor: UtilityDescriptor { get }
    var isEnabled: Bool { get set }
    var healthState: UtilityHealthState { get }
    var requiresAccessibilityPermission: Bool { get }
    var onStateChange: (() -> Void)? { get set }

    /// Optional compact text displayed next to the utility's icon when pinned to the menu bar
    /// (e.g. `"342 Mbps"` or `"80%"`). Return `nil` for icon-only presentation.
    var menuBarTitle: String? { get }

    /// Optional SF Symbol name override when pinned to the menu bar. Defaults to `descriptor.symbolName`.
    var menuBarSymbolName: String { get }

    /// Optional custom template `NSImage` override when pinned to the menu bar (e.g. a monochrome team crest).
    /// Return `nil` to fall back to `menuBarSymbolName`.
    var menuBarImage: NSImage? { get }

    /// Stable cache key describing `menuBarImage` so the status bar only updates when the image changes.
    var menuBarImageKey: String? { get }

    /// When `true`, clicking the utility's tile or pinned menu bar icon triggers `performDirectAction()`
    /// immediately instead of opening its popover (right-click or Option-click still opens controls).
    var prefersDirectTileAction: Bool { get }

    func start()
    func stop()
    func toggle()
    func refreshPermissions()
    func performDirectAction()

    func makePopoverView(openSettings: @escaping () -> Void) -> AnyView
    func makeSettingsView() -> AnyView
}

public extension OrviosUtility {
    var id: String { descriptor.id }
    var menuBarTitle: String? { nil }
    var menuBarSymbolName: String { descriptor.symbolName }
    var menuBarImage: NSImage? { nil }
    var menuBarImageKey: String? { nil }
    var prefersDirectTileAction: Bool { false }

    func toggle() {
        isEnabled.toggle()
    }

    func performDirectAction() {}
}
