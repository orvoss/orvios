import AppKit
import OrviosCore
import SwiftUI
import UniformTypeIdentifiers

public struct QuickSystemTogglesSettingsView: View {
    @Bindable var utility: QuickSystemTogglesUtility

    public init(utility: QuickSystemTogglesUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            holdCmdQSection
            popoverVisibilitySection
            quickActionsSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshSystemStates()
            utility.refreshPermissions()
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
                    Image(systemName: utility.descriptor.symbolName)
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

                Toggle("Active", isOn: $utility.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.vertical, 2)

            Text("Finder and macOS toggles run on demand with zero idle overhead. Accessibility access is only needed if you turn on Hold ⌘Q.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Hold ⌘Q Guard

    private var holdCmdQSection: some View {
        Section("Hold ⌘Q to Quit") {
            Toggle(
                "Require Holding ⌘Q Before Quitting Apps",
                isOn: Binding(
                    get: { utility.configuration.holdCmdQEnabled },
                    set: { utility.setHoldCmdQEnabled($0) }
                )
            )

            if utility.configuration.holdCmdQEnabled {
                if !utility.permissionManager.isTrusted {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Accessibility permission is required to intercept ⌘Q before apps quit.")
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
                } else if !utility.isTapRunning && utility.isEnabled {
                    HStack {
                        Text("Hold ⌘Q event tap is currently paused.")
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

            Group {
                HStack {
                    Text("Hold Duration")
                    Spacer()
                    Text(utility.formattedHoldDuration)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Slider(
                    value: Binding(
                        get: { utility.configuration.holdCmdQDurationSeconds },
                        set: { utility.configuration.holdCmdQDurationSeconds = ($0 * 10).rounded() / 10 }
                    ),
                    in: QuickSystemTogglesConfiguration.minHoldCmdQDuration...QuickSystemTogglesConfiguration.maxHoldCmdQDuration,
                    step: 0.1
                )

                Picker("App Filter", selection: $utility.configuration.holdCmdQFilterMode) {
                    ForEach(HoldCmdQFilterMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Text("\(utility.configuration.holdCmdQFilterMode.description) Finder and orvios are never intercepted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if utility.configuration.holdCmdQAppBundleIdentifiers.isEmpty {
                    Text(
                        utility.configuration.holdCmdQFilterMode == .excludeApps
                            ? "No excluded apps configured."
                            : "No apps selected yet. Add at least one app below to activate Hold ⌘Q."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    ForEach(utility.configuration.holdCmdQAppBundleIdentifiers, id: \.self) { bundleID in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(utility.displayName(forBundleID: bundleID))
                                Text(bundleID)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                utility.removeHoldCmdQApp(bundleID)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack {
                    Button("Add Application…") {
                        chooseApplication()
                    }
                    .controlSize(.small)

                    Menu("Add Running App") {
                        ForEach(runningAppChoices, id: \.bundleID) { item in
                            Button(item.name) {
                                utility.addHoldCmdQApp(item.bundleID)
                            }
                        }
                    }
                    .controlSize(.small)
                    .disabled(runningAppChoices.isEmpty)
                }
            }
            .disabled(!utility.configuration.holdCmdQEnabled)
        }
        .disabled(!utility.isEnabled)
    }

    private var runningAppChoices: [(bundleID: String, name: String)] {
        let existing = Set(utility.configuration.holdCmdQAppBundleIdentifiers.map { $0.lowercased() })
        let ownBundleID = Bundle.main.bundleIdentifier?.lowercased()
        let neverGuarded = HoldCmdQStateMachine.neverGuardedBundleIdentifiers

        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .compactMap { app -> (String, String)? in
                guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { return nil }
                let lowered = bundleID.lowercased()
                guard lowered != ownBundleID,
                      !neverGuarded.contains(lowered),
                      !existing.contains(lowered)
                else {
                    return nil
                }
                return (bundleID, app.localizedName ?? bundleID)
            }
            .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"

        if panel.runModal() == .OK,
           let url = panel.url,
           let bundleID = Bundle(url: url)?.bundleIdentifier {
            utility.addHoldCmdQApp(bundleID)
        }
    }

    // MARK: - Popover Visibility

    private var popoverVisibilitySection: some View {
        Section("Popover Visibility") {
            ForEach(QuickSystemToggleItem.allCases) { item in
                let isVisible = utility.configuration.isItemVisible(item)
                let isLastVisible = isVisible && utility.configuration.visibleItems.count <= 1

                Toggle(
                    isOn: Binding(
                        get: { utility.configuration.isItemVisible(item) },
                        set: { utility.setItemVisible(item, visible: $0) }
                    )
                ) {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.displayName)
                            Text(item.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: item.symbolName)
                    }
                }
                .disabled(isLastVisible)
            }

            HStack {
                Text("Choose which controls appear in the Quick System Toggles popover.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset Defaults") {
                    utility.resetVisibleItems()
                }
                .controlSize(.small)
                .disabled(utility.configuration.visibleItems == QuickSystemToggleItem.allCases)
            }
        }
        .disabled(!utility.isEnabled)
    }

    // MARK: - Quick Actions

    private var quickActionsSection: some View {
        Section("Quick Actions") {
            Toggle(
                "Hide Desktop Icons",
                isOn: Binding(
                    get: { utility.isDesktopIconsHidden },
                    set: { utility.setDesktopIconsHidden($0) }
                )
            )
            .disabled(utility.busyItems.contains(.hideDesktopIcons))

            Toggle(
                "Show Hidden Files in Finder",
                isOn: Binding(
                    get: { utility.isShowingHiddenFiles },
                    set: { utility.setShowingHiddenFiles($0) }
                )
            )
            .disabled(utility.busyItems.contains(.showHiddenFiles))

            Toggle(
                "Dark Mode",
                isOn: Binding(
                    get: { utility.isDarkModeEnabled },
                    set: { utility.setDarkModeEnabled($0) }
                )
            )
            .disabled(utility.busyItems.contains(.darkMode))

            HStack(spacing: 10) {
                Button {
                    utility.sleepDisplay()
                } label: {
                    Label("Sleep Display", systemImage: QuickSystemToggleItem.sleepDisplay.symbolName)
                }
                .disabled(utility.busyItems.contains(.sleepDisplay))

                Button {
                    utility.lockScreen()
                } label: {
                    Label("Lock Screen", systemImage: QuickSystemToggleItem.lockScreen.symbolName)
                }
                .disabled(utility.busyItems.contains(.lockScreen))
            }

            if let errorMessage = utility.lastErrorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var headerTint: Color {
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
