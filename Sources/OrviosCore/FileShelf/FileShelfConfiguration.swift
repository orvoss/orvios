import Foundation

/// Screen edge (or cursor-relative position) where the floating File Shelf appears.
public enum ShelfEdge: String, Codable, CaseIterable, Identifiable, Sendable {
    case left
    case right
    case top
    case bottom
    case nearCursor

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .left: return "Left Edge"
        case .right: return "Right Edge"
        case .top: return "Top Edge"
        case .bottom: return "Bottom Edge"
        case .nearCursor: return "Near Cursor"
        }
    }

    /// `true` when the shelf lays out horizontally along the top or bottom edge.
    public var isHorizontal: Bool {
        switch self {
        case .top, .bottom:
            return true
        case .left, .right, .nearCursor:
            return false
        }
    }
}

/// Preset panel dimensions for the File Shelf.
public enum ShelfSizePreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case large

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Standard"
        case .large: return "Large"
        }
    }

    public func panelWidth(for edge: ShelfEdge) -> Double {
        if edge.isHorizontal {
            switch self {
            case .compact: return 420
            case .standard: return 540
            case .large: return 680
            }
        } else {
            switch self {
            case .compact: return 244
            case .standard: return 296
            case .large: return 356
            }
        }
    }

    public func panelHeight(for edge: ShelfEdge) -> Double {
        if edge.isHorizontal {
            switch self {
            case .compact: return 190
            case .standard: return 224
            case .large: return 268
            }
        } else {
            switch self {
            case .compact: return 320
            case .standard: return 410
            case .large: return 510
            }
        }
    }
}

/// Modifier key that reveals the File Shelf when held during an active drag.
public enum ShelfDragModifier: String, Codable, CaseIterable, Identifiable, Sendable {
    case option
    case command
    case shift
    case control

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .option: return "Option (⌥)"
        case .command: return "Command (⌘)"
        case .shift: return "Shift (⇧)"
        case .control: return "Control (⌃)"
        }
    }

    public var symbol: String {
        switch self {
        case .option: return "⌥"
        case .command: return "⌘"
        case .shift: return "⇧"
        case .control: return "⌃"
        }
    }
}

/// Multi-display placement behavior for the floating File Shelf.
public enum ShelfDisplayFollowMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case followCursor
    case primaryDisplay

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .followCursor: return "Follow Cursor Display"
        case .primaryDisplay: return "Primary Display Only"
        }
    }
}

/// Persistent user configuration for the File Shelf utility.
public struct FileShelfConfiguration: Codable, Equatable, Sendable {
    /// Default global toggle shortcut: ⌥⌘F (`F` is virtual key code 3).
    public static let defaultToggleShortcut = GlobalHotkey(keyCode: 3, modifiers: [.option, .command])

    public static let minEdgeHoverThresholdPoints = 4.0
    public static let maxEdgeHoverThresholdPoints = 48.0
    public static let defaultEdgeHoverThresholdPoints = 12.0

    public static let minAutoExpireMinutes = 0
    public static let maxAutoExpireMinutes = 10_080 // 7 days
    public static let supportedAutoExpireMinutes: [Int] = [0, 15, 30, 60, 240]

    /// Whether the File Shelf utility is active.
    public var isEnabled: Bool

    /// Global shortcut to toggle the floating shelf. `nil` disables the shortcut.
    public var toggleShortcut: GlobalHotkey?

    /// Reveal the shelf when dragging near the configured screen edge.
    public var revealOnEdgeHoverDuringDrag: Bool

    /// Reveal the shelf when shaking the pointer rapidly during a drag.
    public var revealOnShakeDuringDrag: Bool

    /// Reveal the shelf when holding `dragRevealModifier` during a drag.
    public var revealOnModifierDuringDrag: Bool

    /// Which modifier key triggers reveal when `revealOnModifierDuringDrag` is enabled.
    public var dragRevealModifier: ShelfDragModifier

    /// Distance in points from the screen edge that triggers edge-hover reveal.
    public var edgeHoverThresholdPoints: Double {
        didSet { edgeHoverThresholdPoints = Self.clampEdgeHoverThreshold(edgeHoverThresholdPoints) }
    }

    /// Preferred screen edge or cursor-relative placement.
    public var preferredEdge: ShelfEdge

    /// Preset panel dimensions.
    public var sizePreset: ShelfSizePreset

    /// Whether the shelf follows the display containing the cursor or stays on the primary display.
    public var displayFollowMode: ShelfDisplayFollowMode

    /// Automatically remove staged items after they are successfully dragged out.
    public var removeAfterDragOut: Bool

    /// Automatically hide the floating panel when the last item is removed.
    public var autoHideWhenEmpty: Bool

    /// Minutes after which staged items expire (`0` = never expire).
    public var autoExpireMinutes: Int {
        didSet { autoExpireMinutes = Self.clampAutoExpireMinutes(autoExpireMinutes) }
    }

    /// Persist staged item references to disk across app restarts.
    public var persistAcrossRestarts: Bool

    /// Group multi-file drops (2+ items dropped simultaneously) into a single stack.
    public var groupMultiFileDrops: Bool

    /// Clicking the File Shelf tile or pinned menu bar icon toggles the shelf directly.
    public var openShelfOnTileClick: Bool

    public init(
        isEnabled: Bool = true,
        toggleShortcut: GlobalHotkey? = FileShelfConfiguration.defaultToggleShortcut,
        revealOnEdgeHoverDuringDrag: Bool = true,
        revealOnShakeDuringDrag: Bool = true,
        revealOnModifierDuringDrag: Bool = false,
        dragRevealModifier: ShelfDragModifier = .option,
        edgeHoverThresholdPoints: Double = FileShelfConfiguration.defaultEdgeHoverThresholdPoints,
        preferredEdge: ShelfEdge = .right,
        sizePreset: ShelfSizePreset = .standard,
        displayFollowMode: ShelfDisplayFollowMode = .followCursor,
        removeAfterDragOut: Bool = true,
        autoHideWhenEmpty: Bool = true,
        autoExpireMinutes: Int = 0,
        persistAcrossRestarts: Bool = true,
        groupMultiFileDrops: Bool = true,
        openShelfOnTileClick: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.toggleShortcut = toggleShortcut
        self.revealOnEdgeHoverDuringDrag = revealOnEdgeHoverDuringDrag
        self.revealOnShakeDuringDrag = revealOnShakeDuringDrag
        self.revealOnModifierDuringDrag = revealOnModifierDuringDrag
        self.dragRevealModifier = dragRevealModifier
        self.edgeHoverThresholdPoints = Self.clampEdgeHoverThreshold(edgeHoverThresholdPoints)
        self.preferredEdge = preferredEdge
        self.sizePreset = sizePreset
        self.displayFollowMode = displayFollowMode
        self.removeAfterDragOut = removeAfterDragOut
        self.autoHideWhenEmpty = autoHideWhenEmpty
        self.autoExpireMinutes = Self.clampAutoExpireMinutes(autoExpireMinutes)
        self.persistAcrossRestarts = persistAcrossRestarts
        self.groupMultiFileDrops = groupMultiFileDrops
        self.openShelfOnTileClick = openShelfOnTileClick
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case toggleShortcut
        case revealOnEdgeHoverDuringDrag
        case revealOnShakeDuringDrag
        case revealOnModifierDuringDrag
        case dragRevealModifier
        case edgeHoverThresholdPoints
        case preferredEdge
        case sizePreset
        case displayFollowMode
        case removeAfterDragOut
        case autoHideWhenEmpty
        case autoExpireMinutes
        case persistAcrossRestarts
        case groupMultiFileDrops
        case openShelfOnTileClick
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true

        if container.contains(.toggleShortcut) {
            self.toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
        } else {
            self.toggleShortcut = Self.defaultToggleShortcut
        }

        self.revealOnEdgeHoverDuringDrag = try container.decodeIfPresent(Bool.self, forKey: .revealOnEdgeHoverDuringDrag) ?? true
        self.revealOnShakeDuringDrag = try container.decodeIfPresent(Bool.self, forKey: .revealOnShakeDuringDrag) ?? true
        self.revealOnModifierDuringDrag = try container.decodeIfPresent(Bool.self, forKey: .revealOnModifierDuringDrag) ?? false
        self.dragRevealModifier = (try? container.decodeIfPresent(ShelfDragModifier.self, forKey: .dragRevealModifier)) ?? .option

        let decodedThreshold = try container.decodeIfPresent(Double.self, forKey: .edgeHoverThresholdPoints)
            ?? Self.defaultEdgeHoverThresholdPoints
        self.edgeHoverThresholdPoints = Self.clampEdgeHoverThreshold(decodedThreshold)

        self.preferredEdge = (try? container.decodeIfPresent(ShelfEdge.self, forKey: .preferredEdge)) ?? .right
        self.sizePreset = (try? container.decodeIfPresent(ShelfSizePreset.self, forKey: .sizePreset)) ?? .standard
        self.displayFollowMode = (try? container.decodeIfPresent(ShelfDisplayFollowMode.self, forKey: .displayFollowMode)) ?? .followCursor

        self.removeAfterDragOut = try container.decodeIfPresent(Bool.self, forKey: .removeAfterDragOut) ?? true
        self.autoHideWhenEmpty = try container.decodeIfPresent(Bool.self, forKey: .autoHideWhenEmpty) ?? true
        let decodedExpire = try container.decodeIfPresent(Int.self, forKey: .autoExpireMinutes) ?? 0
        self.autoExpireMinutes = Self.clampAutoExpireMinutes(decodedExpire)
        self.persistAcrossRestarts = try container.decodeIfPresent(Bool.self, forKey: .persistAcrossRestarts) ?? true
        self.groupMultiFileDrops = try container.decodeIfPresent(Bool.self, forKey: .groupMultiFileDrops) ?? true
        self.openShelfOnTileClick = try container.decodeIfPresent(Bool.self, forKey: .openShelfOnTileClick) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(toggleShortcut, forKey: .toggleShortcut)
        try container.encode(revealOnEdgeHoverDuringDrag, forKey: .revealOnEdgeHoverDuringDrag)
        try container.encode(revealOnShakeDuringDrag, forKey: .revealOnShakeDuringDrag)
        try container.encode(revealOnModifierDuringDrag, forKey: .revealOnModifierDuringDrag)
        try container.encode(dragRevealModifier, forKey: .dragRevealModifier)
        try container.encode(edgeHoverThresholdPoints, forKey: .edgeHoverThresholdPoints)
        try container.encode(preferredEdge, forKey: .preferredEdge)
        try container.encode(sizePreset, forKey: .sizePreset)
        try container.encode(displayFollowMode, forKey: .displayFollowMode)
        try container.encode(removeAfterDragOut, forKey: .removeAfterDragOut)
        try container.encode(autoHideWhenEmpty, forKey: .autoHideWhenEmpty)
        try container.encode(autoExpireMinutes, forKey: .autoExpireMinutes)
        try container.encode(persistAcrossRestarts, forKey: .persistAcrossRestarts)
        try container.encode(groupMultiFileDrops, forKey: .groupMultiFileDrops)
        try container.encode(openShelfOnTileClick, forKey: .openShelfOnTileClick)
    }

    // MARK: - Helpers

    public var hasAnyDragTriggerEnabled: Bool {
        revealOnEdgeHoverDuringDrag || revealOnShakeDuringDrag || revealOnModifierDuringDrag
    }

    public static func expireDisplayLabel(for minutes: Int) -> String {
        switch minutes {
        case ...0:
            return "Never"
        case 60:
            return "1 hour"
        case let m where m > 60 && m % 60 == 0:
            return "\(m / 60) hours"
        default:
            return "\(minutes) minutes"
        }
    }

    public static func clampEdgeHoverThreshold(_ value: Double) -> Double {
        guard value.isFinite else { return defaultEdgeHoverThresholdPoints }
        return Swift.min(Swift.max(value, minEdgeHoverThresholdPoints), maxEdgeHoverThresholdPoints)
    }

    public static func clampAutoExpireMinutes(_ value: Int) -> Int {
        Swift.min(Swift.max(value, minAutoExpireMinutes), maxAutoExpireMinutes)
    }
}
