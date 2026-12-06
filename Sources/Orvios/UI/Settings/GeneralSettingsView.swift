import AppKit
import SwiftUI

public struct GeneralSettingsView: View {
    @Bindable var preferences: AppPreferences
    @Bindable var registry: UtilityRegistry
    @Bindable var launchAtLogin: LaunchAtLoginManager
    let onSelectUtility: (String) -> Void
    let onQuit: () -> Void

    public init(
        preferences: AppPreferences,
        registry: UtilityRegistry,
        launchAtLogin: LaunchAtLoginManager,
        onSelectUtility: @escaping (String) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.registry = registry
        self.launchAtLogin = launchAtLogin
        self.onSelectUtility = onSelectUtility
        self.onQuit = onQuit
    }

    public var body: some View {
        let _ = registry.stateRevision

        Form {
            Section("Startup") {
                Toggle(
                    "Launch at Login",
                    isOn: Binding(
                        get: { launchAtLogin.isEnabled },
                        set: { launchAtLogin.setEnabled($0) }
                    )
                )

                if !launchAtLogin.statusDescription.isEmpty {
                    Text(launchAtLogin.statusDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let error = launchAtLogin.lastErrorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("Menu Bar Hub") {
                Picker("Menu Bar Icon", selection: $preferences.menuBarIcon) {
                    ForEach(MenuBarIconStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbolName)
                            .tag(style)
                    }
                }

                Picker("Utility Icon Click", selection: $preferences.tileClickBehavior) {
                    ForEach(UtilityTileClickBehavior.allCases) { behavior in
                        Text(behavior.title).tag(behavior)
                    }
                }
                Text(preferences.tileClickBehavior.hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Close Utility Bar After Quick Toggle", isOn: $preferences.autoCloseAfterQuickToggle)
            }

            Section("Installed Utilities") {
                ForEach(registry.entries) { entry in
                    let utility = entry.utility
                    HStack(spacing: 10) {
                        Image(systemName: utility.descriptor.symbolName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(utility.healthState.isHealthyActive ? Color.accentColor : .secondary)
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )

                        VStack(alignment: .leading, spacing: 1) {
                            Text(utility.descriptor.name)
                            Text(utility.descriptor.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button("Configure") {
                            onSelectUtility(utility.id)
                        }
                        .controlSize(.small)

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { utility.isEnabled },
                                set: { utility.isEnabled = $0 }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }
            }

            Section("About") {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(appVersionString)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if let commit = Bundle.main.object(forInfoDictionaryKey: "OrviosBuildShortCommit") as? String,
                   !commit.isEmpty {
                    HStack {
                        Text("Build Commit")
                        Spacer()
                        Text(commit)
                            .foregroundStyle(.secondary)
                            .font(.system(.body, design: .monospaced))
                    }
                }

                HStack {
                    Spacer()
                    Button("Quit orvios", role: .destructive) {
                        onQuit()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLogin.refresh()
        }
    }

    private var appVersionString: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }
}
