import AppKit
import ApplicationServices
import Foundation
import Observation

@MainActor
@Observable
public final class AccessibilityPermissionManager {
    public nonisolated static let postUpdateMarkerKey = "orvios.updater.justUpdatedFromCommit"

    public private(set) var isTrusted: Bool
    public private(set) var isSystemForceClickSuppressed: Bool = false
    public private(set) var didUpdateSinceLastTrust: Bool = false

    public var onTrustChanged: ((Bool) -> Void)?

    @ObservationIgnored
    private nonisolated(unsafe) var pollingTask: Task<Void, Never>?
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
        let trusted = Self.checkSystemTrust(prompt: true)
        if trusted != isTrusted {
            isTrusted = trusted
            onTrustChanged?(trusted)
        }
        if !trusted {
            openAccessibilitySettings()
            startPollingIfNeeded()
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

    public func startPollingIfNeeded() {
        guard !isTrusted, pollingTask == nil else { return }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { break }
                _ = self?.refresh()
            }
        }
    }

    public func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    private static func checkSystemTrust(prompt: Bool) -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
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
