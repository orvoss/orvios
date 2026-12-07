import OrviosCore
import SwiftUI

public struct KeyRemapsPopoverView: View {
    @Bindable var utility: KeyRemapsUtility
    let openSettings: () -> Void

    public init(utility: KeyRemapsUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            statusBanner

            Divider()
                .opacity(0.6)

            capsLockSection

            quickPresetsSection

            Divider()
                .opacity(0.6)

            keyboardScopeSection

            Divider()
                .opacity(0.6)

            footerRow
        }
        .padding(14)
        .frame(width: 296)
        .onAppear {
            utility.refreshPermissions()
            utility.refreshKeyboardsAndReapply()
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(iconTint.opacity(0.16))
                    .frame(width: 30, height: 30)
                Image(systemName: utility.descriptor.symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(iconTint)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(utility.descriptor.name)
                    .font(.system(size: 13, weight: .semibold))
                Text(utility.statusLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Toggle("", isOn: $utility.isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    // MARK: - Status Banner

    @ViewBuilder
    private var statusBanner: some View {
        switch utility.healthState {
        case .needsPermission:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text("Accessibility Needed for Hyper Key")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(
                    utility.permissionManager.didUpdateSinceLastTrust
                        ? "macOS kept a stale Accessibility entry from a previous build. Reset and grant access to activate Hyper Key."
                        : "Allow orvios in Accessibility settings so Hyper Key can inject ⌃⌥⇧⌘ and Tap-for-Escape. Hardware 1-to-1 remaps work without it."
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                if let resetError = utility.permissionManager.lastResetError {
                    Text(resetError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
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
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.11))
            )

        case .error(let detail):
            HStack(spacing: 8) {
                Image(systemName: "bolt.slash.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(utility.configuration.requiresEventTap && !utility.isHyperTapRunning ? "Restart" : "Retry") {
                    if utility.configuration.requiresEventTap && !utility.isHyperTapRunning {
                        utility.restartHyperTap()
                    } else {
                        utility.refreshKeyboardsAndReapply()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.11))
            )

        case .active, .disabled:
            EmptyView()
        }
    }

    // MARK: - Caps Lock Presets

    private var capsLockSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Caps Lock")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if utility.configuration.capsLockPreset != .none {
                    Text(utility.configuration.capsLockPreset.shortLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
            }

            HStack(spacing: 5) {
                ForEach(CapsLockPreset.allCases) { preset in
                    let isSelected = utility.configuration.capsLockPreset == preset
                    Button {
                        utility.setCapsLockPreset(preset)
                    } label: {
                        Text(preset.shortLabel)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.accentColor : .primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            if utility.configuration.capsLockPreset == .hyperKey {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Tap for Escape")
                            .font(.system(size: 11.5, weight: .medium))
                        Text("Hold for ⌃⌥⇧⌘ · Tap ≤ \(utility.configuration.hyperTapThresholdMs)ms for ⎋")
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $utility.configuration.hyperTapForEscape)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }
        }
        .disabled(!utility.isEnabled)
        .opacity(utility.isEnabled ? 1.0 : 0.55)
    }

    // MARK: - Modifier Quick Presets

    private var quickPresetsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Swap Fn / Globe ↔ Left Ctrl")
                        .font(.system(size: 12, weight: .medium))
                    Text("Hardware remap for corner Control")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $utility.configuration.swapFnAndLeftControl)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            HStack {
                Text("Right ⌘")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Picker("", selection: $utility.configuration.rightCommandPreset) {
                    ForEach(RightCommandPreset.allCases) { preset in
                        Text(preset.shortLabel).tag(preset)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 128)
            }

            HStack {
                Text("Right ⌥")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Picker("", selection: $utility.configuration.rightOptionPreset) {
                    ForEach(RightOptionPreset.allCases) { preset in
                        Text(preset.shortLabel).tag(preset)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 128)
            }
        }
        .disabled(!utility.isEnabled)
        .opacity(utility.isEnabled ? 1.0 : 0.55)
    }

    // MARK: - Keyboard Scope

    private var keyboardScopeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Target Keyboards")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(keyboardSummaryCaption)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Picker("Target Keyboards", selection: $utility.configuration.keyboardScope) {
                ForEach(KeyboardTargetScope.allCases) { scope in
                    Text(scope.shortLabel).tag(scope)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
        .disabled(!utility.isEnabled)
        .opacity(utility.isEnabled ? 1.0 : 0.55)
    }

    // MARK: - Footer

    private var footerRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            if utility.hotkeyRegistrationFailed {
                Text("Toggle shortcut is already in use by another app.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if let shortcut = utility.configuration.toggleShortcut {
                    Text(shortcut.displayString)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                } else {
                    let customCount = utility.configuration.customMappings.filter(\.isEnabled).count
                    Text(customCount == 0 ? utility.activeBackend.displayName : "\(customCount) custom rule\(customCount == 1 ? "" : "s")")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if utility.configuration.hasAnyActiveRemap {
                    Button("Reset") {
                        utility.resetPresets()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }

                Button("Settings…") {
                    openSettings()
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
            }
        }
    }

    // MARK: - Helpers

    private var keyboardSummaryCaption: String {
        let total = utility.detectedKeyboards.count
        if total == 0 {
            return utility.activeBackend.displayName
        }
        let matched = utility.detectedKeyboards.filter { utility.configuration.keyboardScope.matches($0) }.count
        return "\(matched)/\(total) matched"
    }

    private var iconTint: Color {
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
