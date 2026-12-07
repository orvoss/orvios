import AppKit
import Foundation
import Observation
import OrviosCore
import SwiftUI

@MainActor
@Observable
public final class BatteryLimitUtility: OrviosUtility {
    private static let configStorageKey = "orvios.utility.batteryLimit.configuration"

    public let descriptor = UtilityDescriptor(
        id: "battery-charge-limit",
        name: "Charge Limit",
        shortName: "Battery",
        subtitle: "Cap MacBook charging at a custom battery level",
        symbolName: "battery.75percent"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHotkeyToggled: ((Bool) -> Void)?
    @ObservationIgnored
    public var onTopUpChanged: ((Bool, Int) -> Void)?

    public var configuration: BatteryLimitConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            if configuration.toggleShortcut != oldValue.toggleShortcut {
                reconcileHotkey()
            }
            let limitOnlyChanged = configuration.isEnabled == oldValue.isEnabled
                && configuration.limitPercent != oldValue.limitPercent
            scheduleEvaluation(debounceMilliseconds: limitOnlyChanged ? 180 : 0)
            onStateChange?()
        }
    }

    public private(set) var snapshot: BatterySnapshot = .noBattery
    public private(set) var phase: BatteryLimitPhase = .disabled
    public private(set) var isHardwareInhibited: Bool = false
    public private(set) var isTopUpActive: Bool = false
    public private(set) var isHelperInstalled: Bool = false
    public private(set) var helperNeedsUpdate: Bool = false
    public private(set) var isBusyWithHelper: Bool = false
    public private(set) var activeStrategy: String?
    public private(set) var enforcesHardwareTarget: Bool = false
    public private(set) var isFirmwareBlocked: Bool = false
    public private(set) var lastErrorMessage: String?
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private let powerMonitor = BatteryPowerMonitor()
    @ObservationIgnored
    private let helper = BatteryHelperManager()
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var stateMachine = BatteryLimitStateMachine()
    @ObservationIgnored
    private var evaluationTask: Task<Void, Never>?
    @ObservationIgnored
    private var setupTask: Task<Void, Never>?
    @ObservationIgnored
    private var hasSyncedHardwareStatus = false

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var menuBarTitle: String? {
        guard snapshot.hasBattery else { return nil }
        return "\(snapshot.levelPercent)%"
    }

    public var isUsingNativePowerUI: Bool {
        activeStrategy == "PowerUI"
    }

    public var backendDisplayName: String? {
        guard let activeStrategy else { return nil }
        if activeStrategy == "PowerUI" {
            return "macOS PowerUI"
        }
        return activeStrategy
    }

    public var healthState: UtilityHealthState {
        if !snapshot.hasBattery {
            return .disabled
        }
        if !configuration.isEnabled {
            return .disabled
        }
        if isFirmwareBlocked {
            return .error("Blocked by macOS firmware")
        }
        if !isHelperInstalled {
            return .needsPermission("Helper setup needed")
        }
        if helperNeedsUpdate {
            return .needsPermission("Helper update needed")
        }
        if lastErrorMessage != nil {
            return .error("Charge limit paused")
        }
        return .active
    }

    public var statusLine: String {
        guard snapshot.hasBattery else {
            return "No internal battery detected"
        }
        guard configuration.isEnabled else {
            return "\(snapshot.levelPercent)% · Charge limit off"
        }
        switch phase {
        case .topUpOverride:
            return "\(snapshot.levelPercent)% · Topping up to 100%"
        case .holdingAtLimit:
            return "\(snapshot.levelPercent)% · Holding at \(configuration.limitPercent)% on AC"
        case .chargingToLimit:
            if snapshot.isCharging {
                return "\(snapshot.levelPercent)% · Charging to \(configuration.limitPercent)%"
            }
            return "\(snapshot.levelPercent)% · Ready on AC (limit \(configuration.limitPercent)%)"
        case .onBattery:
            return "\(snapshot.levelPercent)% · On battery (limit \(configuration.limitPercent)%)"
        case .disabled:
            return "\(snapshot.levelPercent)% · Charge limit off"
        case .unavailable:
            return "No internal battery detected"
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.configuration = Self.loadConfiguration(from: defaults)
        self.snapshot = BatteryPowerMonitor.readCurrentSnapshot()
        refreshHelperInstallFlags()

        self.powerMonitor.onSnapshotChanged = { [weak self] newSnapshot in
            guard let self else { return }
            self.snapshot = newSnapshot
            self.scheduleEvaluation(debounceMilliseconds: 0)
            self.onStateChange?()
        }

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            guard let self else { return }
            self.toggle()
            self.onHotkeyToggled?(self.isEnabled)
        }
    }

    public func start() {
        refreshHelperInstallFlags()
        reconcileHotkey()
        powerMonitor.start()

        guard snapshot.hasBattery else {
            phase = .unavailable
            onStateChange?()
            return
        }

        if isHelperInstalled {
            syncAndEvaluate()
        } else {
            probeHardwareInBackground()
        }
    }

    public func stop() {
        evaluationTask?.cancel()
        evaluationTask = nil
        setupTask?.cancel()
        setupTask = nil
        hotkeyManager.unregister()
        powerMonitor.stop()

        if configuration.restoreChargingOnQuit && stateMachine.isHardwareInhibited && isHelperInstalled {
            helper.allowChargingSynchronously()
            stateMachine.syncHardwareState(isInhibited: false)
            isHardwareInhibited = false
        }
    }

    public func refreshPermissions() {
        refreshHelperInstallFlags()
        snapshot = powerMonitor.refresh(forceNotify: false)
        if isHelperInstalled && !hasSyncedHardwareStatus && snapshot.hasBattery {
            syncAndEvaluate()
        } else {
            scheduleEvaluation(debounceMilliseconds: 0)
        }
        onStateChange?()
    }

    public func setLimitPercent(_ percent: Int) {
        var updated = configuration
        updated.limitPercent = BatteryLimitConfiguration.clampLimit(percent)
        configuration = updated
    }

    public func setResumeDeltaPercent(_ delta: Int) {
        var updated = configuration
        updated.resumeDeltaPercent = BatteryLimitConfiguration.clampResumeDelta(delta)
        configuration = updated
    }

    public func setToggleShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.toggleShortcut = shortcut
        configuration = updated
    }

    public func toggleTopUp() {
        guard snapshot.hasBattery, configuration.isEnabled else { return }
        let next = !stateMachine.isTopUpActive
        stateMachine.setTopUpActive(next)
        isTopUpActive = next
        scheduleEvaluation(debounceMilliseconds: 0)
        onTopUpChanged?(next, configuration.limitPercent)
        onStateChange?()
    }

    public func installHelper() {
        guard !isBusyWithHelper else { return }
        isBusyWithHelper = true
        lastErrorMessage = nil
        isFirmwareBlocked = false
        onStateChange?()

        setupTask?.cancel()
        setupTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isBusyWithHelper = false
                self.onStateChange?()
            }
            do {
                try await self.helper.installHelper()
                self.refreshHelperInstallFlags()
                self.hasSyncedHardwareStatus = false
                self.syncAndEvaluate()
            } catch BatteryHelperError.authorizationCancelled {
                // User cancelled Touch ID / password sheet; leave state clean without scary error.
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    public func uninstallHelper() {
        guard !isBusyWithHelper else { return }
        isBusyWithHelper = true
        lastErrorMessage = nil
        onStateChange?()

        setupTask?.cancel()
        setupTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isBusyWithHelper = false
                self.onStateChange?()
            }
            do {
                try await self.helper.uninstallHelper()
                self.stateMachine.syncHardwareState(isInhibited: false)
                self.stateMachine.setTopUpActive(false)
                self.isHardwareInhibited = false
                self.isTopUpActive = false
                self.hasSyncedHardwareStatus = false
                self.isFirmwareBlocked = false
                self.refreshHelperInstallFlags()
            } catch BatteryHelperError.authorizationCancelled {
                // User cancelled authorization.
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    public func retryApply() {
        lastErrorMessage = nil
        isFirmwareBlocked = false
        hasSyncedHardwareStatus = false
        refreshHelperInstallFlags()
        if isHelperInstalled {
            syncAndEvaluate()
        } else {
            probeHardwareInBackground()
        }
        onStateChange?()
    }

    public func openBatterySettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Battery-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.battery"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            BatteryLimitPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            BatteryLimitSettingsView(utility: self)
        )
    }

    // MARK: - Private

    private func refreshHelperInstallFlags() {
        let installed = helper.isHelperInstalled
        isHelperInstalled = installed
        if installed {
            let version = helper.installedHelperVersion()
            helperNeedsUpdate = (version != BatteryHelperManager.expectedHelperVersion)
        } else {
            helperNeedsUpdate = false
        }
    }

    private func probeHardwareInBackground() {
        evaluationTask?.cancel()
        evaluationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.helper.probeHardware()
                guard !Task.isCancelled else { return }
                self.activeStrategy = result.strategy
                self.enforcesHardwareTarget = result.enforcesHardwareTarget
                    ?? (result.strategy == "PowerUI" || result.strategy == "BCLM")
                self.isFirmwareBlocked = false
                self.lastErrorMessage = nil
            } catch BatteryHelperError.commandFailed(let message, let code) {
                guard !Task.isCancelled else { return }
                if code == "unsupported_hardware" || code == "firmware_blocked" {
                    self.isFirmwareBlocked = true
                    self.lastErrorMessage = message
                }
            } catch {
                // Non-fatal during initial probe.
            }
            self.onStateChange?()
        }
    }

    private func syncAndEvaluate() {
        evaluationTask?.cancel()
        evaluationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let status = try await self.helper.readStatus()
                guard !Task.isCancelled else { return }
                self.activeStrategy = status.strategy
                self.enforcesHardwareTarget = status.enforcesHardwareTarget
                    ?? (status.strategy == "PowerUI" || status.strategy == "BCLM")
                self.hasSyncedHardwareStatus = true
                self.isFirmwareBlocked = false
                self.lastErrorMessage = nil
                let isInhibited = status.inhibited ?? false
                self.stateMachine.syncHardwareState(
                    isInhibited: isInhibited,
                    appliedLimitPercent: isInhibited ? (status.activeLimitPercent ?? self.configuration.limitPercent) : nil
                )
                self.isHardwareInhibited = self.stateMachine.isHardwareInhibited
            } catch BatteryHelperError.commandFailed(let message, let code) {
                guard !Task.isCancelled else { return }
                if code == "unsupported_hardware" || code == "firmware_blocked" {
                    self.isFirmwareBlocked = true
                }
                self.lastErrorMessage = message
                self.onStateChange?()
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.lastErrorMessage = error.localizedDescription
                self.onStateChange?()
                return
            }

            await self.evaluateAndApplyHardwareAction()
        }
    }

    private func scheduleEvaluation(debounceMilliseconds: UInt64) {
        evaluationTask?.cancel()
        evaluationTask = Task { [weak self] in
            if debounceMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMilliseconds))
            }
            guard !Task.isCancelled, let self else { return }
            await self.evaluateAndApplyHardwareAction()
        }
    }

    private func evaluateAndApplyHardwareAction() async {
        // Compute desired phase and hardware action.
        let mode: ChargeEnforcementMode = enforcesHardwareTarget ? .hardwareTarget : .softwareInhibit
        let action = stateMachine.evaluate(
            snapshot: snapshot,
            configuration: configuration,
            enforcementMode: mode
        )
        phase = stateMachine.phase
        isTopUpActive = stateMachine.isTopUpActive
        isHardwareInhibited = stateMachine.isHardwareInhibited

        guard action != .noChange else {
            onStateChange?()
            return
        }

        guard isHelperInstalled else {
            // Roll back assumed hardware state until helper is installed.
            stateMachine.syncHardwareState(isInhibited: false)
            isHardwareInhibited = false
            onStateChange?()
            return
        }

        do {
            let result: SMCHelperResult
            switch action {
            case .inhibitCharging(let limitPercent):
                result = try await helper.inhibitCharging(limitPercent: limitPercent)
            case .allowCharging:
                result = try await helper.allowCharging()
            case .noChange:
                return
            }

            guard !Task.isCancelled else { return }
            activeStrategy = result.strategy ?? activeStrategy
            if let enforces = result.enforcesHardwareTarget {
                enforcesHardwareTarget = enforces
            } else if let strategy = result.strategy {
                enforcesHardwareTarget = (strategy == "PowerUI" || strategy == "BCLM")
            }
            isFirmwareBlocked = false
            lastErrorMessage = nil
            if let actualInhibited = result.inhibited {
                stateMachine.syncHardwareState(
                    isInhibited: actualInhibited,
                    appliedLimitPercent: actualInhibited ? (result.activeLimitPercent ?? configuration.limitPercent) : nil
                )
                isHardwareInhibited = actualInhibited
            }
        } catch BatteryHelperError.commandFailed(let message, let code) {
            guard !Task.isCancelled else { return }
            // Roll back optimistic state so a retry will re-attempt the write.
            switch action {
            case .inhibitCharging:
                stateMachine.syncHardwareState(isInhibited: false)
            case .allowCharging:
                stateMachine.syncHardwareState(isInhibited: true, appliedLimitPercent: configuration.limitPercent)
            case .noChange:
                break
            }
            isHardwareInhibited = stateMachine.isHardwareInhibited
            if code == "firmware_blocked" || code == "unsupported_hardware" {
                isFirmwareBlocked = true
            }
            lastErrorMessage = message
        } catch BatteryHelperError.helperNotInstalled {
            guard !Task.isCancelled else { return }
            refreshHelperInstallFlags()
            stateMachine.syncHardwareState(isInhibited: false)
            isHardwareInhibited = false
        } catch {
            guard !Task.isCancelled else { return }
            lastErrorMessage = error.localizedDescription
        }

        onStateChange?()
    }

    private func reconcileHotkey() {
        let succeeded = hotkeyManager.register(configuration.toggleShortcut)
        hotkeyRegistrationFailed = !succeeded && configuration.toggleShortcut != nil
    }

    private func persistConfiguration() {
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: Self.configStorageKey)
        }
    }

    private static func loadConfiguration(from defaults: UserDefaults) -> BatteryLimitConfiguration {
        guard let data = defaults.data(forKey: Self.configStorageKey),
              let decoded = try? JSONDecoder().decode(BatteryLimitConfiguration.self, from: data)
        else {
            return BatteryLimitConfiguration()
        }
        return decoded
    }
}
