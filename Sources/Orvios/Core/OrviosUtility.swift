import Foundation
import OrviosCore
import SwiftUI

@MainActor
public protocol OrviosUtility: AnyObject {
    var descriptor: UtilityDescriptor { get }
    var isEnabled: Bool { get set }
    var healthState: UtilityHealthState { get }
    var requiresAccessibilityPermission: Bool { get }
    var onStateChange: (() -> Void)? { get set }

    func start()
    func stop()
    func toggle()
    func refreshPermissions()

    func makePopoverView(openSettings: @escaping () -> Void) -> AnyView
    func makeSettingsView() -> AnyView
}

public extension OrviosUtility {
    var id: String { descriptor.id }

    func toggle() {
        isEnabled.toggle()
    }
}
