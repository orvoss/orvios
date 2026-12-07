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
    public private(set) var isResettingPermission: Bool = false
    public private(set) var lastResetError: String?

    public var onTrustChanged: ((Bool) -> Void)?

    @ObservationIgnored
    private nonisolated(unsafe) var pollingTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var notificationFollowUpTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var resetTask: Task<Void, Never>?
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
        resetTask?.cancel()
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
            if lastResetError != nil {
                lastResetError = nil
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
        lastResetError = nil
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

    /// Clears any stale system macOS TCC Accessibility entry for this bundle using administrator
    /// authorization (`tccutil reset Accessibility <bundleID>`), then re-prompts macOS so the
    /// current build can be granted cleanly.
    public func resetAndRequestPermission() {
        guard !isResettingPermission else { return }

        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            lastResetError = "Could not determine the app bundle identifier. Remove orvios with the “−” button in Accessibility Settings and add it again."
            openAccessibilitySettings()
            startPollingIfNeeded(resetBackoff: true)
            return
        }

        isResettingPermission = true
        lastResetError = nil

        resetTask?.cancel()
        resetTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isResettingPermission = false
                self.resetTask = nil
            }

            do {
                try await Self.resetAccessibilityTCEntryPrivileged(bundleID: bundleID)
                guard !Task.isCancelled else { return }

                self.didUpdateSinceLastTrust = false
                self.defaults.removeObject(forKey: Self.postUpdateMarkerKey)

                let trusted = Self.checkSystemTrust(prompt: true)
                if trusted != self.isTrusted {
                    self.isTrusted = trusted
                    if trusted {
                        self.stopPolling()
                    }
                    self.onTrustChanged?(trusted)
                }
                if !trusted {
                    self.openAccessibilitySettings()
                    self.startPollingIfNeeded(resetBackoff: true)
                }
            } catch TCCResetError.authorizationCancelled {
                // User cancelled Touch ID / password sheet; leave state clean.
            } catch {
                guard !Task.isCancelled else { return }
                self.lastResetError = "Could not reset Accessibility automatically (\(error.localizedDescription)). Remove orvios using the “−” button in Accessibility Settings, then add it again."
                self.openAccessibilitySettings()
                self.startPollingIfNeeded(resetBackoff: true)
            }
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

    private enum TCCResetError: LocalizedError, Sendable {
        case authorizationCancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .authorizationCancelled:
                return "Administrator authorization was cancelled."
            case .failed(let detail):
                return detail
            }
        }
    }

    /// Runs `/usr/bin/tccutil reset Accessibility <bundleID>` with administrator privileges so macOS
    /// clears the system TCC database (`/Library/Application Support/com.apple.TCC/TCC.db`), rather
    /// than silently failing or only touching the per-user database.
    private nonisolated static func resetAccessibilityTCEntryPrivileged(bundleID: String) async throws {
        let shellScript = "/usr/bin/tccutil reset Accessibility \(shellSingleQuoted(bundleID))"
        let appleScriptSource = "do shell script \(appleScriptQuoted(shellScript)) with administrator privileges"

        try await Task.detached(priority: .userInitiated) {
            var errorDict: NSDictionary?
            guard let script = NSAppleScript(source: appleScriptSource) else {
                throw TCCResetError.failed("Could not prepare administrator authorization prompt.")
            }
            _ = script.executeAndReturnError(&errorDict)
            if let errorDict {
                let errorNumber = (errorDict[NSAppleScript.errorNumber] as? NSNumber)?.intValue
                if errorNumber == -128 {
                    throw TCCResetError.authorizationCancelled
                }
                let message = (errorDict[NSAppleScript.errorMessage] as? String)
                    ?? "tccutil failed to reset Accessibility."
                throw TCCResetError.failed(message)
            }
        }.value
    }

    private nonisolated static func shellSingleQuoted(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private nonisolated static func appleScriptQuoted(_ string: String) -> String {
        let escaped = string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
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
