import Foundation
import Observation
import OrviosCore

public struct RegisteredUtility: Identifiable {
    public let id: String
    public let utility: any OrviosUtility

    @MainActor
    public init(utility: any OrviosUtility) {
        self.id = utility.descriptor.id
        self.utility = utility
    }
}

@MainActor
@Observable
public final class UtilityRegistry {
    public private(set) var entries: [RegisteredUtility] = []
    public var selectedUtilityID: String?
    public private(set) var stateRevision: Int = 0

    public var onStateChanged: (() -> Void)?

    public var utilities: [any OrviosUtility] {
        entries.map(\.utility)
    }

    public init() {}

    public func register(_ utility: any OrviosUtility) {
        guard !entries.contains(where: { $0.id == utility.id }) else { return }
        utility.onStateChange = { [weak self] in
            self?.notifyStateChanged()
        }
        entries.append(RegisteredUtility(utility: utility))
        notifyStateChanged()
    }

    public func utility(withID id: String) -> (any OrviosUtility)? {
        utilities.first { $0.id == id }
    }

    public var selectedUtility: (any OrviosUtility)? {
        guard let selectedUtilityID else { return nil }
        return utility(withID: selectedUtilityID)
    }

    public func startAll() {
        for utility in utilities {
            utility.start()
        }
        notifyStateChanged()
    }

    public func stopAll() {
        for utility in utilities {
            utility.stop()
        }
        notifyStateChanged()
    }

    public func refreshAllPermissions() {
        for utility in utilities {
            utility.refreshPermissions()
        }
        notifyStateChanged()
    }

    public var activeUtilitiesCount: Int {
        utilities.filter { $0.healthState.isHealthyActive }.count
    }

    public var needsAttention: Bool {
        utilities.contains { $0.healthState.needsAttention }
    }

    public var requiresAccessibilityPermission: Bool {
        utilities.contains { $0.isEnabled && $0.requiresAccessibilityPermission }
    }

    public var statusSummary: String {
        if let attentionUtility = utilities.first(where: { $0.healthState.needsAttention }) {
            return "orvios — \(attentionUtility.descriptor.shortName): \(attentionUtility.healthState.statusLabel)"
        }
        let activeNames = utilities
            .filter { $0.healthState.isHealthyActive }
            .map { $0.descriptor.shortName }
        if activeNames.isEmpty {
            return "orvios — No utilities active"
        }
        return "orvios — \(activeNames.joined(separator: ", ")) active"
    }

    public func notifyStateChanged() {
        stateRevision &+= 1
        onStateChanged?()
    }
}
