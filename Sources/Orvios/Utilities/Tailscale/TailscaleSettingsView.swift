import OrviosCore
import SwiftUI

public struct TailscaleSettingsView: View {
    @Bindable var utility: TailscaleUtility
    @State private var cliPathDraft: String = ""

    public init(utility: TailscaleUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            behaviorSection
            shortcutSection
            installationSection
        }
        .formStyle(.grouped)
        .onAppear {
            cliPathDraft = utility.configuration.customCLIPath ?? ""
            utility.refreshStatus()
        }
    }

    // MARK: - Sections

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
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("Enabled", isOn: $utility.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.vertical, 2)
        }
    }

    private var behaviorSection: some View {
        Section("Menu Bar & Behavior") {
            Picker("Menu Bar Style", selection: $utility.configuration.menuBarStyle) {
                ForEach(TailscaleMenuBarStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }

            Toggle("Allow Local Network Access on Exit Node", isOn: $utility.configuration.allowExitNodeLANAccess)
            Text("Passes --exit-node-allow-lan-access=true when routing traffic through an exit node so printers and local devices remain reachable.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Show Offline Devices by Default", isOn: $utility.configuration.showOfflinePeers)

            Toggle("Click Tile Toggles Connection Directly", isOn: $utility.configuration.openDirectActionTogglesConnection)
            Text("Clicking the Tailscale tile or pinned menu bar icon connects or disconnects immediately. Right-click or Option-click still opens controls.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Refresh Interval", selection: $utility.configuration.pollIntervalSeconds) {
                ForEach(TailscaleConfiguration.supportedPollIntervals, id: \.self) { seconds in
                    Text("\(seconds) seconds").tag(seconds)
                }
            }
            Text("Status refreshes automatically only while the popover is open or Tailscale is pinned to the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    private var shortcutSection: some View {
        Section("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Tailscale Connection")
                    Text("Connects or disconnects Tailscale from any app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HotkeyRecorderControl(
                    shortcut: Binding(
                        get: { utility.configuration.toggleShortcut },
                        set: { utility.setToggleShortcut($0) }
                    )
                )
            }

            if utility.hotkeyRegistrationFailed {
                Text("That shortcut could not be registered because another app or macOS already uses it.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var installationSection: some View {
        Section("Installation & CLI") {
            LabeledContent("CLI Path") {
                Text(utility.snapshot.cliPath ?? "Not detected")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(utility.snapshot.cliPath == nil ? .orange : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let version = utility.snapshot.version, !version.isEmpty {
                LabeledContent("Version") {
                    Text(version)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Custom CLI Path Override")
                HStack(spacing: 8) {
                    TextField("/opt/homebrew/bin/tailscale", text: $cliPathDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            applyCLIPathDraft()
                        }

                    Button("Apply") {
                        applyCLIPathDraft()
                    }
                    .controlSize(.small)

                    if utility.configuration.customCLIPath != nil {
                        Button("Clear") {
                            cliPathDraft = ""
                            utility.configuration.customCLIPath = nil
                        }
                        .controlSize(.small)
                    }
                }
                Text("Leave blank to auto-detect the Tailscale Mac app CLI or Homebrew binary.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button("Open Admin Console") {
                    utility.openAdminConsole()
                }
                .controlSize(.small)

                if utility.snapshot.appPath != nil {
                    Button("Launch Tailscale App") {
                        utility.launchTailscaleApp()
                    }
                    .controlSize(.small)
                } else {
                    Button("Download Tailscale") {
                        utility.openDownloadPage()
                    }
                    .controlSize(.small)
                }

                Spacer()

                Button("Refresh Now") {
                    utility.refreshStatus()
                }
                .controlSize(.small)
                .disabled(!utility.isEnabled || utility.isRefreshing)
            }
        }
    }

    private func applyCLIPathDraft() {
        utility.configuration.customCLIPath = TailscaleConfiguration.normalizedPath(cliPathDraft)
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return utility.isConnected ? .green : .blue
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
