import AppKit
import Foundation
import Observation
import OrviosCore
import SwiftUI

@MainActor
@Observable
public final class SystemTelemetryUtility: OrviosUtility {
    private static let configStorageKey = "orvios.systemTelemetry.configuration"

    public let descriptor = UtilityDescriptor(
        id: "system-telemetry",
        name: "Power & Telemetry",
        shortName: "Telemetry",
        subtitle: "Live battery wattage, CPU, memory, and network",
        symbolName: "gauge.with.dots.needle.67percent"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?

    public var configuration: SystemTelemetryConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var latestSnapshot: SystemTelemetrySnapshot?
    public private(set) var powerHistory: TelemetryRingBuffer<Double>
    public private(set) var cpuHistory: TelemetryRingBuffer<Double>
    public private(set) var memoryHistory: TelemetryRingBuffer<Double>
    public private(set) var networkDownloadHistory: TelemetryRingBuffer<Double>
    public private(set) var networkUploadHistory: TelemetryRingBuffer<Double>

    public private(set) var isPopoverVisible: Bool = false
    public private(set) var isMenuBarPinned: Bool = false
    public private(set) var isSystemAsleep: Bool = false
    public private(set) var isPollingActive: Bool = false

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private let sampler: SystemTelemetrySampler
    @ObservationIgnored
    private var pollTimer: Timer?
    @ObservationIgnored
    private var activeTimerInterval: Double?
    @ObservationIgnored
    private var willSleepObserver: NSObjectProtocol?
    @ObservationIgnored
    private var didWakeObserver: NSObjectProtocol?
    @ObservationIgnored
    private var isStarted: Bool = false

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        configuration.isEnabled ? .active : .disabled
    }

    public var menuBarTitle: String? {
        guard configuration.isEnabled else { return nil }
        return TelemetryCalculator.menuBarTitle(
            for: latestSnapshot,
            metric: configuration.menuBarMetric
        )
    }

    public var statusLine: String {
        guard configuration.isEnabled else {
            return "Telemetry off"
        }
        guard let snapshot = latestSnapshot else {
            return isPollingActive ? "Sampling…" : "Paused until opened"
        }
        let cpuText = "CPU \(TelemetryCalculator.formatPercent(snapshot.cpu.totalPercent))"
        let ramText = "RAM \(TelemetryCalculator.formatPercent(snapshot.memory.usagePercent))"
        if snapshot.battery.hasBattery, let watts = snapshot.battery.wattage {
            let wattsText = TelemetryCalculator.formatWattage(watts)
            return "\(wattsText) · \(cpuText) · \(ramText)"
        }
        return "\(cpuText) · \(ramText)"
    }

    public init(
        defaults: UserDefaults = .standard,
        sampler: SystemTelemetrySampler? = nil
    ) {
        self.defaults = defaults
        self.sampler = sampler ?? SystemTelemetrySampler()
        let loaded = Self.loadConfiguration(from: defaults)
        self.configuration = loaded
        self.powerHistory = TelemetryRingBuffer<Double>(capacity: loaded.historyCapacity)
        self.cpuHistory = TelemetryRingBuffer<Double>(capacity: loaded.historyCapacity)
        self.memoryHistory = TelemetryRingBuffer<Double>(capacity: loaded.historyCapacity)
        self.networkDownloadHistory = TelemetryRingBuffer<Double>(capacity: loaded.historyCapacity)
        self.networkUploadHistory = TelemetryRingBuffer<Double>(capacity: loaded.historyCapacity)
    }

    // MARK: - OrviosUtility

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installSleepWakeObservers()

        if configuration.isEnabled {
            if shouldPoll {
                reconcilePolling(takeImmediateSampleIfActivating: true)
            } else {
                // Capture one lightweight baseline snapshot without starting a background timer.
                sampleOnce()
            }
        } else {
            stopPollingTimer()
            onStateChange?()
        }
    }

    public func stop() {
        isStarted = false
        stopPollingTimer()
        removeSleepWakeObservers()
    }

    public func refreshPermissions() {}

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            SystemTelemetryPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            SystemTelemetrySettingsView(utility: self)
        )
    }

    // MARK: - Low-Energy Visibility & Pinning Controls

    /// Notifies the utility when its popover is shown or dismissed so high-frequency polling
    /// runs only while metrics are actually being viewed (or pinned to the menu bar).
    public func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        isPopoverVisible = visible
        reconcilePolling(takeImmediateSampleIfActivating: visible)
    }

    /// Notifies the utility when it is pinned to or unpinned from the macOS menu bar.
    public func setMenuBarPinned(_ pinned: Bool) {
        guard pinned != isMenuBarPinned else { return }
        isMenuBarPinned = pinned
        reconcilePolling(takeImmediateSampleIfActivating: pinned)
    }

    /// Captures a fresh telemetry sample immediately.
    public func refreshNow() {
        guard configuration.isEnabled else { return }
        sampleOnce()
    }

    /// Clears all rolling sparkline history buffers.
    public func clearHistory() {
        powerHistory.removeAll()
        cpuHistory.removeAll()
        memoryHistory.removeAll()
        networkDownloadHistory.removeAll()
        networkUploadHistory.removeAll()
        onStateChange?()
    }

    // MARK: - Private Polling Lifecycle

    private var shouldPoll: Bool {
        isStarted && configuration.isEnabled && !isSystemAsleep && (isPopoverVisible || isMenuBarPinned)
    }

    private func handleConfigurationChange(
        from oldValue: SystemTelemetryConfiguration,
        to newValue: SystemTelemetryConfiguration
    ) {
        if newValue.historyCapacity != oldValue.historyCapacity {
            resizeHistoryBuffers(capacity: newValue.historyCapacity)
        }

        if !newValue.isEnabled {
            stopPollingTimer()
            sampler.resetBaselines()
            onStateChange?()
            return
        }

        let becameEnabled = !oldValue.isEnabled && newValue.isEnabled
        if becameEnabled {
            sampler.resetBaselines()
            if !shouldPoll {
                sampleOnce()
                return
            }
        }

        reconcilePolling(takeImmediateSampleIfActivating: becameEnabled)
        onStateChange?()
    }

    private func reconcilePolling(takeImmediateSampleIfActivating: Bool) {
        guard shouldPoll else {
            stopPollingTimer()
            return
        }

        let wasPolling = isPollingActive
        let desiredInterval = configuration.refreshIntervalSeconds

        if !wasPolling && takeImmediateSampleIfActivating {
            sampleOnce()
        }

        if !wasPolling || activeTimerInterval != desiredInterval {
            startPollingTimer(interval: desiredInterval)
        }
    }

    private func startPollingTimer(interval: Double) {
        stopPollingTimer()

        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sampleOnce()
            }
        }
        timer.tolerance = min(0.5, interval * 0.15)
        RunLoop.main.add(timer, forMode: .common)

        pollTimer = timer
        activeTimerInterval = interval
        isPollingActive = true
    }

    private func stopPollingTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
        activeTimerInterval = nil
        isPollingActive = false
    }

    private func sampleOnce() {
        let snapshot = sampler.sample()
        latestSnapshot = snapshot

        if snapshot.battery.hasBattery, let watts = snapshot.battery.wattage {
            powerHistory.append(watts)
        }
        cpuHistory.append(snapshot.cpu.totalPercent)
        memoryHistory.append(snapshot.memory.usagePercent)
        networkDownloadHistory.append(snapshot.network.downloadBytesPerSecond)
        networkUploadHistory.append(snapshot.network.uploadBytesPerSecond)

        onStateChange?()
    }

    private func resizeHistoryBuffers(capacity: Int) {
        powerHistory = powerHistory.resized(capacity: capacity)
        cpuHistory = cpuHistory.resized(capacity: capacity)
        memoryHistory = memoryHistory.resized(capacity: capacity)
        networkDownloadHistory = networkDownloadHistory.resized(capacity: capacity)
        networkUploadHistory = networkUploadHistory.resized(capacity: capacity)
    }

    // MARK: - Sleep / Wake Handling

    private func installSleepWakeObservers() {
        guard willSleepObserver == nil, didWakeObserver == nil else { return }

        let center = NSWorkspace.shared.notificationCenter
        willSleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWillSleep()
            }
        }

        didWakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDidWake()
            }
        }
    }

    private func removeSleepWakeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if let willSleepObserver {
            center.removeObserver(willSleepObserver)
            self.willSleepObserver = nil
        }
        if let didWakeObserver {
            center.removeObserver(didWakeObserver)
            self.didWakeObserver = nil
        }
    }

    private func handleWillSleep() {
        isSystemAsleep = true
        stopPollingTimer()
    }

    private func handleDidWake() {
        isSystemAsleep = false
        sampler.resetBaselines()
        reconcilePolling(takeImmediateSampleIfActivating: true)
    }

    // MARK: - Persistence

    private func persistConfiguration() {
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: Self.configStorageKey)
        }
    }

    private static func loadConfiguration(from defaults: UserDefaults) -> SystemTelemetryConfiguration {
        guard let data = defaults.data(forKey: configStorageKey),
              let decoded = try? JSONDecoder().decode(SystemTelemetryConfiguration.self, from: data)
        else {
            return SystemTelemetryConfiguration()
        }
        return decoded
    }
}
