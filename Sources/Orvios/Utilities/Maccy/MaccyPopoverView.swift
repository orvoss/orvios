import OrviosCore
import SwiftUI

public struct MaccyPopoverView: View {
    @Bindable var utility: MaccyUtility
    let openSettings: () -> Void

    public init(utility: MaccyUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            statusBanner

            if utility.isInstalled {
                openHistoryButton

                runningRow

                Divider()
                    .opacity(0.6)

                quickControls

                menuBarIconRow

                if let message = utility.lastActionMessage {
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()
                .opacity(0.6)

            footerRow
        }
        .padding(14)
        .frame(width: 288)
        .onAppear {
            utility.refreshPermissions()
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

    // MARK: - Banners

    @ViewBuilder
    private var statusBanner: some View {
        if !utility.isInstalled {
            notInstalledBanner
        } else if !utility.permissionManager.isTrusted {
            permissionBanner
        } else if utility.isMaccyPreferencesBlocked && utility.configuration.customPopupShortcut == nil {
            preferencesBlockedBanner
        }
    }

    private var notInstalledBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.app.fill")
                    .foregroundStyle(.blue)
                    .font(.system(size: 12))
                Text("Maccy Isn't Installed")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            Text("orvios opens your Maccy clipboard history from one place. Install Maccy, then come back and re-check.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Button("Get Maccy…") {
                    utility.openMaccyWebsite()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Re-check") {
                    utility.refreshMaccyState()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.blue.opacity(0.10))
        )
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12))
                Text("Accessibility Permission Required")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            Text(
                utility.permissionManager.didUpdateSinceLastTrust
                    ? "macOS kept a stale Accessibility entry from a previous build. Click below (requires admin authorization) to clear it and re-enable orvios."
                    : "Allow orvios in Accessibility settings so it can press Maccy's shortcut for you."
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
                    : "Grant Accessibility"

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
    }

    private var preferencesBlockedBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12))
                Text("Couldn't Read Maccy's Shortcut")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            Text("macOS blocked reading Maccy's settings, so orvios is assuming \(MaccyDefaultsParser.defaultPopupShortcut.displayString). Allow access to detect your shortcut, or set it in Settings.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Button(utility.isRequestingPreferencesAccess ? "Requesting…" : "Allow Access") {
                    utility.requestMaccyPreferencesAccess()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(utility.isRequestingPreferencesAccess)

                Button("Settings…") {
                    openSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.11))
        )
    }

    // MARK: - Main Controls

    private var canOpenHistory: Bool {
        utility.isEnabled && utility.isInstalled && utility.permissionManager.isTrusted
    }

    private var openHistoryButton: some View {
        Button {
            utility.openMaccyHistory()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "clipboard")
                    .font(.system(size: 12, weight: .semibold))
                Text("Open Maccy History")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 4)
                Text(utility.effectiveShortcut.displayString)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.22))
                    )
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.regular)
        .disabled(!canOpenHistory)
    }

    private var runningRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(utility.isRunning ? Color.green : Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)
            Text(utility.isRunning ? "Maccy is running" : "Maccy is not running")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()

            if utility.isRunning {
                Button("Quit") {
                    utility.quitMaccy()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else {
                Button(utility.isBusyWithMaccy ? "Launching…" : "Launch Maccy") {
                    utility.launchMaccy()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(utility.isBusyWithMaccy)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(utility.isRunning ? Color.green.opacity(0.09) : Color.primary.opacity(0.05))
        )
    }

    private var quickControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $utility.configuration.openMaccyOnTileClick) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Open Maccy Directly on Click")
                        .font(.system(size: 12))
                    Text("Option-click or right-click still opens these controls")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(!utility.isEnabled)

            if !utility.isMaccySandboxed && !utility.isMaccyPreferencesBlocked {
                Toggle(isOn: Binding(
                    get: { utility.maccyPreferences.ignoreEvents },
                    set: { utility.setMaccyClipboardCapturePaused($0) }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Pause Clipboard Capture")
                            .font(.system(size: 12))
                        Text("Temporarily stop Maccy from recording copied items")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(!utility.isEnabled)
            } else if utility.maccyPreferences.ignoreEvents {
                HStack(spacing: 5) {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 11))
                    Text("Clipboard capture is paused in Maccy")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Menu Bar Icon

    private var menuBarIconRow: some View {
        let iconVisible = utility.maccyPreferences.showInStatusBar
        return VStack(alignment: .leading, spacing: 6) {
            if utility.isMaccyPreferencesBlocked {
                HStack(spacing: 6) {
                    Image(systemName: "menubar.rectangle")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12))
                    Text("Maccy's menu bar icon status unavailable")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text("To keep only one icon in the menu bar, turn off the menu bar icon in Maccy's Settings.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: iconVisible ? "menubar.rectangle" : "checkmark.circle.fill")
                        .foregroundStyle(iconVisible ? Color.blue : Color.green)
                        .font(.system(size: 12))
                    Text(iconVisible ? "Maccy has its own menu bar icon" : "Maccy's menu bar icon is hidden")
                        .font(.system(size: 11.5, weight: .semibold))
                }

                if iconVisible {
                    if utility.isMaccySandboxed {
                        Text("To keep only one icon in the menu bar, turn off the menu bar icon in Maccy's Settings.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Hide it so orvios is the only icon you need.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Button("Hide Maccy's Menu Bar Icon") {
                            utility.setMaccyMenuBarIconVisible(false)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else if !utility.isMaccySandboxed {
                    Button("Show Maccy's Menu Bar Icon") {
                        utility.setMaccyMenuBarIconVisible(true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                if utility.needsMaccyRestart && utility.isRunning {
                    Button(utility.isBusyWithMaccy ? "Restarting…" : "Restart Maccy") {
                        utility.restartMaccy()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(utility.isBusyWithMaccy)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    // MARK: - Footer

    private var footerRow: some View {
        HStack {
            Text(shortcutFooterText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            Button("More Settings…") {
                openSettings()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5, weight: .medium))
        }
    }

    private var shortcutFooterText: String {
        let shortcut = utility.effectiveShortcut.displayString
        switch utility.resolvedShortcut.source {
        case .custom:
            return "Custom shortcut \(shortcut)"
        case .detected:
            return "Maccy shortcut \(shortcut)"
        case .maccyDefault:
            return "Default shortcut \(shortcut)"
        }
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
