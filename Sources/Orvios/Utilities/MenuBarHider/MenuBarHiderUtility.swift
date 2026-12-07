import AppKit
import CoreGraphics
import Foundation
import Observation
import OrviosCore
import SwiftUI

@MainActor
@Observable
public final class MenuBarHiderUtility: OrviosUtility {
    private static let configStorageKey = "orvios.menuBarHider.configuration"

    public let descriptor = UtilityDescriptor(
        id: "menu-bar-hider",
        name: "Menu Bar Hider",
        shortName: "Bar Hider",
        subtitle: "Collapse third-party menu bar icons behind a divider",
        symbolName: "menubar.arrow.up.rectangle"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onStateToggled: ((MenuBarRevealState) -> Void)?
    @ObservationIgnored
    public var onOpenSettingsRequested: (() -> Void)? {
        didSet {
            syncOpenSettingsHandler()
        }
    }

    public var configuration: MenuBarHiderConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var revealState: MenuBarRevealState = .collapsed
    public private(set) var hasScreenRecordingPermission: Bool = false
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private let separatorController = MenuBarSeparatorController()
    @ObservationIgnored
    private let floatingBarController = MenuBarFloatingBarController()
    @ObservationIgnored
    private var stateMachine = MenuBarHiderStateMachine()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var cachedOpenSettings: (() -> Void)?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        isEnabled ? .active : .disabled
    }

    public var statusLine: String {
        guard isEnabled else {
            return "Menu bar hider off"
        }
        switch revealState {
        case .collapsed:
            return "Hidden icons collapsed"
        case .expandedHidden:
            return "Hidden icons shown"
        case .expandedAll:
            return "All icons shown"
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.configuration = Self.loadConfiguration(from: defaults)
        self.hasScreenRecordingPermission = CGPreflightScreenCaptureAccess()

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            self?.toggleHiddenIcons()
        }

        self.separatorController.onToggleHidden = { [weak self] in
            self?.toggleHiddenIcons()
        }
        self.separatorController.onToggleAll = { [weak self] in
            self?.toggleAllIcons()
        }
        self.separatorController.onHoverExpand = { [weak self] in
            self?.handleHoverExpand()
        }
        self.separatorController.onAutoRehideDue = { [weak self] in
            self?.handleAutoRehideDue()
        }
        self.separatorController.onClickOutside = { [weak self] in
            self?.collapseNow()
        }
        self.separatorController.shouldIgnoreOutsideClick = { [weak self] point in
            self?.floatingBarController.contains(screenPoint: point) ?? false
        }
        syncOpenSettingsHandler()
    }

    // MARK: - OrviosUtility

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        refreshPermissions()
        reconcileHotkey()
        if configuration.isEnabled {
            applyCurrentState(notifyToggle: false)
        } else {
            separatorController.stop()
            floatingBarController.dismiss()
        }
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        hotkeyManager.unregister()
        floatingBarController.dismiss()
        separatorController.stop()
        _ = stateMachine.collapse()
        revealState = .collapsed
    }

    public func refreshPermissions() {
        let granted = CGPreflightScreenCaptureAccess()
        if granted != hasScreenRecordingPermission {
            hasScreenRecordingPermission = granted
            onStateChange?()
        }
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        cachedOpenSettings = openSettings
        syncOpenSettingsHandler()
        return AnyView(
            MenuBarHiderPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            MenuBarHiderSettingsView(utility: self)
        )
    }

    // MARK: - Actions

    public func toggleHiddenIcons() {
        guard configuration.isEnabled else { return }
        _ = stateMachine.toggleHidden()
        applyCurrentState(notifyToggle: true)
    }

    public func toggleAllIcons() {
        guard configuration.isEnabled else { return }
        _ = stateMachine.toggleAll(useAlwaysHiddenSection: configuration.useAlwaysHiddenSection)
        applyCurrentState(notifyToggle: true)
    }

    public func collapseNow() {
        let previous = stateMachine.state
        _ = stateMachine.collapse()
        applyCurrentState(notifyToggle: previous != stateMachine.state)
    }

    public func requestScreenRecordingPermission() {
        let granted = CGRequestScreenCaptureAccess()
        hasScreenRecordingPermission = granted || CGPreflightScreenCaptureAccess()
        if !hasScreenRecordingPermission {
            openScreenRecordingSettings()
        }
        onStateChange?()
    }

    public func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Private

    private func handleHoverExpand() {
        guard configuration.isEnabled, configuration.expandOnHover else { return }
        let previous = stateMachine.state
        let next = stateMachine.expandFromHover()
        guard next != previous else { return }
        applyCurrentState(notifyToggle: true)
    }

    private func handleAutoRehideDue() {
        guard stateMachine.evaluateAutoRehide(now: Date()) else { return }
        applyCurrentState(notifyToggle: true)
    }

    private func handleConfigurationChange(
        from oldValue: MenuBarHiderConfiguration,
        to newValue: MenuBarHiderConfiguration
    ) {
        if newValue.isEnabled != oldValue.isEnabled
            || newValue.toggleShortcut != oldValue.toggleShortcut {
            reconcileHotkey()
        }

        if !newValue.isEnabled {
            _ = stateMachine.collapse()
            revealState = .collapsed
            floatingBarController.dismiss()
            separatorController.stop()
            onStateChange?()
            return
        }

        if !oldValue.isEnabled && newValue.isEnabled {
            _ = stateMachine.collapse()
        }

        if newValue.useAlwaysHiddenSection != oldValue.useAlwaysHiddenSection {
            _ = stateMachine.reconcile(useAlwaysHiddenSection: newValue.useAlwaysHiddenSection)
        }

        if !newValue.useFloatingBarForNotch {
            floatingBarController.dismiss()
        } else if !oldValue.useFloatingBarForNotch {
            hasScreenRecordingPermission = CGPreflightScreenCaptureAccess()
        }

        if isStarted {
            applyCurrentState(notifyToggle: false)
        } else {
            revealState = stateMachine.state
            onStateChange?()
        }
    }

    private func applyCurrentState(notifyToggle: Bool) {
        let currentState = stateMachine.state
        revealState = currentState

        guard configuration.isEnabled else {
            floatingBarController.dismiss()
            separatorController.stop()
            onStateChange?()
            return
        }

        let deadline = stateMachine.scheduleAutoRehide(now: Date(), config: configuration)
        if isStarted {
            separatorController.apply(
                state: currentState,
                configuration: configuration,
                autoRehideDeadline: deadline
            )

            if currentState.isExpanded && configuration.useFloatingBarForNotch {
                let granted = CGPreflightScreenCaptureAccess()
                hasScreenRecordingPermission = granted
                if granted {
                    floatingBarController.showMenuBarPreview(
                        toggleButtonScreenRect: separatorController.toggleButtonScreenRect
                    )
                } else {
                    floatingBarController.dismiss()
                }
            } else {
                floatingBarController.dismiss()
            }
        }

        onStateChange?()
        if notifyToggle {
            onStateToggled?(currentState)
        }
    }

    private func syncOpenSettingsHandler() {
        let hasHandler = onOpenSettingsRequested != nil || cachedOpenSettings != nil
        if hasHandler {
            separatorController.onOpenSettings = { [weak self] in
                guard let self else { return }
                if let handler = self.onOpenSettingsRequested ?? self.cachedOpenSettings {
                    handler()
                }
            }
        } else {
            separatorController.onOpenSettings = nil
        }
    }

    private func reconcileHotkey() {
        let shortcut = (isStarted && configuration.isEnabled) ? configuration.toggleShortcut : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func persistConfiguration() {
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: Self.configStorageKey)
        }
    }

    private static func loadConfiguration(from defaults: UserDefaults) -> MenuBarHiderConfiguration {
        guard let data = defaults.data(forKey: configStorageKey),
              let decoded = try? JSONDecoder().decode(MenuBarHiderConfiguration.self, from: data)
        else {
            return MenuBarHiderConfiguration()
        }
        return decoded
    }
}
