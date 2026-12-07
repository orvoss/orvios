import Foundation

/// Reveal state for hidden third-party menu bar icons.
public enum MenuBarRevealState: String, Codable, Equatable, Hashable, Sendable {
    case collapsed
    case expandedHidden
    case expandedAll

    /// `true` when at least the primary hidden section is currently revealed.
    public var isExpanded: Bool {
        self != .collapsed
    }

    /// `true` when both the primary hidden section and the always-hidden section are revealed.
    public var showsAlwaysHidden: Bool {
        self == .expandedAll
    }
}

/// Target widths (in points) for the hidden and optional always-hidden `NSStatusItem` dividers.
public struct MenuBarDividerLengths: Equatable, Sendable {
    public let hidden: Double
    public let alwaysHidden: Double?

    public init(hidden: Double, alwaysHidden: Double?) {
        self.hidden = hidden
        self.alwaysHidden = alwaysHidden
    }
}

/// Pure, deterministic state machine governing Menu Bar Hider reveal transitions,
/// divider spacer widths, and auto-rehide deadlines.
public struct MenuBarHiderStateMachine: Equatable, Sendable {
    /// Width of a visible divider item while its section is expanded.
    public static let compactDividerLength: Double = 16.0
    /// Transparent spacer width pushing icons to the left of the divider off-screen while collapsed.
    public static let collapsedSpacerLength: Double = 10_000.0

    public private(set) var state: MenuBarRevealState
    public private(set) var scheduledAutoRehideDeadline: Date?

    public init(initialState: MenuBarRevealState = .collapsed) {
        self.state = initialState
        self.scheduledAutoRehideDeadline = nil
    }

    // MARK: - Divider Lengths

    /// Computes the width for the primary hidden divider in the given reveal state.
    public static func hiddenDividerLength(for state: MenuBarRevealState) -> Double {
        switch state {
        case .collapsed:
            return collapsedSpacerLength
        case .expandedHidden, .expandedAll:
            return compactDividerLength
        }
    }

    /// Computes the width for the optional always-hidden divider in the given reveal state.
    /// Returns `nil` when `useAlwaysHiddenSection` is `false`.
    public static func alwaysHiddenDividerLength(
        for state: MenuBarRevealState,
        useAlwaysHiddenSection: Bool
    ) -> Double? {
        guard useAlwaysHiddenSection else { return nil }
        switch state {
        case .collapsed, .expandedHidden:
            return collapsedSpacerLength
        case .expandedAll:
            return compactDividerLength
        }
    }

    /// Current divider length for the primary hidden divider.
    public var hiddenDividerLength: Double {
        Self.hiddenDividerLength(for: state)
    }

    /// Current divider length for the optional always-hidden divider.
    public func alwaysHiddenDividerLength(useAlwaysHiddenSection: Bool) -> Double? {
        Self.alwaysHiddenDividerLength(for: state, useAlwaysHiddenSection: useAlwaysHiddenSection)
    }

    /// Current divider lengths for both sections based on configuration.
    public func dividerLengths(useAlwaysHiddenSection: Bool) -> MenuBarDividerLengths {
        MenuBarDividerLengths(
            hidden: Self.hiddenDividerLength(for: state),
            alwaysHidden: Self.alwaysHiddenDividerLength(
                for: state,
                useAlwaysHiddenSection: useAlwaysHiddenSection
            )
        )
    }

    // MARK: - Transitions

    /// Toggles between collapsed and showing the primary hidden icons.
    /// Calling this from either `.expandedHidden` or `.expandedAll` collapses back to `.collapsed`.
    @discardableResult
    public mutating func toggleHidden() -> MenuBarRevealState {
        switch state {
        case .collapsed:
            state = .expandedHidden
        case .expandedHidden, .expandedAll:
            state = .collapsed
            scheduledAutoRehideDeadline = nil
        }
        return state
    }

    /// Toggles revealing all icons (including the always-hidden tier when enabled).
    /// When `useAlwaysHiddenSection` is `false`, falls back to `toggleHidden()`.
    @discardableResult
    public mutating func toggleAll(useAlwaysHiddenSection: Bool = true) -> MenuBarRevealState {
        guard useAlwaysHiddenSection else {
            return toggleHidden()
        }
        switch state {
        case .collapsed, .expandedHidden:
            state = .expandedAll
        case .expandedAll:
            state = .collapsed
            scheduledAutoRehideDeadline = nil
        }
        return state
    }

    /// Immediately collapses all hidden sections and clears any pending auto-rehide deadline.
    @discardableResult
    public mutating func collapse() -> MenuBarRevealState {
        state = .collapsed
        scheduledAutoRehideDeadline = nil
        return state
    }

    /// Expands the primary hidden section when triggered by hovering over the toggle item.
    /// If already expanded (either hidden or all), preserves the current expanded state.
    @discardableResult
    public mutating func expandFromHover() -> MenuBarRevealState {
        if state == .collapsed {
            state = .expandedHidden
        }
        return state
    }

    /// Reconciles the current state when the always-hidden section setting changes.
    @discardableResult
    public mutating func reconcile(useAlwaysHiddenSection: Bool) -> MenuBarRevealState {
        if !useAlwaysHiddenSection && state == .expandedAll {
            state = .expandedHidden
        }
        return state
    }

    // MARK: - Auto-Rehide

    /// Whether an auto-rehide timer should be scheduled for the current state and configuration.
    public func shouldScheduleAutoRehide(config: MenuBarHiderConfiguration) -> Bool {
        config.autoRehideEnabled && state.isExpanded
    }

    /// Computes the auto-rehide deadline relative to `now`, or `nil` if auto-rehide should not be scheduled.
    public func autoRehideDeadline(now: Date, config: MenuBarHiderConfiguration) -> Date? {
        guard shouldScheduleAutoRehide(config: config) else {
            return nil
        }
        let delay = MenuBarHiderConfiguration.clampAutoRehideDelay(config.autoRehideDelaySeconds)
        return now.addingTimeInterval(delay)
    }

    /// Schedules (or clears) the stored `scheduledAutoRehideDeadline` based on `now` and `config`.
    @discardableResult
    public mutating func scheduleAutoRehide(now: Date, config: MenuBarHiderConfiguration) -> Date? {
        let deadline = autoRehideDeadline(now: now, config: config)
        self.scheduledAutoRehideDeadline = deadline
        return deadline
    }

    /// Clears any active auto-rehide deadline without changing the reveal state.
    public mutating func clearAutoRehideDeadline() {
        scheduledAutoRehideDeadline = nil
    }

    /// Evaluates whether the scheduled auto-rehide deadline has elapsed at `now`.
    /// Collapses to `.collapsed` and returns `true` when auto-rehide fires.
    @discardableResult
    public mutating func evaluateAutoRehide(now: Date) -> Bool {
        guard state.isExpanded, let deadline = scheduledAutoRehideDeadline, now >= deadline else {
            return false
        }
        state = .collapsed
        scheduledAutoRehideDeadline = nil
        return true
    }
}
