import AppKit
import OrviosCore
import SwiftUI
import UniformTypeIdentifiers

public struct KeepAwakeSettingsView: View {
    @Bindable var utility: KeepAwakeUtility

    public init(utility: KeepAwakeUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            sessionSection
            smartTriggersSection
            menuBarSection
            shortcutSection
        }
        .formStyle(.grouped)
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

                Toggle("Active", isOn: $utility.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.vertical, 2)

            Text("Uses macOS IOKit power assertions with zero idle overhead when inactive.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Session & Sleep Mode

    private var sessionSection: some View {
        Section("Session") {
            Picker("Sleep Prevention", selection: $utility.configuration.sleepMode) {
                ForEach(KeepAwakeSleepMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Text(utility.configuration.sleepMode.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Default Quick-Toggle Duration", selection: $utility.configuration.defaultDuration) {
                ForEach(defaultDurationOptions, id: \.self) { preset in
                    Text(preset.displayLabel).tag(preset)
                }
            }

            Stepper(
                "Custom Preset Duration: \(utility.configuration.customDurationMinutes) min",
                value: customDurationMinutesBinding,
                in: KeepAwakeConfiguration.minCustomMinutes...KeepAwakeConfiguration.maxCustomMinutes,
                step: 5
            )
        }
    }

    private var customDurationMinutesBinding: Binding<Int> {
        Binding(
            get: { utility.configuration.customDurationMinutes },
            set: { newMinutes in
                var updated = utility.configuration
                let previousCustomPreset = updated.customDurationPreset
                updated.customDurationMinutes = newMinutes
                if updated.defaultDuration == previousCustomPreset {
                    updated.defaultDuration = updated.customDurationPreset
                }
                utility.configuration = updated
            }
        )
    }

    private var defaultDurationOptions: [KeepAwakeDurationPreset] {
        var options = KeepAwakeDurationPreset.quickPresets
        let custom = utility.configuration.customDurationPreset
        if !options.contains(custom) {
            options.append(custom)
        }
        let currentDefault = utility.configuration.defaultDuration
        if !options.contains(currentDefault) {
            options.append(currentDefault)
        }
        return options
    }

    // MARK: - Smart Triggers

    private var smartTriggersSection: some View {
        Section("Smart Triggers") {
            Toggle("Pause Automatically on Low Battery", isOn: $utility.configuration.disableOnLowBattery)

            if utility.configuration.disableOnLowBattery {
                HStack {
                    Text("Battery Threshold")
                    Spacer()
                    Text("\(utility.configuration.lowBatteryThresholdPercent)%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(utility.configuration.lowBatteryThresholdPercent) },
                        set: { utility.configuration.lowBatteryThresholdPercent = Int($0.rounded()) }
                    ),
                    in: Double(KeepAwakeConfiguration.minBatteryThreshold)...Double(KeepAwakeConfiguration.maxBatteryThreshold),
                    step: 5
                )
                Text("Releases the sleep assertion while running on battery at or below this level.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle("Keep Awake While Selected Apps Are Running", isOn: $utility.configuration.autoActivateForApps)

            if utility.configuration.autoActivateForApps {
                if utility.configuration.triggerAppBundleIdentifiers.isEmpty {
                    Text("No trigger apps configured yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(utility.configuration.triggerAppBundleIdentifiers, id: \.self) { bundleID in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(utility.displayName(forBundleID: bundleID))
                                Text(bundleID)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                utility.removeTriggerApp(bundleID)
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
                        chooseTriggerApplication()
                    }
                    .controlSize(.small)

                    Menu("Add Running App") {
                        ForEach(runningAppChoices, id: \.bundleID) { item in
                            Button(item.name) {
                                utility.addTriggerApp(item.bundleID)
                            }
                        }
                    }
                    .controlSize(.small)
                    .disabled(runningAppChoices.isEmpty)
                }
            }
        }
    }

    private var runningAppChoices: [(bundleID: String, name: String)] {
        let existing = Set(utility.configuration.triggerAppBundleIdentifiers.map { $0.lowercased() })
        let ownBundleID = Bundle.main.bundleIdentifier?.lowercased()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .compactMap { app -> (String, String)? in
                guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { return nil }
                let lowered = bundleID.lowercased()
                guard lowered != ownBundleID, !existing.contains(lowered) else { return nil }
                return (bundleID, app.localizedName ?? bundleID)
            }
            .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    private func chooseTriggerApplication() {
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
            utility.addTriggerApp(bundleID)
        }
    }

    // MARK: - Menu Bar

    private var menuBarSection: some View {
        Section("Menu Bar") {
            UtilityMenuBarPinToggle(utilityID: utility.id, utilityName: utility.descriptor.name)

            Toggle(
                "Show Timer or Active Indicator When Pinned",
                isOn: $utility.configuration.showStatusInMenuBarWhenPinned
            )
            Text("Displays the remaining countdown or ∞ next to the pinned Keep Awake icon.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Shortcut

    private var shortcutSection: some View {
        Section("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Keep Awake")
                    Text("Starts or stops Keep Awake from anywhere on macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HotkeyRecorderControl(shortcut: $utility.configuration.toggleShortcut)
            }

            if utility.hotkeyRegistrationFailed {
                Text("That shortcut is already in use by another app. Try a different combination.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var headerTint: Color {
        if utility.assertionFailed {
            return .orange
        }
        return utility.status.shouldHoldAssertion ? .green : .secondary
    }
}
