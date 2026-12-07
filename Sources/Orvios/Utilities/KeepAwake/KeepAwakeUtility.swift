import AppKit
import Foundation
import Observation
import OrviosCore
import SwiftUI

@MainActor
@Observable
public final class KeepAwakeUtility: OrviosUtility {
    private static let configStorageKey = "orvios.utility.keepAwake.configuration"

    public let descriptor = UtilityDescriptor(
        id: "keep-awake",
        name: "Keep Awake",
        shortName: "Awake",
        subtitle: "Prevent display or system sleep",
        symbolName: "cup.and.saucer"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?
    @ObservationIgnored
    public var onHotkeyToggled: ((Bool) -> Void)?

    public var configuration: KeepAwakeConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            if configuration.toggleShortcut != oldValue.toggleShortcut {
                reconcileHotkey()
            }
            reconcileObservers()
            evaluateAndApply(notify: true)
        }
    }

    public private(set) var status: KeepAwakeStatus = .inactive
    public private(set) var batterySnapshot: BatterySnapshot = .noBattery
    public private(set) var assertionFailed: Bool = false
    public private(set) var hotkeyRegistrationFailed: Bool = false

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private let assertionManager = PowerAssertionManager()
    @ObservationIgnored
    private let batteryMonitor = BatteryPowerMonitor()
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var stateMachine = KeepAwakeStateMachine()
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var isBatteryMonitorRunning: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private nonisolated(unsafe) var countdownTask: Task<Void, Never>?

    public var isEnabled: Bool {
        get { status.isSessionActive }
        set {
            if newValue {
                startSession(preset: configuration.defaultDuration)
            } else {
                stopSession()
            }
        }
    }

    public var healthState: UtilityHealthState {
        if assertionFailed {
            return .error("Could not create sleep assertion")
        }
        return status.shouldHoldAssertion ? .active : .disabled
    }

    public var menuBarSymbolName: String {
        status.shouldHoldAssertion ? "cup.and.saucer.fill" : "cup.and.saucer"
    }

    public var menuBarTitle: String? {
        guard configuration.showStatusInMenuBarWhenPinned else { return nil }
        return KeepAwakeStateMachine.formatMenuBarReadout(status: status)
    }

    public var statusLine: String {
        if assertionFailed {
            return "Sleep assertion failed"
        }
        switch status {
        case .inactive:
            if configuration.autoActivateForApps && !configuration.triggerAppBundleIdentifiers.isEmpty {
                return "Idle · Watching \(configuration.triggerAppBundleIdentifiers.count) app\(configuration.triggerAppBundleIdentifiers.count == 1 ? "" : "s")"
            }
            return "Sleep allowed"
        case .activeIndefinite(let trigger):
            switch trigger {
            case .manual:
                return "Awake indefinitely · \(configuration.sleepMode.displayName)"
            case .appRunning(let bundleID):
                return "Awake for \(displayName(forBundleID: bundleID))"
            }
        case .activeTimed(_, let remaining):
            return "\(KeepAwakeStateMachine.formatCountdown(seconds: remaining)) remaining"
        case .pausedLowBattery(let percent, _, _):
            return "Paused · Battery at \(percent)%"
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.configuration = Self.loadConfiguration(from: defaults)

        self.batteryMonitor.onSnapshotChanged = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.batterySnapshot = snapshot
                self.evaluateAndApply(notify: true)
            }
        }

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            guard let self else { return }
            self.toggle()
            self.onHotkeyToggled?(self.isEnabled)
        }
    }

    deinit {
        countdownTask?.cancel()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        reconcileHotkey()
        reconcileObservers()
        evaluateAndApply(notify: true)
    }

    public func stop() {
        isStarted = false
        stopCountdownTask()
        removeWorkspaceObservers()
        stopBatteryMonitorIfNeeded()
        hotkeyManager.unregister()
        assertionManager.release()
        status = .inactive
        assertionFailed = false
    }

    public func refreshPermissions() {}

    public func startSession(preset: KeepAwakeDurationPreset) {
        stateMachine.startManual(preset: preset, now: Date())
        reconcileObservers()
        evaluateAndApply(notify: true)
    }

    public func startCustomSession() {
        startSession(preset: configuration.customDurationPreset)
    }

    public func extendSession(byMinutes minutes: Int) {
        stateMachine.extendSession(byMinutes: minutes, now: Date())
        reconcileObservers()
        evaluateAndApply(notify: true)
    }

    public func stopSession() {
        stateMachine.stop(runningAppBundleIDs: currentRunningBundleIDs(), config: configuration)
        evaluateAndApply(notify: true)
        reconcileObservers()
    }

    public func addTriggerApp(_ bundleIdentifier: String) {
        var updated = configuration
        updated.addTriggerApp(bundleIdentifier)
        configuration = updated
    }

    public func removeTriggerApp(_ bundleIdentifier: String) {
        var updated = configuration
        updated.removeTriggerApp(bundleIdentifier)
        configuration = updated
    }

    public func displayName(forBundleID bundleID: String) -> String {
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier?.lowercased() == bundleID.lowercased()
        }), let name = running.localizedName, !name.isEmpty {
            return name
        }
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return appURL.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            KeepAwakePopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            KeepAwakeSettingsView(utility: self)
        )
    }

    // MARK: - Private

    private func evaluateAndApply(notify: Bool) {
        if configuration.disableOnLowBattery && !isBatteryMonitorRunning {
            batterySnapshot = BatteryPowerMonitor.readCurrentSnapshot()
        }

        let newStatus = stateMachine.evaluate(
            now: Date(),
            battery: batterySnapshot,
            runningAppBundleIDs: currentRunningBundleIDs(),
            config: configuration
        )
        let previousStatus = status
        status = newStatus

        if newStatus.shouldHoldAssertion {
            let acquired = assertionManager.acquire(mode: configuration.sleepMode)
            assertionFailed = !acquired
        } else {
            assertionManager.release()
            assertionFailed = false
        }

        reconcileCountdownTask()
        reconcileBatteryMonitor()

        if notify || newStatus != previousStatus {
            onStateChange?()
        }
    }

    private func currentRunningBundleIDs() -> Set<String> {
        guard configuration.autoActivateForApps && !configuration.triggerAppBundleIdentifiers.isEmpty else {
            return []
        }
        var result: Set<String> = []
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let bundleID = app.bundleIdentifier?.lowercased() {
                result.insert(bundleID)
            }
        }
        return result
    }

    private func reconcileObservers() {
        guard isStarted else { return }
        reconcileBatteryMonitor()

        let needsWorkspaceWatch = configuration.autoActivateForApps && !configuration.triggerAppBundleIdentifiers.isEmpty
        if needsWorkspaceWatch {
            installWorkspaceObserversIfNeeded()
        } else {
            removeWorkspaceObservers()
        }
    }

    private func reconcileBatteryMonitor() {
        guard isStarted else { return }
        let needsBatteryWatch = configuration.disableOnLowBattery && (
            status.isSessionActive ||
            (configuration.autoActivateForApps && !configuration.triggerAppBundleIdentifiers.isEmpty)
        )

        if needsBatteryWatch {
            if !isBatteryMonitorRunning {
                isBatteryMonitorRunning = true
                batteryMonitor.start()
            }
        } else {
            stopBatteryMonitorIfNeeded()
        }
    }

    private func stopBatteryMonitorIfNeeded() {
        guard isBatteryMonitorRunning else { return }
        isBatteryMonitorRunning = false
        batteryMonitor.stop()
    }

    private func installWorkspaceObserversIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let launchObserver = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateAndApply(notify: true)
            }
        }
        let terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateAndApply(notify: true)
            }
        }
        workspaceObservers = [launchObserver, terminateObserver]
    }

    private func removeWorkspaceObservers() {
        guard !workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    private func reconcileCountdownTask() {
        let needsTick: Bool
        switch stateMachine.manualSession {
        case .timed:
            needsTick = true
        case .inactive, .indefinite:
            needsTick = false
        }

        if needsTick {
            guard countdownTask == nil else { return }
            countdownTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    self.evaluateAndApply(notify: true)
                }
            }
        } else {
            stopCountdownTask()
        }
    }

    private func stopCountdownTask() {
        countdownTask?.cancel()
        countdownTask = nil
    }

    private func reconcileHotkey() {
        let shortcut = configuration.toggleShortcut
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    private func persistConfiguration() {
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: Self.configStorageKey)
        }
    }

    private static func loadConfiguration(from defaults: UserDefaults) -> KeepAwakeConfiguration {
        guard let data = defaults.data(forKey: configStorageKey),
              let decoded = try? JSONDecoder().decode(KeepAwakeConfiguration.self, from: data)
        else {
            return KeepAwakeConfiguration()
        }
        return decoded
    }
}
