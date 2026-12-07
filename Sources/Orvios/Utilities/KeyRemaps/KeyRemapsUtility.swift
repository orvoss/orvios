import AppKit
import Foundation
import Observation
import OrviosCore
import SwiftUI

@MainActor
@Observable
public final class KeyRemapsUtility: OrviosUtility {
    private static let configStorageKey = "orvios.keyRemaps.configuration"

    public let descriptor = UtilityDescriptor(
        id: "key-remaps",
        name: "Key Remaps",
        shortName: "Key Remaps",
        subtitle: "Karabiner-lite HID remaps and Hyper Key",
        symbolName: "keyboard.badge.ellipsis"
    )

    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHotkeyToggled: ((Bool) -> Void)?

    public let permissionManager: AccessibilityPermissionManager

    public var configuration: KeyRemapsConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var isHyperTapRunning: Bool = false
    public private(set) var compiledMappings: [HIDKeyMappingPair] = []
    public private(set) var activeBackend: HIDRemapBackend = .iokit
    public private(set) var detectedKeyboards: [KeyboardDeviceDescriptor] = []
    public private(set) var matchedKeyboardCount: Int = 0
    public private(set) var lastApplyError: String?
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private let driver = HIDKeyRemapDriver()
    @ObservationIgnored
    private let hyperEventTap: HyperKeyEventTap
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var requiresAccessibilityPermission: Bool {
        configuration.requiresEventTap
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else {
            return .disabled
        }
        if configuration.requiresEventTap {
            if !permissionManager.isTrusted {
                return .needsPermission("Accessibility required for Hyper Key")
            }
            if !isHyperTapRunning {
                return .error("Hyper Key event tap paused")
            }
        }
        if let lastApplyError {
            return .error(lastApplyError)
        }
        return .active
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Remaps off"
        }
        if configuration.requiresEventTap {
            if !permissionManager.isTrusted {
                return "Accessibility required for Hyper Key"
            }
            if !isHyperTapRunning {
                return "Hyper Key event tap paused"
            }
        }
        if let lastApplyError {
            return lastApplyError
        }
        let count = compiledMappings.count
        guard count > 0 else {
            return "No active remaps"
        }
        if configuration.capsLockPreset == .hyperKey {
            let extra = max(0, count - 1)
            let tapNote = configuration.hyperTapForEscape ? " + Tap ⎋" : ""
            if extra > 0 {
                return "Hyper\(tapNote) · +\(extra) remap\(extra == 1 ? "" : "s")"
            }
            return "Hyper Key\(tapNote) · \(configuration.keyboardScope.shortLabel)"
        }
        return "\(count) remap\(count == 1 ? "" : "s") · \(configuration.keyboardScope.shortLabel)"
    }

    public var menuBarTitle: String? {
        guard configuration.isEnabled else { return nil }
        let count = compiledMappings.count
        guard count > 0 else { return nil }
        if configuration.capsLockPreset == .hyperKey && isHyperTapRunning {
            let extra = max(0, count - 1)
            return extra == 0 ? "Hyper" : "Hyper+\(extra)"
        }
        return "\(count)"
    }

    // MARK: - Lifecycle

    public init(
        permissionManager: AccessibilityPermissionManager,
        defaults: UserDefaults = .standard
    ) {
        self.permissionManager = permissionManager
        self.defaults = defaults
        let loaded = Self.loadConfiguration(from: defaults)
        self.configuration = loaded
        self.activeBackend = driver.preferredBackend
        self.hyperEventTap = HyperKeyEventTap(
            tapForEscapeEnabled: loaded.hyperTapForEscape,
            tapThresholdMs: loaded.hyperTapThresholdMs
        )

        self.hyperEventTap.onTapRunningChanged = { [weak self] running in
            guard let self else { return }
            self.isHyperTapRunning = running
            self.onStateChange?()
        }

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            guard let self else { return }
            self.isEnabled.toggle()
            self.onHotkeyToggled?(self.isEnabled)
        }
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installWakeObserver()
        reconcileHotkey()
        reconcileRuntime()
        if configuration.requiresEventTap && !permissionManager.isTrusted {
            permissionManager.startPollingIfNeeded()
        }
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        removeWakeObserver()
        hotkeyManager.unregister()
        hyperEventTap.stop()
        isHyperTapRunning = false
        let result = driver.restoreAll()
        activeBackend = result.backend
        detectedKeyboards = result.detectedKeyboards
        compiledMappings = []
        lastApplyError = nil
        onStateChange?()
    }

    public func refreshPermissions() {
        _ = permissionManager.refresh()
        if isStarted {
            reconcileRuntime()
        }
        onStateChange?()
    }

    public func requestAccessibilityPermission() {
        permissionManager.requestPermissionPrompt()
    }

    public func resetAndRequestAccessibilityPermission() {
        permissionManager.resetAndRequestPermission()
    }

    public func restartHyperTap() {
        hyperEventTap.stop()
        _ = permissionManager.refresh()
        reconcileRuntime()
        onStateChange?()
    }

    public func refreshKeyboardsAndReapply() {
        if isStarted {
            reconcileRuntime()
        } else {
            detectedKeyboards = driver.detectKeyboards()
        }
        onStateChange?()
    }

    // MARK: - Preset & Mapping Actions

    public func togglePreset(_ preset: KeyRemapQuickPreset) {
        var updated = configuration
        updated.togglePreset(preset)
        configuration = updated
    }

    public func setCapsLockPreset(_ preset: CapsLockPreset) {
        var updated = configuration
        updated.capsLockPreset = preset
        configuration = updated
    }

    public func setKeyboardScope(_ scope: KeyboardTargetScope) {
        var updated = configuration
        updated.keyboardScope = scope
        configuration = updated
    }

    @discardableResult
    public func addCustomMapping(
        source: HIDKeyCode,
        destination: HIDKeyCode,
        isEnabled: Bool = true
    ) -> Result<CustomKeyMapping, CustomKeyMappingValidationError> {
        var updated = configuration
        let result = updated.addCustomMapping(
            source: source,
            destination: destination,
            isEnabled: isEnabled
        )
        if case .success = result {
            configuration = updated
        }
        return result
    }

    @discardableResult
    public func updateCustomMapping(
        id: UUID,
        source: HIDKeyCode,
        destination: HIDKeyCode,
        isEnabled: Bool
    ) -> Result<CustomKeyMapping, CustomKeyMappingValidationError> {
        var updated = configuration
        let result = updated.updateCustomMapping(
            id: id,
            source: source,
            destination: destination,
            isEnabled: isEnabled
        )
        if case .success = result {
            configuration = updated
        }
        return result
    }

    public func setCustomMappingEnabled(id: UUID, isEnabled: Bool) {
        var updated = configuration
        updated.setCustomMappingEnabled(id: id, isEnabled: isEnabled)
        configuration = updated
    }

    public func removeCustomMapping(id: UUID) {
        var updated = configuration
        updated.removeCustomMapping(id: id)
        configuration = updated
    }

    public func resetPresets() {
        var updated = configuration
        updated.resetPresets()
        configuration = updated
    }

    public func resetAllRemapsAndRestore() {
        var updated = configuration
        updated.resetAllRemaps()
        configuration = updated
    }

    // MARK: - Views

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            KeyRemapsPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            KeyRemapsSettingsView(utility: self)
        )
    }

    // MARK: - Private Runtime Reconciliation

    private func handleConfigurationChange(
        from oldValue: KeyRemapsConfiguration,
        to newValue: KeyRemapsConfiguration
    ) {
        if newValue.toggleShortcut != oldValue.toggleShortcut {
            reconcileHotkey()
        }

        if newValue.requiresEventTap && !permissionManager.isTrusted {
            permissionManager.startPollingIfNeeded()
        }

        if isStarted {
            reconcileRuntime()
        } else {
            compiledMappings = HIDKeyMappingCompiler.compile(
                configuration: newValue,
                includeHyperHardwareMapping: false
            )
        }

        onStateChange?()
    }

    private func reconcileRuntime() {
        guard isStarted else { return }

        guard configuration.isEnabled else {
            hyperEventTap.stop()
            isHyperTapRunning = false
            compiledMappings = []
            let restoreResult = driver.restoreAll()
            activeBackend = restoreResult.backend
            detectedKeyboards = restoreResult.detectedKeyboards
            matchedKeyboardCount = 0
            lastApplyError = restoreResult.errorMessage
            return
        }

        // 1. Reconcile dual-role Hyper Key CGEventTap first so Caps Lock is only remapped to F18
        // in hardware when the event tap is actively running to intercept it.
        if configuration.requiresEventTap {
            hyperEventTap.updateSettings(
                isActive: permissionManager.isTrusted,
                tapForEscapeEnabled: configuration.hyperTapForEscape,
                tapThresholdMs: configuration.hyperTapThresholdMs
            )
            if permissionManager.isTrusted {
                isHyperTapRunning = hyperEventTap.start()
            } else {
                hyperEventTap.stop()
                isHyperTapRunning = false
            }
        } else {
            hyperEventTap.stop()
            isHyperTapRunning = false
        }

        // 2. Compile hardware HID mappings and apply (or restore if empty).
        let mappings = HIDKeyMappingCompiler.compile(
            configuration: configuration,
            includeHyperHardwareMapping: isHyperTapRunning
        )
        compiledMappings = mappings

        let applyResult: HIDKeyRemapApplyResult
        if mappings.isEmpty {
            applyResult = driver.restoreAll()
        } else {
            applyResult = driver.apply(
                mappings: mappings,
                scope: configuration.keyboardScope
            )
        }

        activeBackend = applyResult.backend
        detectedKeyboards = applyResult.detectedKeyboards
        matchedKeyboardCount = applyResult.matchedKeyboardCount
        lastApplyError = applyResult.errorMessage
    }

    private func reconcileHotkey() {
        guard isStarted else {
            hotkeyManager.unregister()
            hotkeyRegistrationFailed = false
            return
        }
        let succeeded = hotkeyManager.register(configuration.toggleShortcut)
        hotkeyRegistrationFailed = !succeeded && configuration.toggleShortcut != nil
    }

    private func installWakeObserver() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.configuration.isEnabled else { return }
                self.reconcileRuntime()
                self.onStateChange?()
            }
        }
    }

    private func removeWakeObserver() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    private func persistConfiguration() {
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: Self.configStorageKey)
        }
    }

    private static func loadConfiguration(from defaults: UserDefaults) -> KeyRemapsConfiguration {
        guard let data = defaults.data(forKey: configStorageKey),
              let decoded = try? JSONDecoder().decode(KeyRemapsConfiguration.self, from: data)
        else {
            return KeyRemapsConfiguration()
        }
        return decoded
    }
}
