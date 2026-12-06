import Foundation

public enum UtilityHealthState: Equatable, Sendable {
    case active
    case disabled
    case needsPermission(String)
    case error(String)

    public var isHealthyActive: Bool {
        if case .active = self { return true }
        return false
    }

    public var needsAttention: Bool {
        switch self {
        case .needsPermission, .error:
            return true
        case .active, .disabled:
            return false
        }
    }

    public var statusLabel: String {
        switch self {
        case .active:
            return "Active"
        case .disabled:
            return "Off"
        case .needsPermission(let detail):
            return detail
        case .error(let message):
            return message
        }
    }
}

public struct UtilityDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let shortName: String
    public let subtitle: String
    public let symbolName: String

    public init(
        id: String,
        name: String,
        shortName: String,
        subtitle: String,
        symbolName: String
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.subtitle = subtitle
        self.symbolName = symbolName
    }
}
