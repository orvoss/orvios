import OrviosCore
import SwiftUI

public struct BatteryLimitPopoverView: View {
    @Bindable var utility: BatteryLimitUtility
    let openSettings: () -> Void

    public init(utility: BatteryLimitUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            statusBanner

            if utility.snapshot.hasBattery {
                Divider()
                    .opacity(0.6)

                limitControls

                Divider()
                    .opacity(0.6)

                footerRow
            }
        }
        .padding(14)
        .frame(width: 288)
        .onAppear {
            utility.refreshPermissions()
        }
    }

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
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if utility.snapshot.hasBattery {
                Toggle("", isOn: $utility.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        if !utility.snapshot.hasBattery {
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 12))
                Text("No internal battery detected on this Mac.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
        } else if utility.isFirmwareBlocked {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text("Controlled by macOS")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(utility.lastErrorMessage ?? "This Mac's firmware blocks direct SMC charge-limit writes.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Battery Settings") {
                    utility.openBatterySettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.11))
            )
        } else if utility.isEnabled && (!utility.isHelperInstalled || utility.helperNeedsUpdate) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text(utility.helperNeedsUpdate ? "Update Battery Helper" : "One-Time Setup Required")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text("Install the small root-owned battery helper so orvios can enforce your \(utility.configuration.limitPercent)% limit without asking for your password again.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button(utility.isBusyWithHelper ? "Installing…" : (utility.helperNeedsUpdate ? "Update Helper" : "Set Up Battery Control")) {
                        utility.installHelper()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(utility.isBusyWithHelper)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.11))
            )
        } else if let error = utility.lastErrorMessage, utility.isEnabled {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.slash.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text("Charge limit paused")
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Button("Retry") {
                        utility.retryApply()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                Text(error)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.11))
            )
        } else if utility.isEnabled {
            HStack(spacing: 6) {
                Circle()
                    .fill(utility.isTopUpActive ? Color.blue : Color.green)
                    .frame(width: 7, height: 7)
                Text(activeBadgeText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(utility.snapshot.levelPercent)%")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.06))
                    )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((utility.isTopUpActive ? Color.blue : Color.green).opacity(0.09))
            )
        } else {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text("Charge limit is off")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(utility.snapshot.levelPercent)%")
                    .font(.system(size: 11, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
        }
    }

    private var activeBadgeText: String {
        switch utility.phase {
        case .holdingAtLimit:
            return "Holding charge on AC power"
        case .topUpOverride:
            return "Topping up to 100%"
        case .chargingToLimit:
            return utility.snapshot.isCharging ? "Charging to limit" : "Plugged in"
        case .onBattery:
            return "Running on battery"
        case .disabled, .unavailable:
            return "Charge limit active"
        }
    }

    private var limitControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Maximum Charge")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(utility.configuration.limitPercent)%")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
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
            .controlSize(.small)

            HStack(spacing: 6) {
                ForEach(BatteryLimitConfiguration.presetLimits, id: \.self) { preset in
                    let isCurrent = utility.configuration.limitPercent == preset
                    Button {
                        utility.setLimitPercent(preset)
                    } label: {
                        Text("\(preset)%")
                            .font(.system(size: 11, weight: isCurrent ? .semibold : .medium, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isCurrent ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                            )
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if canShowTopUpButton {
                Button {
                    utility.toggleTopUp()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: utility.isTopUpActive ? "stop.circle.fill" : "bolt.fill")
                            .font(.system(size: 11))
                        Text(utility.isTopUpActive ? "Cancel Top Up (Return to \(utility.configuration.limitPercent)%)" : "Top Up to 100% Once")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .disabled(!areLimitControlsEnabled)
        .opacity(areLimitControlsEnabled ? 1.0 : 0.55)
    }

    private var areLimitControlsEnabled: Bool {
        utility.isEnabled && utility.isHelperInstalled && !utility.isFirmwareBlocked
    }

    private var canShowTopUpButton: Bool {
        guard areLimitControlsEnabled && utility.snapshot.isPluggedIn else {
            return false
        }
        return utility.isTopUpActive || utility.canStartTopUp
    }

    private var footerRow: some View {
        HStack {
            Text(utility.enforcesHardwareTarget ? "Firmware-enforced limit" : "Resumes at \(utility.configuration.resumeThresholdPercent)%")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Spacer()

            Button("Settings…") {
                openSettings()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5, weight: .medium))
        }
    }

    private var iconTint: Color {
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
