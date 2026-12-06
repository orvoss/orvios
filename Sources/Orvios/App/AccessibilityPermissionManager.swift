import AppKit
import ApplicationServices
import Foundation
import Observation

@MainActor
@Observable
public final class AccessibilityPermissionManager {
    public private(set) var isTrusted: Bool
    public private(set) var isSystemForceClickSuppressed: Bool = false

    public var onTrustChanged: ((Bool) -> Void)?

    private var pollingTimer: Timer?

    public init() {
        self.isTrusted = Self.checkSystemTrust(prompt: false)
        self.isSystemForceClickSuppressed = Self.readForceClickSuppressed()
    }

    deinit {
        pollingTimer?.invalidate()
    }

    @discardableResult
    public func refresh() -> Bool {
        let newTrust = Self.checkSystemTrust(prompt: false)
        let newSuppressed = Self.readForceClickSuppressed()

        if newSuppressed != isSystemForceClickSuppressed {
            isSystemForceClickSuppressed = newSuppressed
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
        guard !isTrusted, pollingTimer == nil else { return }
        pollingTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                _ = self?.refresh()
            }
        }
    }

    public func stopPolling() {
        pollingTimer?.invalidate()
        pollingTimer = nil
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
