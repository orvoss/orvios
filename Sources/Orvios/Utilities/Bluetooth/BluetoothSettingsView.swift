import OrviosCore
import SwiftUI

public struct BluetoothSettingsView: View {
    @Bindable var utility: BluetoothUtility

    public init(utility: BluetoothUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            behaviorSection
            shortcutSection
            systemSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshStatus(allowAuthorizationPrompt: false)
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
                    BluetoothRuneView(
                        isOff: !utility.isEnabled || !utility.snapshot.isPoweredOn,
                        isConnected: utility.snapshot.connectedCount > 0
                    )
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
                ForEach(BluetoothMenuBarStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }
            Text("Shows icon only, connected device count, or live battery readout when Bluetooth is pinned to the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Low Battery Warning", selection: $utility.configuration.lowBatteryWarningThreshold) {
                ForEach(BluetoothConfiguration.supportedLowBatteryThresholds, id: \.self) { threshold in
                    Text("\(threshold)%").tag(threshold)
                }
            }

            Toggle("Show Disconnected Paired Devices", isOn: $utility.configuration.showDisconnectedDevices)

            Toggle("Click Tile Toggles Bluetooth Power Directly", isOn: $utility.configuration.openDirectActionTogglesPower)
            Text("Clicking the Bluetooth tile or pinned icon toggles Bluetooth power immediately. Right-click or Option-click still opens the device list.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let pinnedAddress = utility.configuration.pinnedDeviceAddress {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pinned Battery Device")
                        let name = utility.snapshot.devices.first(where: { $0.address == pinnedAddress })?.name
                            ?? pinnedAddress.uppercased()
                        Text(name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Use Automatic") {
                        utility.configuration.pinnedDeviceAddress = nil
                    }
                    .controlSize(.small)
                }
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var shortcutSection: some View {
        Section("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle Bluetooth Power")
                    Text("Turns Bluetooth on or off from any app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HotkeyRecorderControl(
                    shortcut: Binding(
                        get: { utility.configuration.togglePowerShortcut },
                        set: { utility.setTogglePowerShortcut($0) }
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

    private var systemSection: some View {
        Section("System & Privacy") {
            LabeledContent("Bluetooth Permission") {
                Text(utility.snapshot.authorization.displayLabel)
                    .foregroundStyle(utility.snapshot.authorization.needsUserPermissionSettings ? Color.orange : Color.secondary)
            }

            if let address = utility.snapshot.controllerAddress {
                LabeledContent("Controller Address") {
                    Text(address.uppercased())
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button("Bluetooth Settings…") {
                    utility.openBluetoothSettings()
                }
                .controlSize(.small)

                Button("Privacy Settings…") {
                    utility.openBluetoothPrivacySettings()
                }
                .controlSize(.small)

                Spacer()

                Button("Refresh Now") {
                    utility.refreshStatus(allowAuthorizationPrompt: true)
                }
                .controlSize(.small)
                .disabled(!utility.isEnabled || utility.isPowerBusy)
            }
        }
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .disabled:
            return .secondary
        case .needsPermission, .error:
            return .orange
        case .active:
            return utility.snapshot.isPoweredOn ? .blue : .secondary
        }
    }
}
