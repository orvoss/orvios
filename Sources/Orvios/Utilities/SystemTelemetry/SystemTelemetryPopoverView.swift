import OrviosCore
import SwiftUI

public struct SystemTelemetryPopoverView: View {
    @Bindable var utility: SystemTelemetryUtility
    let openSettings: () -> Void

    public init(utility: SystemTelemetryUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerRow

            Divider()
                .opacity(0.6)

            if !utility.isEnabled {
                disabledBanner
            } else if let snapshot = utility.latestSnapshot {
                if snapshot.battery.hasBattery {
                    batteryPowerSection(snapshot.battery)
                }

                metricsStack(snapshot)
            } else {
                waitingBanner
            }

            Divider()
                .opacity(0.6)

            footerRow
        }
        .padding(14)
        .frame(width: 316)
        .onAppear {
            utility.setPopoverVisible(true)
        }
        .onDisappear {
            utility.setPopoverVisible(false)
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(iconTint.opacity(0.16))
                    .frame(width: 30, height: 30)
                Image(systemName: utility.descriptor.symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(iconTint)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(utility.descriptor.name)
                    .font(.system(size: 13, weight: .semibold))
                Text(utility.statusLine)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if utility.isEnabled {
                Button {
                    utility.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help("Refresh telemetry now")
            }

            Toggle("", isOn: $utility.isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    // MARK: - Battery & Power Section

    private func batteryPowerSection(_ battery: BatteryTelemetry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: battery.isCharging ? "bolt.fill" : (battery.isPluggedIn ? "powerplug.fill" : "bolt.fill"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(wattageTint(for: battery))

                Text(battery.wattage.map { TelemetryCalculator.formatWattage($0) } ?? "--")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(wattageTint(for: battery))

                Text(powerStateLabel(for: battery))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let charge = battery.chargePercent {
                    Text("\(charge)%")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(wattageTint(for: battery).opacity(0.14))
                        )
                        .foregroundStyle(wattageTint(for: battery))
                }
            }

            if utility.configuration.showSparklines {
                TelemetrySparklineView(
                    values: utility.powerHistory.elements,
                    tint: wattageTint(for: battery),
                    fixedRange: nil
                )
                .frame(height: 28)
            }

            let columns = [
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6)
            ]

            LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                detailCell(
                    label: "Adapter",
                    value: battery.adapterWatts.map { "\($0)W" } ?? (battery.isPluggedIn ? "AC" : "Battery")
                )
                detailCell(
                    label: "Temp",
                    value: battery.temperatureCelsius.map {
                        TelemetryCalculator.formatTemperature(
                            celsius: $0,
                            unit: utility.configuration.temperatureUnit
                        )
                    } ?? "--"
                )
                detailCell(
                    label: "Cycles",
                    value: battery.cycleCount.map(String.init) ?? "--"
                )
                detailCell(
                    label: "Health",
                    value: battery.healthPercent.map { TelemetryCalculator.formatPercent($0) } ?? "--"
                )
            }

            if let timeText = batteryTimeSummary(for: battery) {
                HStack(spacing: 4) {
                    Text("Estimate")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(timeText)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .padding(.top, 1)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func detailCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - System Metrics (CPU, Memory, Network)

    private func metricsStack(_ snapshot: SystemTelemetrySnapshot) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                cpuCard(snapshot.cpu)
                memoryCard(snapshot.memory)
            }

            networkCard(snapshot.network)
        }
    }

    private func cpuCard(_ cpu: CPUTelemetry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "cpu")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.blue)
                Text("CPU")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(TelemetryCalculator.formatPercent(cpu.totalPercent))
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
            }

            if utility.configuration.showSparklines {
                TelemetrySparklineView(
                    values: utility.cpuHistory.elements,
                    tint: .blue,
                    fixedRange: 0...100
                )
                .frame(height: 24)
            }

            HStack {
                Text("Usr \(TelemetryCalculator.formatPercent(cpu.userPercent))")
                Spacer()
                Text("Sys \(TelemetryCalculator.formatPercent(cpu.systemPercent))")
            }
            .font(.system(size: 9.5))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func memoryCard(_ memory: MemoryTelemetry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "memorychip")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pressureTint(memory.pressureLevel))
                Text("Memory")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(TelemetryCalculator.formatPercent(memory.usagePercent))
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
            }

            if utility.configuration.showSparklines {
                TelemetrySparklineView(
                    values: utility.memoryHistory.elements,
                    tint: pressureTint(memory.pressureLevel),
                    fixedRange: 0...100
                )
                .frame(height: 24)
            }

            HStack(spacing: 4) {
                Text("\(TelemetryCalculator.formatBytes(memory.usedBytes)) / \(TelemetryCalculator.formatBytes(memory.totalBytes))")
                    .font(.system(size: 9.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 2)
                Text(memory.pressureLevel.displayName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(pressureTint(memory.pressureLevel))
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func networkCard(_ network: NetworkTelemetry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "network")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.teal)
                    Text("Network")
                        .font(.system(size: 11, weight: .semibold))
                }

                Spacer()

                HStack(spacing: 10) {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.teal)
                        Text(TelemetryCalculator.formatRate(bytesPerSecond: network.downloadBytesPerSecond))
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }

                    HStack(spacing: 2) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.indigo)
                        Text(TelemetryCalculator.formatRate(bytesPerSecond: network.uploadBytesPerSecond))
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }
                }
            }

            if utility.configuration.showSparklines {
                TelemetrySparklineView(
                    values: utility.networkDownloadHistory.elements,
                    tint: .teal,
                    fixedRange: nil
                )
                .frame(height: 22)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    // MARK: - Banners & Footer

    private var disabledBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Telemetry Paused")
                    .font(.system(size: 12, weight: .semibold))
                Text("Turn on to sample live battery wattage, CPU, memory, and network.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var waitingBanner: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Collecting initial telemetry sample…")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var footerRow: some View {
        HStack {
            Text(footerSamplingStatus)
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Spacer()

            Button("Settings…") {
                openSettings()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5))
        }
    }

    // MARK: - Helpers

    private var iconTint: Color {
        utility.isEnabled ? .accentColor : .secondary
    }

    private var footerSamplingStatus: String {
        guard utility.isEnabled else { return "Sampling off" }
        let seconds = Int(utility.configuration.refreshIntervalSeconds.rounded())
        return utility.isPollingActive ? "Updating every \(seconds)s" : "Paused when hidden"
    }

    private func wattageTint(for battery: BatteryTelemetry) -> Color {
        guard let watts = battery.wattage else { return .secondary }
        if watts > 0.05 {
            return .green
        }
        if watts < -0.05 {
            return .orange
        }
        return .secondary
    }

    private func powerStateLabel(for battery: BatteryTelemetry) -> String {
        if battery.isCharging {
            return "Charging"
        }
        if battery.isPluggedIn {
            return "On AC"
        }
        return "Discharging"
    }

    private func batteryTimeSummary(for battery: BatteryTelemetry) -> String? {
        if let formatted = TelemetryCalculator.formatTimeRemaining(minutes: battery.timeRemainingMinutes) {
            return battery.isCharging ? "\(formatted) to full" : "\(formatted) remaining"
        }
        if battery.isPluggedIn && !battery.isCharging {
            return "Power adapter (holding charge)"
        }
        return nil
    }

    private func pressureTint(_ level: MemoryPressureLevel) -> Color {
        switch level {
        case .normal:
            return .green
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }
}

// MARK: - Sparkline View

private struct TelemetrySparklineView: View {
    let values: [Double]
    let tint: Color
    let fixedRange: ClosedRange<Double>?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height

            if width > 0 && height > 0 {
                let points = normalizedPoints(width: width, height: height)
                ZStack {
                    if points.count >= 2 {
                        fillPath(points: points, height: height)
                            .fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.24), tint.opacity(0.02)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                        strokePath(points: points)
                            .stroke(
                                tint,
                                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                            )
                    } else {
                        Path { path in
                            let y = height * 0.72
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: width, y: y))
                        }
                        .stroke(tint.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
            }
        }
    }

    private func normalizedPoints(width: CGFloat, height: CGFloat) -> [CGPoint] {
        guard values.count >= 2 else { return [] }

        let minVal: Double
        let maxVal: Double
        if let fixedRange {
            minVal = fixedRange.lowerBound
            maxVal = fixedRange.upperBound
        } else {
            let finite = values.filter(\.isFinite)
            let rawMin = finite.min() ?? 0.0
            let rawMax = finite.max() ?? 1.0
            if abs(rawMax - rawMin) < 0.001 {
                minVal = rawMin - 1.0
                maxVal = rawMax + 1.0
            } else {
                let pad = (rawMax - rawMin) * 0.12
                minVal = rawMin - pad
                maxVal = rawMax + pad
            }
        }

        let span = max(0.0001, maxVal - minVal)
        let insetY: CGFloat = 2.0
        let drawableHeight = max(1.0, height - insetY * 2.0)
        let stepX = width / CGFloat(values.count - 1)

        return values.enumerated().map { index, raw in
            let safe = raw.isFinite ? raw : minVal
            let normalized = min(max((safe - minVal) / span, 0.0), 1.0)
            let x = CGFloat(index) * stepX
            let y = insetY + drawableHeight * (1.0 - CGFloat(normalized))
            return CGPoint(x: x, y: y)
        }
    }

    private func strokePath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        return path
    }

    private func fillPath(points: [CGPoint], height: CGFloat) -> Path {
        var path = strokePath(points: points)
        guard let first = points.first, let last = points.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: height))
        path.addLine(to: CGPoint(x: first.x, y: height))
        path.closeSubpath()
        return path
    }
}
