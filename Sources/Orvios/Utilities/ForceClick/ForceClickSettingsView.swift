import AppKit
import OrviosCore
import SwiftUI

public struct ForceClickSettingsView: View {
    @Bindable var utility: ForceClickUtility
    @State private var manualBundleID: String = ""

    public init(utility: ForceClickUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            statusSection
            behaviorSection
            excludedAppsSection
            diagnosticsSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    private var statusSection: some View {
        Section {
            Toggle("Enable Force Click → Middle Click", isOn: $utility.isEnabled)

            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility Permission")
                        Text(
                            utility.permissionManager.isTrusted
                                ? "Granted — orvios can translate trackpad Force Clicks."
                                : "Required to detect Force Clicks and send middle clicks."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: utility.permissionManager.isTrusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .foregroundStyle(utility.permissionManager.isTrusted ? .green : .orange)
                }

                Spacer()

                if !utility.permissionManager.isTrusted {
                    Button("Grant Access") {
                        utility.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Text("Granted")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            if utility.permissionManager.isSystemForceClickSuppressed {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("macOS Force Click Is Disabled")
                            Text("Turn on “Force Click and haptic feedback” in Trackpad Settings.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.blue)
                    }
                    Spacer()
                    Button("Trackpad Settings") {
                        utility.permissionManager.openTrackpadSettings()
                    }
                    .controlSize(.small)
                }
            }
        } header: {
            Text("Force Click")
        }
    }

    private var behaviorSection: some View {
        Section("Behavior") {
            Picker("Trigger Timing", selection: $utility.configuration.triggerTiming) {
                ForEach(ForceClickTriggerTiming.allCases) { timing in
                    Text(timing.title).tag(timing)
                }
            }
            Text(utility.configuration.triggerTiming.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle(isOn: $utility.configuration.cancelLeftClick) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cancel Pending Left-Click")
                    Text("Swallows left-mouse-up after a Force Click so links open only in a new tab.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $utility.configuration.preserveModifierKeys) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Preserve Modifier Keys")
                    Text("Keeps Shift, Command, Option, and Control on the middle click (e.g. Shift + Force Click opens a foreground tab).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $utility.configuration.extraHapticFeedback) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Extra Haptic Feedback")
                    Text("Adds a subtle trackpad haptic tap when the middle click fires.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Drag Tolerance")
                    Spacer()
                    Text("\(Int(utility.configuration.dragTolerancePoints.rounded())) pt")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: Binding(
                        get: { utility.configuration.dragTolerancePoints },
                        set: { utility.configuration.setDragTolerance($0) }
                    ),
                    in: 2...24,
                    step: 1
                )
                Text("Allows tiny finger movement during a hard press while ignoring intentional drags.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var excludedAppsSection: some View {
        Section {
            if utility.configuration.excludedBundleIdentifiers.isEmpty {
                Text("No excluded applications. Force Click middle-click is active everywhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(utility.configuration.excludedBundleIdentifiers, id: \.self) { bundleID in
                    HStack(spacing: 10) {
                        appIcon(for: bundleID)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(displayName(for: bundleID))
                                .font(.body)
                            Text(bundleID)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            utility.removeExcludedBundle(bundleID)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove exclusion")
                    }
                }
            }

            HStack(spacing: 8) {
                Menu("Add Running App") {
                    let apps = runningRegularApps()
                    if apps.isEmpty {
                        Text("No running apps available")
                    } else {
                        ForEach(apps) { item in
                            Button(item.name) {
                                utility.addExcludedBundle(item.bundleID)
                            }
                            .disabled(utility.configuration.isBundleExcluded(item.bundleID))
                        }
                    }
                }
                .controlSize(.small)

                TextField("Or enter bundle ID (e.g. com.apple.Preview)", text: $manualBundleID)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addManualBundleID()
                    }

                Button("Add") {
                    addManualBundleID()
                }
                .disabled(manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .controlSize(.small)
            }
        } header: {
            Text("Excluded Applications")
        } footer: {
            Text("Native macOS Force Click (Look Up, Quick Look, pressure controls) stays untouched in excluded apps.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var diagnosticsSection: some View {
        Section("Diagnostics") {
            HStack {
                Text("Event Tap")
                Spacer()
                Text(utility.healthState.statusLabel)
                    .foregroundStyle(utility.healthState.isHealthyActive ? .green : .secondary)
                Button("Restart Tap") {
                    utility.restartTap()
                }
                .controlSize(.small)
            }

            HStack {
                Text("Middle Clicks This Session")
                Spacer()
                Text("\(utility.sessionMiddleClickCount)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if utility.sessionMiddleClickCount > 0 {
                    Button("Reset") {
                        utility.resetSessionCount()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func addManualBundleID() {
        let trimmed = manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        utility.addExcludedBundle(trimmed)
        manualBundleID = ""
    }

    private struct RunningAppItem: Identifiable {
        let name: String
        let bundleID: String
        var id: String { bundleID }
    }

    private func runningRegularApps() -> [RunningAppItem] {
        let ownBundleID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> RunningAppItem? in
                guard let bundleID = app.bundleIdentifier,
                      bundleID != ownBundleID,
                      seen.insert(bundleID).inserted
                else {
                    return nil
                }
                let name = app.localizedName ?? bundleID
                return RunningAppItem(name: name, bundleID: bundleID)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func displayName(for bundleID: String) -> String {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
           let bundle = Bundle(url: appURL),
           let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
               ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) {
            return name
        }
        return bundleID
    }

    @ViewBuilder
    private func appIcon(for bundleID: String) -> some View {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                .resizable()
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
        }
    }
}
