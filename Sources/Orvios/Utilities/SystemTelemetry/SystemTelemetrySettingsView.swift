import OrviosCore
import SwiftUI

public struct SystemTelemetrySettingsView: View {
    @Bindable var utility: SystemTelemetryUtility

    public init(utility: SystemTelemetryUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            samplingSection
            menuBarSection
            displaySection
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

                Toggle("Enabled", isOn: $utility.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.vertical, 2)

            Text("Samples live battery wattage, thermal health, CPU load, memory pressure, and network throughput with zero background polling when hidden and unpinned.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Sampling

    private var samplingSection: some View {
        Section("Sampling") {
            Picker("Refresh Interval", selection: $utility.configuration.refreshIntervalSeconds) {
                ForEach(SystemTelemetryConfiguration.supportedRefreshIntervals, id: \.self) { interval in
                    Text("\(Int(interval)) seconds")
                        .tag(interval)
                }
            }

            Text("Polling automatically pauses whenever the popover is closed and the utility is not pinned to the menu bar, as well as while your Mac sleeps.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Menu Bar

    private var menuBarSection: some View {
        Section("Menu Bar") {
            UtilityMenuBarPinToggle(utilityID: utility.id, utilityName: utility.descriptor.name)

            Picker("Pinned Metric", selection: $utility.configuration.menuBarMetric) {
                ForEach(MenuBarTelemetryMetric.allCases) { metric in
                    Text(metric.displayName)
                        .tag(metric)
                }
            }

            HStack {
                Text("Current Readout")
                Spacer()
                Text(utility.menuBarTitle ?? "Icon only")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Display

    private var displaySection: some View {
        Section("Display & History") {
            Picker("Temperature Unit", selection: $utility.configuration.temperatureUnit) {
                ForEach(TelemetryTemperatureUnit.allCases) { unit in
                    Text(unit.displayName)
                        .tag(unit)
                }
            }

            Toggle("Show Sparkline Charts", isOn: $utility.configuration.showSparklines)

            HStack {
                Text("History Window")
                Spacer()
                Text(historyWindowSummary)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Slider(
                value: historyCapacityBinding,
                in: Double(SystemTelemetryConfiguration.minHistoryCapacity)...Double(SystemTelemetryConfiguration.maxHistoryCapacity),
                step: 10
            )

            HStack {
                Button("Refresh Now") {
                    utility.refreshNow()
                }
                .controlSize(.small)
                .disabled(!utility.isEnabled)

                Button("Clear History") {
                    utility.clearHistory()
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: - Helpers

    private var headerTint: Color {
        utility.isEnabled ? .accentColor : .secondary
    }

    private var historyCapacityBinding: Binding<Double> {
        Binding(
            get: { Double(utility.configuration.historyCapacity) },
            set: { utility.configuration.historyCapacity = Int($0.rounded()) }
        )
    }

    private var historyWindowSummary: String {
        let samples = utility.configuration.historyCapacity
        let totalSeconds = Int((Double(samples) * utility.configuration.refreshIntervalSeconds).rounded())
        if totalSeconds >= 60 {
            let mins = totalSeconds / 60
            let secs = totalSeconds % 60
            return secs > 0 ? "\(samples) samples (~\(mins)m \(secs)s)" : "\(samples) samples (~\(mins)m)"
        }
        return "\(samples) samples (~\(totalSeconds)s)"
    }
}
