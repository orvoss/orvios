import AppKit
import OrviosCore
import SwiftUI

public struct BatteryLimitSettingsView: View {
    @Bindable var utility: BatteryLimitUtility

    public init(utility: BatteryLimitUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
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
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if utility.snapshot.hasBattery {
                        Toggle("Enabled", isOn: $utility.isEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
                .padding(.vertical, 2)
            }

            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)

            if !utility.snapshot.hasBattery {
                Section("Hardware") {
                    Text("This Mac does not have an internal battery. Charge Limit is available on MacBook laptops.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Charge Limit") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Maximum Charge Level")
                            Spacer()
                            Text("\(utility.configuration.limitPercent)%")
                                .font(.system(.body, design: .rounded))
                                .fontWeight(.semibold)
                                .monospacedDigit()
                        }

                        Slider(
                            value: Binding(
                                get: { Double(utility.configuration.limitPercent) },
                                set: { utility.setLimitPercent(Int($0.rounded())) }
                            ),
                            in: Double(BatteryLimitConfiguration.minLimitPercent)...Double(BatteryLimitConfiguration.maxLimitPercent),
                            step: 1
                        )

                        HStack(spacing: 8) {
                            ForEach(BatteryLimitConfiguration.presetLimits, id: \.self) { preset in
                                Button("\(preset)%") {
                                    utility.setLimitPercent(preset)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(utility.configuration.limitPercent == preset ? .accentColor : nil)
                            }
                            Spacer()
                            Button("Default (80%)") {
                                utility.setLimitPercent(BatteryLimitConfiguration.defaultLimitPercent)
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                            .disabled(utility.configuration.limitPercent == BatteryLimitConfiguration.defaultLimitPercent)
                        }

                        Text("When plugged in, orvios pauses charging at \(utility.configuration.limitPercent)% while keeping your Mac running on AC wall power.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Picker(
                        "Resume Charging Hysteresis",
                        selection: Binding(
                            get: { utility.configuration.resumeDeltaPercent },
                            set: { utility.setResumeDeltaPercent($0) }
                        )
                    ) {
                        Text("1% below limit").tag(1)
                        Text("2% below limit (Recommended)").tag(2)
                        Text("3% below limit").tag(3)
                        Text("5% below limit").tag(5)
                    }
                    Text("Charging resumes only if the battery drops to \(utility.configuration.resumeThresholdPercent)% or lower, preventing micro-charging cycles.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(
                        "Restore Normal Charging When orvios Quits",
                        isOn: $utility.configuration.restoreChargingOnQuit
                    )
                    Text("Safely re-enables full charging on quit so your Mac is never left unable to charge.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Global Shortcut") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Toggle Charge Limit")
                            Text("Enable or pause charge limiting from anywhere on macOS.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        BatteryHotkeyRecorderControl(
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

                Section("Hardware Control Helper") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("SMC Helper Status")
                            Text(helperStatusSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if utility.isHelperInstalled && !utility.helperNeedsUpdate {
                            Button("Reinstall") {
                                utility.installHelper()
                            }
                            .controlSize(.small)
                            .disabled(utility.isBusyWithHelper)

                            Button("Remove", role: .destructive) {
                                utility.uninstallHelper()
                            }
                            .controlSize(.small)
                            .disabled(utility.isBusyWithHelper)
                        } else {
                            Button(utility.isBusyWithHelper ? "Installing…" : (utility.helperNeedsUpdate ? "Update Helper" : "Install Helper")) {
                                utility.installHelper()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(utility.isBusyWithHelper)
                        }
                    }

                    if let backend = utility.backendDisplayName {
                        HStack {
                            Text("Charge Control Backend")
                            Spacer()
                            Text(backend)
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let error = utility.lastErrorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        Text("macOS Native Battery Settings")
                        Spacer()
                        Button("Open Battery Settings…") {
                            utility.openBatterySettings()
                        }
                        .controlSize(.small)
                    }

                    Text("Installs a root-owned helper at /usr/local/libexec/orvios-smc with a restricted sudoers rule limited solely to pausing and resuming battery charging.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
        }
    }

    private var helperStatusSummary: String {
        if utility.isFirmwareBlocked {
            return "Blocked by macOS firmware"
        }
        if utility.isHelperInstalled {
            if utility.helperNeedsUpdate {
                return "Installed (update required)"
            }
            return "Installed at /usr/local/libexec/orvios-smc"
        }
        return "Not installed — required for SMC charge control"
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .active:
            return utility.isTopUpActive ? .blue : .green
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}

private struct BatteryHotkeyRecorderControl: View {
    @Binding var shortcut: GlobalHotkey?
    @State private var isRecording: Bool = false
    @State private var keyMonitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(buttonLabel)
                    .font(.system(size: 11.5, weight: .medium, design: shortcut != nil && !isRecording ? .monospaced : .default))
                    .foregroundStyle(isRecording ? Color.accentColor : .primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isRecording ? Color.accentColor : Color.primary.opacity(0.14),
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(.plain)

            if shortcut != nil && !isRecording {
                Button {
                    shortcut = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear shortcut")
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private var buttonLabel: String {
        if isRecording {
            return "Press shortcut…"
        }
        if let shortcut {
            return shortcut.displayString
        }
        return "Record Shortcut"
    }

    private func startRecording() {
        stopRecording()
        isRecording = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                    stopRecording()
                    return
                }

                let modifiers = GlobalHotkey.Modifiers(nsEventFlags: event.modifierFlags)
                let candidate = GlobalHotkey(keyCode: UInt32(event.keyCode), modifiers: modifiers)
                if candidate.isValidGlobalShortcut {
                    shortcut = candidate
                    stopRecording()
                    return
                }

                NSSound.beep()
            }
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}
