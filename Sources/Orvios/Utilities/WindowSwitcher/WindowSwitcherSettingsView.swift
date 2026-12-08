import AppKit
import OrviosCore
import SwiftUI
import UniformTypeIdentifiers

public struct WindowSwitcherSettingsView: View {
    @Bindable var utility: WindowSwitcherUtility
    @State private var manualBundleID: String = ""

    public init(utility: WindowSwitcherUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            statusSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutSection
            filteringSection
            previewsSection
            excludedAppsSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    // MARK: - Header & Accessibility Permission

    private var statusSection: some View {
        Section("Window Switcher") {
            Toggle("Enable Window Switcher", isOn: $utility.isEnabled)

            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility Permission")
                        Text(accessibilitySubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: utility.permissionManager.isTrusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .foregroundStyle(utility.permissionManager.isTrusted ? .green : .orange)
                }

                Spacer()

                if !utility.permissionManager.isTrusted {
                    let isResetting = utility.permissionManager.isResettingPermission
                    let primaryTitle = utility.permissionManager.didUpdateSinceLastTrust
                        ? (isResetting ? "Resetting…" : "Reset & Grant")
                        : "Grant Access"

                    HStack(spacing: 6) {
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
                } else {
                    Text("Granted")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            if let resetError = utility.permissionManager.lastResetError {
                Text(resetError)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if utility.isEnabled && utility.permissionManager.isTrusted && !utility.isTapRunning {
                HStack {
                    Label("Window Switcher event tap is currently paused.", systemImage: "bolt.slash.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Restart Tap") {
                        utility.restartTap()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var accessibilitySubtitle: String {
        if utility.permissionManager.isTrusted {
            return "Granted — orvios can intercept the switcher shortcut and raise, close, or minimize windows."
        }
        if utility.permissionManager.didUpdateSinceLastTrust {
            return "macOS kept a stale Accessibility entry from a previous build. Reset and grant access to re-enable Window Switcher."
        }
        return "Required to intercept the switcher shortcut and switch between individual application windows."
    }

    // MARK: - Shortcut

    private var shortcutSection: some View {
        Section("Activation Shortcut") {
            HStack {
                Text("Cycle Windows")
                Spacer()
                HotkeyRecorderControl(
                    shortcut: Binding(
                        get: { utility.configuration.triggerShortcut },
                        set: { utility.setTriggerShortcut($0) }
                    ),
                    mode: .globalShortcut,
                    placeholder: "Record Shortcut",
                    allowClear: false
                )
            }

            HStack {
                Text("Add ⇧ to cycle backward. Release the modifier key to switch immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset Default (\(WindowSwitcherConfiguration.defaultTriggerShortcut.displayString))") {
                    utility.resetTriggerShortcut()
                }
                .controlSize(.small)
                .disabled(utility.configuration.triggerShortcut == WindowSwitcherConfiguration.defaultTriggerShortcut)
            }

            Text("While open: press W to close window, M to minimize, H to hide app, Q to quit app, or ⎋ to cancel.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Filtering

    private var filteringSection: some View {
        Section("Window Filtering") {
            Picker("Scope", selection: $utility.configuration.filterScope) {
                ForEach(WindowFilterScope.allCases) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }

            Text(utility.configuration.filterScope.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Include Minimized Windows", isOn: $utility.configuration.includeMinimizedWindows)
            Toggle("Include Hidden Apps", isOn: $utility.configuration.includeHiddenApps)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Previews & Screen Recording

    private var previewsSection: some View {
        Section("Window Previews") {
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Screen Recording Permission")
                        Text(screenRecordingSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: utility.hasScreenRecordingPermission ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .foregroundStyle(utility.hasScreenRecordingPermission ? .green : .orange)
                }

                Spacer()

                if utility.hasScreenRecordingPermission {
                    Text("Granted")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else {
                    Button("Grant Screen Recording…") {
                        utility.requestScreenRecordingPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            Toggle("Show Live Window Thumbnails", isOn: $utility.configuration.showWindowThumbnails)
                .disabled(!utility.isEnabled)

            Text("Live previews are opt-in and only use ScreenCaptureKit when enabled and Screen Recording permission is granted.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var screenRecordingSubtitle: String {
        if utility.hasScreenRecordingPermission {
            return "Granted — live window preview thumbnails can be captured when enabled."
        }
        return "Optional — required only if you enable live window thumbnails."
    }

    // MARK: - Excluded Apps

    private var excludedAppsSection: some View {
        Section("Excluded Applications") {
            if utility.configuration.excludedBundleIdentifiers.isEmpty {
                Text("All regular applications are shown in the switcher.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(utility.configuration.excludedBundleIdentifiers, id: \.self) { bundleID in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(utility.displayName(forBundleID: bundleID))
                            Text(bundleID)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            utility.removeExcludedApp(bundleID)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 8) {
                Button("Choose App…") {
                    chooseExcludedApp()
                }
                .controlSize(.small)

                TextField("com.example.app", text: $manualBundleID)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit {
                        addManualBundleID()
                    }

                Button("Add") {
                    addManualBundleID()
                }
                .controlSize(.small)
                .disabled(manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func addManualBundleID() {
        let trimmed = manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        utility.addExcludedApp(trimmed)
        manualBundleID = ""
    }

    private func chooseExcludedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Exclude"

        if panel.runModal() == .OK,
           let url = panel.url,
           let bundleID = Bundle(url: url)?.bundleIdentifier {
            utility.addExcludedApp(bundleID)
        }
    }
}
