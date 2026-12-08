import OrviosCore
import SwiftUI

public struct KeyboardLockSettingsView: View {
    @Bindable var utility: KeyboardLockUtility

    public init(utility: KeyboardLockUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            if !utility.permissionManager.isTrusted || utility.lastErrorMessage != nil {
                permissionSection
            }
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            cleaningBehaviorSection
            hudSection
            shortcutSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
            utility.refreshHardwareSnapshot()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        Section {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(headerTint.opacity(0.16))
                        .frame(width: 38, height: 38)
                    Image(systemName: utility.menuBarSymbolName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(headerTint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(utility.descriptor.name)
                        .font(.headline)
                    Text(utility.statusLine)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if utility.isLocked {
                    Button {
                        utility.unlockKeyboard(reason: .manual)
                    } label: {
                        Label("Unlock", systemImage: "lock.open.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                } else {
                    Button {
                        utility.lockKeyboard()
                    } label: {
                        Label("Lock Now", systemImage: "lock.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!utility.isEnabled || !utility.permissionManager.isTrusted)
                }

                Toggle("Active", isOn: $utility.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.vertical, 2)

            Text("Blocks keystrokes, modifier keys, and media/brightness/volume keys while leaving your mouse and trackpad active. Zero background overhead when unlocked.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Accessibility Permission

    private var permissionSection: some View {
        Section("Accessibility Permission") {
            if !utility.permissionManager.isTrusted {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        utility.permissionManager.didUpdateSinceLastTrust
                            ? "macOS kept a stale Accessibility entry from a previous build. Reset and grant access to enable Keyboard Clean Lock."
                            : "Accessibility permission is required so orvios can suppress keyboard events while locked."
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)

                    if let resetError = utility.permissionManager.lastResetError {
                        Text(resetError)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    HStack(spacing: 8) {
                        let isResetting = utility.permissionManager.isResettingPermission
                        let primaryTitle = utility.permissionManager.didUpdateSinceLastTrust
                            ? (isResetting ? "Resetting…" : "Reset & Grant")
                            : "Grant Access"

                        Button(primaryTitle) {
                            utility.requestAccessibilityPermission()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isResetting)

                        if !utility.permissionManager.didUpdateSinceLastTrust {
                            Button(isResetting ? "Resetting…" : "Reset Entry") {
                                utility.resetAndRequestAccessibilityPermission()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isResetting)
                        }

                        Button("Check") {
                            utility.refreshPermissions()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isResetting)
                    }
                }
                .padding(.vertical, 2)
            }

            if let errorMessage = utility.lastErrorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Cleaning Behavior

    private var cleaningBehaviorSection: some View {
        Section("Cleaning Behavior") {
            Picker("Keyboard Scope", selection: $utility.configuration.lockScope) {
                ForEach(KeyboardLockScope.allCases) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }

            Text(utility.configuration.lockScope.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(detectedHardwareSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.lockScope == .builtInOnly
                && utility.hardwareSnapshot.hasAmbiguousBuiltInClassification {
                Label(
                    "Your external keyboard shares the same macOS keyboard type ID as the built-in keyboard, so Built-In Only cannot reliably distinguish them. Use All Keyboards for guaranteed cleaning protection.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            Picker("Auto-Unlock Timer", selection: $utility.configuration.autoUnlockSeconds) {
                ForEach(autoUnlockPickerOptions, id: \.self) { seconds in
                    Text(KeyboardLockConfiguration.formatAutoUnlockLongLabel(seconds)).tag(seconds)
                }
            }

            Text("Built-in failsafes automatically unlock your keyboard on system sleep, display sleep, screen lock, Accessibility revocation, or app quit.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var autoUnlockPickerOptions: [Int] {
        var options = KeyboardLockConfiguration.autoUnlockPresets
        let current = utility.configuration.autoUnlockSeconds
        if !options.contains(current) {
            options.append(current)
            options.sort()
        }
        return options
    }

    private var detectedHardwareSummary: String {
        let hw = utility.hardwareSnapshot
        switch (hw.hasBuiltInKeyboard, hw.hasExternalKeyboard) {
        case (true, true):
            return "Detected hardware: Built-in keyboard and external keyboard."
        case (true, false):
            return "Detected hardware: Built-in keyboard."
        case (false, true):
            return "Detected hardware: External keyboard only."
        case (false, false):
            return "Detected hardware: No HID keyboards reported yet."
        }
    }

    // MARK: - Floating HUD

    private var hudSection: some View {
        Section("Locked State Banner") {
            Toggle(
                "Show Floating Unlock Banner While Locked",
                isOn: $utility.configuration.showFloatingHUD
            )

            Toggle(
                "Show Blocked Keystroke Counter",
                isOn: $utility.configuration.showBlockedKeyCount
            )

            Toggle(
                "Show Hardware Power / Touch ID Note",
                isOn: $utility.configuration.showHardwareKeyNote
            )

            Text("Hardware Power and Touch ID presses are handled by macOS at the kernel level and cannot be suppressed by any app.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Global Shortcut

    private var shortcutSection: some View {
        Section("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Keyboard Clean Lock")
                    Text("Locks or unlocks the keyboard from anywhere on macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HotkeyRecorderControl(shortcut: $utility.configuration.toggleHotkey)
            }

            if utility.hotkeyRegistrationFailed {
                Text("That shortcut is already in use by another app. Try a different combination.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var headerTint: Color {
        if utility.isLocked {
            return .orange
        }
        switch utility.healthState {
        case .active:
            return .accentColor
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
