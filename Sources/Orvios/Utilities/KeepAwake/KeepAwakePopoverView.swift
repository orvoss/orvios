import OrviosCore
import SwiftUI

public struct KeepAwakePopoverView: View {
    @Bindable var utility: KeepAwakeUtility
    let openSettings: () -> Void

    public init(utility: KeepAwakeUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            Divider()
                .opacity(0.6)

            if utility.assertionFailed {
                assertionErrorBanner
            }

            if utility.status.isSessionActive {
                activeSessionCard
            }

            presetsSection

            sleepModeSection

            Divider()
                .opacity(0.6)

            footerRow
        }
        .padding(14)
        .frame(width: 288)
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(iconTint.opacity(0.16))
                    .frame(width: 30, height: 30)
                Image(systemName: utility.menuBarSymbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(iconTint)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(utility.descriptor.name)
                    .font(.system(size: 13, weight: .semibold))
                headerStatusText
            }

            Spacer()

            Toggle("", isOn: $utility.isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private var headerStatusText: some View {
        if case .activeTimed(let expiresAt, _) = utility.status, !utility.assertionFailed {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let liveRemaining = max(0, expiresAt.timeIntervalSince(context.date))
                Text("\(KeepAwakeStateMachine.formatCountdown(seconds: liveRemaining)) remaining")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else {
            Text(utility.statusLine)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    // MARK: - Active Session

    private var assertionErrorBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text("Sleep Assertion Failed")
                    .font(.system(size: 11.5, weight: .semibold))
                Text("macOS declined the power assertion. Try stopping and restarting Keep Awake.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }

    @ViewBuilder
    private var activeSessionCard: some View {
        switch utility.status {
        case .activeTimed(let expiresAt, _):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let liveRemaining = max(0, expiresAt.timeIntervalSince(context.date))
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(KeepAwakeStateMachine.formatCountdown(seconds: liveRemaining))
                            .font(.system(size: 28, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Spacer()
                        Button("Stop") {
                            utility.stopSession()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    HStack(spacing: 6) {
                        Button("+15m") {
                            utility.extendSession(byMinutes: 15)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button("+1h") {
                            utility.extendSession(byMinutes: 60)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Spacer()

                        Text(utility.configuration.sleepMode.displayName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.09))
                )
            }

        case .activeIndefinite(let trigger):
            HStack(spacing: 8) {
                Image(systemName: trigger == .manual ? "infinity" : "app.badge.checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.green)

                VStack(alignment: .leading, spacing: 1) {
                    Text(trigger == .manual ? "Keeping Mac Awake" : "Auto-Awake Active")
                        .font(.system(size: 12, weight: .semibold))
                    Text(utility.statusLine)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button("Stop") {
                    utility.stopSession()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.green.opacity(0.1))
            )

        case .pausedLowBattery(let percent, let threshold, _):
            HStack(spacing: 8) {
                Image(systemName: "battery.25percent")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Paused on Low Battery")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Battery is at \(percent)% (threshold \(threshold)%). Plug in to resume.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button("Stop") {
                    utility.stopSession()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.orange.opacity(0.12))
            )

        case .inactive:
            EmptyView()
        }
    }

    // MARK: - Quick Presets

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Start Session")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(presetButtons, id: \.self) { preset in
                    Button {
                        utility.startSession(preset: preset)
                    } label: {
                        Text(preset.shortLabel)
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isPresetActive(preset) ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(
                                        isPresetActive(preset) ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var presetButtons: [KeepAwakeDurationPreset] {
        var list = KeepAwakeDurationPreset.quickPresets
        let custom = utility.configuration.customDurationPreset
        if !list.contains(custom) {
            list.append(custom)
        }
        return list
    }

    private func isPresetActive(_ preset: KeepAwakeDurationPreset) -> Bool {
        if case .activeIndefinite(.manual) = utility.status, preset == .indefinite {
            return true
        }
        return false
    }

    // MARK: - Sleep Mode

    private var sleepModeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sleep Mode")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            Picker("Sleep Mode", selection: $utility.configuration.sleepMode) {
                ForEach(KeepAwakeSleepMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
    }

    // MARK: - Footer

    private var footerRow: some View {
        HStack {
            if let shortcut = utility.configuration.toggleShortcut {
                Text(shortcut.displayString)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
            }

            Spacer()

            Button("Settings…") {
                openSettings()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5))
        }
    }

    private var iconTint: Color {
        if utility.assertionFailed {
            return .orange
        }
        switch utility.status {
        case .activeIndefinite, .activeTimed:
            return .green
        case .pausedLowBattery:
            return .orange
        case .inactive:
            return .secondary
        }
    }
}
