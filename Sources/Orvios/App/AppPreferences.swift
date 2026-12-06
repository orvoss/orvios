import Foundation
import Observation

public enum MenuBarIconStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case grid
    case circleGrid
    case stack
    case diamond

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .grid: return "Grid"
        case .circleGrid: return "Dots"
        case .stack: return "Layers"
        case .diamond: return "Spark"
        }
    }

    public var symbolName: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .circleGrid: return "circle.grid.2x2"
        case .stack: return "square.stack.3d.up"
        case .diamond: return "sparkle"
        }
    }

    public var activeSymbolName: String {
        switch self {
        case .grid: return "square.grid.2x2.fill"
        case .circleGrid: return "circle.grid.2x2.fill"
        case .stack: return "square.stack.3d.up.fill"
        case .diamond: return "sparkle"
        }
    }
}

public enum UtilityTileClickBehavior: String, CaseIterable, Codable, Sendable, Identifiable {
    case openControls
    case quickToggle

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openControls: return "Open Utility Controls"
        case .quickToggle: return "Toggle On / Off"
        }
    }

    public var hint: String {
        switch self {
        case .openControls:
            return "Click an icon to expand its controls. Right-click or Option-click to toggle immediately."
        case .quickToggle:
            return "Click an icon to toggle immediately. Right-click or click the details dot to expand controls."
        }
    }
}

@MainActor
@Observable
public final class AppPreferences {
    private enum Keys {
        static let menuBarIcon = "orvios.preferences.menuBarIcon"
        static let tileClickBehavior = "orvios.preferences.tileClickBehavior"
        static let autoCloseAfterQuickToggle = "orvios.preferences.autoCloseAfterQuickToggle"
        static let automaticallyCheckForUpdates = "orvios.preferences.automaticallyCheckForUpdates"
    }

    private let defaults: UserDefaults

    public var menuBarIcon: MenuBarIconStyle {
        didSet {
            defaults.set(menuBarIcon.rawValue, forKey: Keys.menuBarIcon)
            onChanged?()
        }
    }

    public var tileClickBehavior: UtilityTileClickBehavior {
        didSet {
            defaults.set(tileClickBehavior.rawValue, forKey: Keys.tileClickBehavior)
            onChanged?()
        }
    }

    public var autoCloseAfterQuickToggle: Bool {
        didSet {
            defaults.set(autoCloseAfterQuickToggle, forKey: Keys.autoCloseAfterQuickToggle)
            onChanged?()
        }
    }

    public var automaticallyCheckForUpdates: Bool {
        didSet {
            defaults.set(automaticallyCheckForUpdates, forKey: Keys.automaticallyCheckForUpdates)
            onAutoUpdatesChanged?(automaticallyCheckForUpdates)
            onChanged?()
        }
    }

    public var onChanged: (() -> Void)?
    public var onAutoUpdatesChanged: ((Bool) -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if let rawIcon = defaults.string(forKey: Keys.menuBarIcon),
           let parsed = MenuBarIconStyle(rawValue: rawIcon) {
            self.menuBarIcon = parsed
        } else {
            self.menuBarIcon = .grid
        }

        if let rawBehavior = defaults.string(forKey: Keys.tileClickBehavior),
           let parsed = UtilityTileClickBehavior(rawValue: rawBehavior) {
            self.tileClickBehavior = parsed
        } else {
            self.tileClickBehavior = .openControls
        }

        self.autoCloseAfterQuickToggle = defaults.bool(forKey: Keys.autoCloseAfterQuickToggle)

        if defaults.object(forKey: Keys.automaticallyCheckForUpdates) == nil {
            self.automaticallyCheckForUpdates = true
        } else {
            self.automaticallyCheckForUpdates = defaults.bool(forKey: Keys.automaticallyCheckForUpdates)
        }
    }
}
