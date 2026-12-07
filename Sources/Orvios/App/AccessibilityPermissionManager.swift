import AppKit
import ApplicationServices
import Foundation
import Observation

@MainActor
@Observable
public final class AccessibilityPermissionManager {
    public nonisolated static let postUpdateMarkerKey = "orvios.updater.justUpdatedFromCommit"
    private nonisolated static let accessibilityDistributedNotification = Notification.Name("com.apple.accessibility.api")

    public private(set) var isTrusted: Bool
    public private(set) var isSystemForceClickSuppressed: Bool = false
    public private(set) var didUpdateSinceLastTrust: Bool = false

    public var onTrustChanged: ((Bool) -> Void)?

    @ObservationIgnored
    private nonisolated(unsafe) var pollingTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var notificationFollowUpTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var accessibilityObserver: NSObjectProtocol?
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let trusted = Self.checkSystemTrust(prompt: false)
        self.isTrusted = trusted
        self.isSystemForceClickSuppressed = Self.readForceClickSuppressed()
        if trusted {
            defaults.removeObject(forKey: Self.postUpdateMarkerKey)
            self.didUpdateSinceLastTrust = false
        } else {
            self.didUpdateSinceLastTrust = defaults.string(forKey: Self.postUpdateMarkerKey) != nil
        }
    }

    deinit {
        pollingTask?.cancel()
        notificationFollowUpTask?.cancel()
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
        }
    }

    @discardableResult
    public func refresh() -> Bool {
        let newTrust = Self.checkSystemTrust(prompt: false)
        let newSuppressed = Self.readForceClickSuppressed()

        if newSuppressed != isSystemForceClickSuppressed {
            isSystemForceClickSuppressed = newSuppressed
        }

        if newTrust {
            if didUpdateSinceLastTrust {
                didUpdateSinceLastTrust = false
            }
            defaults.removeObject(forKey: Self.postUpdateMarkerKey)
        }

        if newTrust != isTrusted {
            isTrusted = newTrust
            if newTrust {
                stopPolling()
            }
            onTrustChanged?(newTrust)
        }
        return newTrust
    }

    public func requestPermissionPrompt() {
        if didUpdateSinceLastTrust {
            resetAndRequestPermission()
            return
        }

        let trusted = Self.checkSystemTrust(prompt: true)
        if trusted != isTrusted {
            isTrusted = trusted
            onTrustChanged?(trusted)
        }
        if !trusted {
            openAccessibilitySettings()
            startPollingIfNeeded(resetBackoff: true)
        }
    }

    /// Clears any stale macOS TCC Accessibility entry for this bundle (common after ad-hoc updates
    /// where System Settings still displays the toggle as enabled for an old binary signature),
    /// then re-prompts macOS so the current build can be granted cleanly.
    public func resetAndRequestPermission() {
        Self.resetAccessibilityTCEntry()

        let trusted = Self.checkSystemTrust(prompt: true)
        if trusted != isTrusted {
            isTrusted = trusted
            onTrustChanged?(trusted)
        }
        if !trusted {
            openAccessibilitySettings()
            startPollingIfNeeded(resetBackoff: true)
        }
    }

    public func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    public func openTrackpadSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Trackpad-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.trackpad"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    /// Watches for Accessibility grant via macOS's zero-CPU `com.apple.accessibility.api`
    /// distributed notification plus a bounded backoff polling fallback that stops automatically
    /// after ~2 minutes so leaving permission ungranted never causes indefinite timer wakeups.
    public func startPollingIfNeeded(resetBackoff: Bool = false) {
        guard !isTrusted else {
            stopPolling()
            return
        }

        installDistributedObserverIfNeeded()

        if resetBackoff {
            pollingTask?.cancel()
            pollingTask = nil
        }
        guard pollingTask == nil else { return }

        // Responsive for 30s while the user is in System Settings, then exponentially back off
        // and stop polling altogether (the distributed notification remains active with 0 wakeups).
        let intervalsMilliseconds: [UInt64] =
            Array(repeating: 1_500, count: 20) +
            [3_000, 5_000, 10_000, 20_000, 30_000, 30_000]

        pollingTask = Task { [weak self] in
            for delayMs in intervalsMilliseconds {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self else { return }
                if self.refresh() {
                    return
                }
            }
            if !Task.isCancelled {
                self?.pollingTask = nil
            }
        }
    }

    public func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
        notificationFollowUpTask?.cancel()
        notificationFollowUpTask = nil
        removeDistributedObserver()
    }

    private func installDistributedObserverIfNeeded() {
        guard accessibilityObserver == nil else { return }
        accessibilityObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.accessibilityDistributedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.refresh() {
                    return
                }
                // TCC can commit the Accessibility grant slightly after posting the notification.
                self.notificationFollowUpTask?.cancel()
                self.notificationFollowUpTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    _ = self?.refresh()
                }
            }
        }
    }

    private func removeDistributedObserver() {
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
            self.accessibilityObserver = nil
        }
    }

    private static func checkSystemTrust(prompt: Bool) -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Runs `tccutil reset Accessibility <bundleID>` (no sudo needed) to remove a stale TCC record
    /// whose code signature no longer matches the running app bundle.
    private static func resetAccessibilityTCEntry() {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", bundleID]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            // Best-effort reset; continue to system prompt regardless.
        }
    }

    /// Reads the macOS Trackpad "Force Click and haptic feedback" preference if present.
    /// Returns `true` only when macOS explicitly reports Force Click is suppressed.
    private static func readForceClickSuppressed() -> Bool {
        if let suite = UserDefaults(suiteName: "com.apple.AppleMultitouchTrackpad"),
           suite.object(forKey: "ForceSuppressed") != nil {
            return suite.bool(forKey: "ForceSuppressed")
        }
        return false
    }
}
