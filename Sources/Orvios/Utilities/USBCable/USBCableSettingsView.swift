import OrviosCore
import SwiftUI

public struct USBCableSettingsView: View {
    @Bindable var utility: USBCableUtility

    public init(utility: USBCableUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            displaySection
            diagnosticsSection
            hardwareSection
        }
        .formStyle(.grouped)
        .onAppear {
            if utility.isEnabled {
                utility.refreshNow()
            }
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
                        .monospacedDigit()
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

    private var displaySection: some View {
        Section("Menu Bar & Popover") {
            Picker("Menu Bar Readout", selection: $utility.configuration.menuBarStyle) {
                ForEach(USBCableMenuBarStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }
            Text("Displayed next to the icon when USB-C Cables is pinned directly to the macOS menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Live Refresh Interval", selection: $utility.configuration.refreshIntervalSeconds) {
                ForEach(USBCableConfiguration.supportedRefreshIntervals, id: \.self) { interval in
                    Text("Every \(Int(interval)) second\(interval == 1 ? "" : "s")").tag(interval)
                }
            }
            Text("Live polling runs only while the popover is open or a live readout is pinned to the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Hide Empty Ports", isOn: $utility.configuration.hideEmptyPorts)

            Toggle("Show Live Power Sparkline", isOn: $utility.configuration.showPowerSparkline)

            Toggle("Always Show Technical Details (Engineer Mode)", isOn: $utility.configuration.showTechnicalDetails)
            Text("Shows raw USB-PD VDO words, vendor/product hex IDs, cable latency, plug counts, and controller firmware.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    private var diagnosticsSection: some View {
        Section("Diagnostics & Fault Alerts") {
            Toggle("Alert on Mid-Session Port Faults", isOn: $utility.configuration.notifyOnFaults)
            Text("Flags overcurrent events or liquid detection warnings while a cable is plugged in.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("Copy Diagnostics Report") {
                    utility.copyDiagnosticsReport()
                }
                .controlSize(.small)
                .disabled(utility.latestSnapshot == nil)

                if let feedback = utility.lastCopyFeedback {
                    Text(feedback)
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                Spacer()

                Button("Refresh Now") {
                    utility.refreshNow()
                }
                .controlSize(.small)
                .disabled(!utility.isEnabled || utility.isRefreshing)
            }
        }
    }

    private var hardwareSection: some View {
        Section("Hardware Status") {
            LabeledContent("Architecture") {
                Text(utility.latestSnapshot?.isAppleSilicon == false ? "Intel (Limited)" : "Apple Silicon")
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Detected Ports") {
                let total = utility.latestSnapshot?.ports.count ?? 0
                let active = utility.latestSnapshot?.connectedPorts.count ?? 0
                Text("\(active) connected / \(total) total")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Live SMC Power Metering") {
                let smc = utility.latestSnapshot?.systemPower.smcAvailable ?? false
                Text(smc ? "Available" : "Battery Telemetry Fallback")
                    .foregroundStyle(smc ? Color.green : Color.secondary)
            }
        }
    }

    private var headerTint: Color {
        switch utility.healthState {
        case .disabled:
            return .secondary
        case .needsPermission:
            return .orange
        case .error:
            return .red
        case .active:
            return (utility.latestSnapshot?.primaryLivePowerWatts ?? 0) >= 0.5 ? .green : .accentColor
        }
    }
}
