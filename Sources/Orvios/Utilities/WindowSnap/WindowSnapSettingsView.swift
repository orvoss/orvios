import AppKit
import OrviosCore
import SwiftUI
import UniformTypeIdentifiers

public struct WindowSnapSettingsView: View {
    @Bindable var utility: WindowSnapUtility
    @State private var manualBundleID: String = ""

    public init(utility: WindowSnapUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            statusSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            modifierDragSection
            edgeSnapSection
            gapsSection
            shortcutsSection
            excludedAppsSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    // MARK: - Status & Permission

    private var statusSection: some View {
        Section("Window Snap") {
            Toggle("Enable Window Snap", isOn: $utility.isEnabled)

            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility Permission")
                        Text(permissionSubtitle)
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

            if utility.isEnabled && utility.permissionManager.isTrusted && utility.configuration.needsEventTap && !utility.isTapRunning {
                HStack {
                    Label("Modifier drag / edge-snap event tap is currently paused.", systemImage: "bolt.slash.fill")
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

    private var permissionSubtitle: String {
        if utility.permissionManager.isTrusted {
            return "Granted — orvios can position and resize windows across displays."
        }
        if utility.permissionManager.didUpdateSinceLastTrust {
            return "macOS kept a stale Accessibility entry from a previous build. Reset and grant access to re-enable Window Snap."
        }
        return "Required to move and resize application windows via macOS Accessibility."
    }

    // MARK: - Modifier Move & Resize

    private var modifierDragSection: some View {
        Section("Modifier Move & Resize (EasyMove+Resize)") {
            Toggle("Move Windows by Holding Modifiers + Left-Drag", isOn: $utility.configuration.modifierMoveEnabled)
            Toggle("Resize Windows Anywhere Inside Frame", isOn: $utility.configuration.modifierResizeEnabled)

            Picker("Modifier Keys", selection: $utility.configuration.dragModifierPreset) {
                ForEach(WindowDragModifierPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            if utility.configuration.modifierResizeEnabled {
                Picker("Resize Trigger", selection: $utility.configuration.resizeTrigger) {
                    ForEach(WindowResizeTrigger.allCases) { trigger in
                        Text(trigger.displayName).tag(trigger)
                    }
                }

                if utility.configuration.dragModifierPreset == .controlShift {
                    if utility.configuration.resizeTrigger == .leftDragWithShift {
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("⌃⇧ already includes Shift, so Modifiers + Shift + Left-Drag conflicts with Move and will not resize windows.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Spacer(minLength: 4)
                            Button("Use Right-Drag") {
                                utility.configuration.resizeTrigger = .rightDragWithModifiers
                            }
                            .controlSize(.small)
                        }
                    } else if utility.configuration.resizeTrigger == .both {
                        Text("⌃⇧ already includes Shift, so resizing uses ⌃⇧ + Right-Drag.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text("Hold the chosen modifiers and drag anywhere inside a window without aiming for title bars or thin edges.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Drag to Edge

    private var edgeSnapSection: some View {
        Section("Drag-to-Edge Snapping") {
            Toggle("Snap Windows When Dragged to Screen Edges & Corners", isOn: $utility.configuration.dragToEdgeEnabled)

            if utility.configuration.dragToEdgeEnabled {
                Toggle("Show Translucent Snap Preview Overlay", isOn: $utility.configuration.showSnapPreviewOverlay)

                HStack {
                    Text("Edge Sensitivity")
                    Spacer()
                    Text("\(Int(utility.configuration.edgeSnapThreshold)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: $utility.configuration.edgeSnapThreshold,
                    in: WindowSnapConfiguration.minEdgeThreshold...WindowSnapConfiguration.maxEdgeThreshold,
                    step: 2
                )
            }
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Gaps

    private var gapsSection: some View {
        Section("Window Padding & Gaps") {
            HStack {
                Text("Gap Between Windows")
                Spacer()
                Text("\(Int(utility.configuration.windowGap)) pt")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: $utility.configuration.windowGap,
                in: WindowSnapConfiguration.minGap...WindowSnapConfiguration.maxGap,
                step: 2
            )

            HStack {
                Text("Screen Edge Margin")
                Spacer()
                Text("\(Int(utility.configuration.screenEdgeGap)) pt")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: $utility.configuration.screenEdgeGap,
                in: WindowSnapConfiguration.minGap...WindowSnapConfiguration.maxGap,
                step: 2
            )
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Keyboard Shortcuts

    private var shortcutsSection: some View {
        Section {
            HStack {
                Text("Customize global shortcuts for any layout.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset Defaults") {
                    utility.resetShortcutsToDefaults()
                }
                .controlSize(.small)
            }

            ForEach(WindowSnapCategory.allCases) { category in
                Text(category.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)

                ForEach(WindowSnapAction.actions(in: category)) { action in
                    HStack {
                        Label(action.displayName, systemImage: action.symbolName)
                        Spacer()
                        if utility.failedShortcutActions.contains(action) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .help("Shortcut already in use by another app")
                        }
                        HotkeyRecorderControl(
                            shortcut: Binding(
                                get: { utility.configuration.shortcuts[action] },
                                set: { utility.setShortcut($0, for: action) }
                            )
                        )
                    }
                }
            }
        } header: {
            Text("Keyboard Shortcuts")
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Excluded Apps

    private var excludedAppsSection: some View {
        Section("Excluded Applications") {
            if utility.configuration.excludedBundleIdentifiers.isEmpty {
                Text("Window Snap is active in all applications.")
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
