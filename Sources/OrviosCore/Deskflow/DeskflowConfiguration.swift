import Foundation

/// How the pinned Deskflow menu bar item displays text alongside its icon.
public enum DeskflowMenuBarLabelStyle: String, Codable, CaseIterable, Equatable, Sendable {
    /// Shows compact role/state text (`Server`, `Client`, `Off`) next to the icon.
    case compactStatus
    /// Icon-only menu bar presentation.
    case iconOnly

    public var displayName: String {
        switch self {
        case .compactStatus:
            return "Compact Status"
        case .iconOnly:
            return "Icon Only"
        }
    }
}

/// Persisted user settings for the Deskflow integration utility.
public struct DeskflowConfiguration: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var launchMode: DeskflowLaunchMode
    public var menuBarLabelStyle: DeskflowMenuBarLabelStyle
    public var toggleShortcut: GlobalHotkey?

    /// Optional overrides used primarily when running headless `deskflow-core` or when
    /// Deskflow's local preferences are blocked or unconfigured.
    public var preferredRoleOverride: DeskflowRole?
    public var customScreenName: String?
    public var customServerAddress: String?
    public var customServerConfigPath: String?

    public init(
        isEnabled: Bool = true,
        launchMode: DeskflowLaunchMode = .app,
        menuBarLabelStyle: DeskflowMenuBarLabelStyle = .compactStatus,
        toggleShortcut: GlobalHotkey? = nil,
        preferredRoleOverride: DeskflowRole? = nil,
        customScreenName: String? = nil,
        customServerAddress: String? = nil,
        customServerConfigPath: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.launchMode = launchMode
        self.menuBarLabelStyle = menuBarLabelStyle
        self.toggleShortcut = toggleShortcut
        self.preferredRoleOverride = preferredRoleOverride
        self.customScreenName = customScreenName
        self.customServerAddress = customServerAddress
        self.customServerConfigPath = customServerConfigPath
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case launchMode
        case menuBarLabelStyle
        case toggleShortcut
        case preferredRoleOverride
        case customScreenName
        case customServerAddress
        case customServerConfigPath
    }

    /// Tolerant decoding so missing or newly added keys fall back cleanly to defaults.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.launchMode = try container.decodeIfPresent(DeskflowLaunchMode.self, forKey: .launchMode) ?? .app
        self.menuBarLabelStyle = try container.decodeIfPresent(DeskflowMenuBarLabelStyle.self, forKey: .menuBarLabelStyle) ?? .compactStatus
        self.toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
        self.preferredRoleOverride = try container.decodeIfPresent(DeskflowRole.self, forKey: .preferredRoleOverride)
        self.customScreenName = try container.decodeIfPresent(String.self, forKey: .customScreenName)
        self.customServerAddress = try container.decodeIfPresent(String.self, forKey: .customServerAddress)
        self.customServerConfigPath = try container.decodeIfPresent(String.self, forKey: .customServerConfigPath)
    }

    /// Resolves the active role taking any non-unconfigured override into account.
    public func effectiveRole(detected: DeskflowRole) -> DeskflowRole {
        if let override = preferredRoleOverride, override != .unconfigured {
            return override
        }
        return detected
    }

    public func effectiveServerAddress(detected: String?) -> String? {
        if let custom = Self.trimmedNonEmpty(customServerAddress) {
            return custom
        }
        return Self.trimmedNonEmpty(detected)
    }

    public func effectiveScreenName(detected: String?, fallback: String? = nil) -> String? {
        if let custom = Self.trimmedNonEmpty(customScreenName) {
            return custom
        }
        if let detected = Self.trimmedNonEmpty(detected) {
            return detected
        }
        return Self.trimmedNonEmpty(fallback)
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}
