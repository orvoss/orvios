import AppKit
import Foundation
import Observation
import OrviosCore
import SwiftUI

/// Surfaces Deskflow keyboard & mouse sharing inside orvios with live role/layout readout,
/// one-click Start/Stop/Restart (GUI app or headless `deskflow-core`), pairing IP copy,
/// and optional global shortcut.
@MainActor
@Observable
public final class DeskflowUtility: OrviosUtility {
    private static let configStorageKey = "orvios.utility.deskflow.configuration"

    public let descriptor = UtilityDescriptor(
        id: "deskflow",
        name: "Deskflow",
        shortName: "Deskflow",
        subtitle: "Keyboard & mouse sharing control and status",
        symbolName: "rectangle.connected.to.line.below"
    )

    public let requiresAccessibilityPermission = false

    @ObservationIgnored
    public var onStateChange: (() -> Void)?
    /// Emitted when sharing is started, stopped, restarted, or toggled so `AppDelegate` can
    /// forward a `BoringNotchBridge` HUD event. Parameters: `(isActive, detailText)`.
    @ObservationIgnored
    public var onSharingToggled: ((Bool, String) -> Void)?
    /// Invoked when the user clicks "Configure Menu Bar Hider" in the popover or settings.
    @ObservationIgnored
    public var onOpenMenuBarHiderSettings: (() -> Void)?

    public var configuration: DeskflowConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            if configuration.toggleShortcut != oldValue.toggleShortcut
                || configuration.isEnabled != oldValue.isEnabled {
                reconcileHotkey()
            }
            if !configuration.isEnabled && bridge.isManagedCoreRunning {
                bridge.terminateManagedCoreSynchronously()
                refreshStatus()
            }
            onStateChange?()
        }
    }

    public private(set) var snapshot: DeskflowStatusSnapshot
    public private(set) var isBusy: Bool = false
    public private(set) var hotkeyRegistrationFailed: Bool = false
    public private(set) var lastActionMessage: String?
    public private(set) var copiedPairingFeedback: String?

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private let bridge: DeskflowBridge
    @ObservationIgnored
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var isStarted: Bool = false

    @ObservationIgnored
    private var refreshTask: Task<Void, Never>?
    @ObservationIgnored
    private var actionTask: Task<Void, Never>?
    @ObservationIgnored
    private var copyFeedbackTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceCenter: NotificationCenter?
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []

    // MARK: - OrviosUtility State

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var isInstalled: Bool {
        snapshot.isInstalled
    }

    public var isSharingActive: Bool {
        snapshot.isSharingActive
    }

    public var effectiveRole: DeskflowRole {
        configuration.effectiveRole(detected: snapshot.settings.role)
    }

    public var effectiveServerAddress: String? {
        configuration.effectiveServerAddress(detected: snapshot.settings.serverAddress)
    }

    public var effectiveScreenName: String? {
        configuration.effectiveScreenName(
            detected: snapshot.settings.screenName,
            fallback: snapshot.networkInfo.hostName
        )
    }

    public var healthState: UtilityHealthState {
        if !configuration.isEnabled {
            return .disabled
        }
        if !snapshot.isInstalled {
            return .error("Deskflow not installed")
        }
        return .active
    }

    public var menuBarSymbolName: String {
        "rectangle.connected.to.line.below"
    }

    public var menuBarTitle: String? {
        DeskflowConfigParser.formatMenuBarTitle(snapshot: snapshot, configuration: configuration)
    }

    public var statusLine: String {
        DeskflowConfigParser.formatStatusLine(snapshot: snapshot, configuration: configuration)
    }

    // MARK: - Lifecycle

    public init(defaults: UserDefaults = .standard) {
        let bridge = DeskflowBridge()
        let initialSnapshot = bridge.initialSnapshot()
        self.defaults = defaults
        self.bridge = bridge
        self.snapshot = initialSnapshot
        self.configuration = Self.loadConfiguration(
            from: defaults,
            defaultEnabled: initialSnapshot.isInstalled
        )

        self.hotkeyManager.onHotKeyPressed = { [weak self] in
            self?.toggleSharing()
        }

        self.bridge.onManagedCoreExited = { [weak self] exitCode in
            guard let self else { return }
            if exitCode != 0 {
                self.lastActionMessage = "deskflow-core exited with status \(exitCode)."
            }
            self.refreshStatus()
        }
    }

    deinit {
        if let workspaceCenter {
            for observer in workspaceObservers {
                workspaceCenter.removeObserver(observer)
            }
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installWorkspaceObservers()
        reconcileHotkey()
        refreshStatus()
    }

    public func stop() {
        isStarted = false
        removeWorkspaceObservers()
        hotkeyManager.unregister()

        refreshTask?.cancel()
        refreshTask = nil
        actionTask?.cancel()
        actionTask = nil
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil

        bridge.terminateManagedCoreSynchronously()
        isBusy = false
        onStateChange?()
    }

    public func refreshPermissions() {
        refreshStatus()
    }

    /// Refreshes installation, live app / `deskflow-core` process state, local settings, and
    /// LAN IP/hostname off the main thread without keeping any idle polling timer alive.
    public func refreshStatus() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            let latest = await self.bridge.refreshSnapshot()
            guard !Task.isCancelled else { return }
            if latest != self.snapshot {
                self.snapshot = latest
                self.onStateChange?()
            }
            self.refreshTask = nil
        }
    }

    // MARK: - Actions

    public func performDirectAction() {
        if !snapshot.isInstalled {
            openDownloadPage()
            return
        }
        toggleSharing()
    }

    public func startSharing() {
        guard !isBusy else { return }
        guard configuration.isEnabled else {
            lastActionMessage = "Enable Deskflow in orvios first."
            return
        }
        guard snapshot.isInstalled else {
            lastActionMessage = "Deskflow is not installed."
            return
        }

        runAction { utility in
            let started = await utility.performStart()
            let updated = await utility.bridge.refreshSnapshot()
            utility.snapshot = updated
            if started {
                utility.onSharingToggled?(true, utility.statusLine)
            }
        }
    }

    public func stopSharing() {
        guard !isBusy else { return }

        runAction { utility in
            let wasRunning = utility.snapshot.isSharingActive
                || utility.bridge.isAppRunning
                || utility.bridge.isManagedCoreRunning
            await utility.performStop()
            let updated = await utility.bridge.refreshSnapshot()
            utility.snapshot = updated
            if wasRunning && !updated.isSharingActive {
                utility.onSharingToggled?(false, utility.statusLine)
            }
        }
    }

    public func restartSharing() {
        guard !isBusy else { return }
        guard configuration.isEnabled else {
            lastActionMessage = "Enable Deskflow in orvios first."
            return
        }
        guard snapshot.isInstalled else {
            lastActionMessage = "Deskflow is not installed."
            return
        }

        runAction { utility in
            await utility.performStop()
            let started = await utility.performStart()
            let updated = await utility.bridge.refreshSnapshot()
            utility.snapshot = updated
            if started {
                utility.onSharingToggled?(true, utility.statusLine)
            }
        }
    }

    public func toggleSharing() {
        guard !isBusy else { return }
        if isSharingActive {
            stopSharing()
        } else {
            startSharing()
        }
    }

    public func openDeskflow() {
        guard snapshot.isInstalled else {
            openDownloadPage()
            return
        }
        NotificationCenter.default.post(name: .orviosRequestDismissPopover, object: nil)
        Task { [weak self] in
            guard let self else { return }
            let opened = await self.bridge.openDeskflowApp()
            if !opened {
                self.lastActionMessage = "Could not open Deskflow."
            }
            self.refreshStatus()
        }
    }

    public func openDownloadPage() {
        bridge.openReleasesPage()
    }

    public func copyPairingAddress() {
        let info = DeskflowBridge.currentNetworkInfo()
        if info != snapshot.networkInfo {
            snapshot.networkInfo = info
        }
        guard let target = info.preferredPairingTarget else {
            lastActionMessage = "No local IP address or hostname available."
            return
        }
        bridge.copyToPasteboard(target)
        showCopyFeedback("Copied \(target)")
    }

    public func copyHostName() {
        let info = DeskflowBridge.currentNetworkInfo()
        if info != snapshot.networkInfo {
            snapshot.networkInfo = info
        }
        let host = info.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            lastActionMessage = "Local hostname is unavailable."
            return
        }
        bridge.copyToPasteboard(host)
        showCopyFeedback("Copied \(host)")
    }

    public func openMenuBarHiderSettings() {
        onOpenMenuBarHiderSettings?()
    }

    public func setToggleShortcut(_ shortcut: GlobalHotkey?) {
        var updated = configuration
        updated.toggleShortcut = shortcut
        configuration = updated
    }

    // MARK: - Views

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            DeskflowPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            DeskflowSettingsView(utility: self)
        )
    }

    // MARK: - Private Execution Helpers

    private func runAction(_ work: @escaping @MainActor (DeskflowUtility) async -> Void) {
        actionTask?.cancel()
        isBusy = true
        lastActionMessage = nil
        onStateChange?()

        actionTask = Task { [weak self] in
            guard let self else { return }
            await work(self)
            guard !Task.isCancelled else { return }
            self.isBusy = false
            self.actionTask = nil
            self.onStateChange?()
        }
    }

    private func performStart() async -> Bool {
        // Refresh settings just before starting so CLI flags reflect any recent Deskflow changes.
        let latest = await bridge.refreshSnapshot()
        snapshot = latest

        switch configuration.launchMode {
        case .app:
            let launched = await bridge.launchApp(activate: false)
            if !launched {
                lastActionMessage = "Could not launch Deskflow."
                return false
            }
            try? await Task.sleep(for: .milliseconds(300))
            return true

        case .headlessCore:
            guard let corePath = latest.coreBinaryPath else {
                lastActionMessage = "deskflow-core binary was not found inside Deskflow.app."
                return false
            }

            let planResult = DeskflowConfigParser.buildCoreArguments(
                settings: latest.settings,
                configuration: configuration,
                resolvedServerConfigPath: latest.detectedServerConfigPath,
                fallbackScreenName: latest.networkInfo.hostName
            )

            switch planResult {
            case .failure(let error):
                lastActionMessage = error.userMessage
                return false
            case .success(let plan):
                let result = bridge.startHeadlessCore(
                    binaryURL: URL(fileURLWithPath: corePath),
                    arguments: plan.arguments
                )
                switch result {
                case .success:
                    try? await Task.sleep(for: .milliseconds(250))
                    if !bridge.isManagedCoreRunning {
                        if lastActionMessage == nil {
                            lastActionMessage = "deskflow-core exited immediately. Check your Deskflow settings."
                        }
                        return false
                    }
                    return true
                case .failure(let error):
                    lastActionMessage = error.message
                    return false
                }
            }
        }
    }

    private func performStop() async {
        var failed = false
        if bridge.isAppRunning {
            let terminated = await bridge.terminateApp()
            if !terminated {
                failed = true
            }
        }
        _ = await bridge.stopHeadlessCore()
        if failed {
            lastActionMessage = "Deskflow did not quit in time."
        }
    }

    private func showCopyFeedback(_ text: String) {
        copiedPairingFeedback = text
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, let self else { return }
            self.copiedPairingFeedback = nil
            self.copyFeedbackTask = nil
        }
    }

    private func reconcileHotkey() {
        let shortcut = (isStarted && configuration.isEnabled) ? configuration.toggleShortcut : nil
        let succeeded = hotkeyManager.register(shortcut)
        hotkeyRegistrationFailed = !succeeded && shortcut != nil
    }

    /// Keeps installation/running state fresh via NSWorkspace notifications for `org.deskflow.deskflow`
    /// only — zero idle polling timers.
    private func installWorkspaceObservers() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        workspaceCenter = center

        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ]

        workspaceObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard application?.bundleIdentifier == DeskflowConfigParser.bundleIdentifier else { return }
                Task { @MainActor [weak self] in
                    self?.refreshStatus()
                }
            }
        }
    }

    private func removeWorkspaceObservers() {
        if let workspaceCenter {
            for observer in workspaceObservers {
                workspaceCenter.removeObserver(observer)
            }
        }
        workspaceObservers = []
        workspaceCenter = nil
    }

    // MARK: - Persistence

    private func persistConfiguration() {
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: Self.configStorageKey)
        }
    }

    private static func loadConfiguration(from defaults: UserDefaults, defaultEnabled: Bool) -> DeskflowConfiguration {
        guard let data = defaults.data(forKey: configStorageKey),
              let decoded = try? JSONDecoder().decode(DeskflowConfiguration.self, from: data)
        else {
            return DeskflowConfiguration(isEnabled: defaultEnabled)
        }
        return decoded
    }
}
