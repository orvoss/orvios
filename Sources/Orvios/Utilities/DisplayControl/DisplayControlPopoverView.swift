import OrviosCore
import SwiftUI

public struct DisplayControlPopoverView: View {
    @Bindable var utility: DisplayControlUtility
    let openSettings: () -> Void

    public init(utility: DisplayControlUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            Divider()
                .opacity(0.6)

            if utility.isEnabled {
                if utility.externalDisplays.isEmpty {
                    emptyDisplaysView
                } else {
                    VStack(spacing: 10) {
                        ForEach(utility.externalDisplays) { display in
                            displayCard(display)
                        }
                    }
                }

                if utility.configuration.interceptsAnyMediaKey && !utility.permissionManager.isTrusted {
                    mediaKeyPermissionTip
                }
            } else {
                Text("Turn on Display Control to adjust external monitor brightness and speaker volume via DDC/CI or software dimming.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
                .opacity(0.6)

            footerRow
        }
        .padding(14)
        .frame(width: 288)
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
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Toggle("", isOn: $utility.isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private var emptyDisplaysView: some View {
        HStack(spacing: 10) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text("No External Displays")
                    .font(.system(size: 12, weight: .semibold))
                Text("Connect an external monitor to control brightness and volume.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func displayCard(_ display: ExternalDisplayState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(display.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(display.controlMode.badgeLabel)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(display.supportsDDC ? Color.accentColor : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(display.supportsDDC ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.08))
                    )
            }

            // Brightness slider
            sliderRow(
                symbol: "sun.max.fill",
                value: Binding(
                    get: { display.brightness },
                    set: { utility.setBrightness($0, for: display.id, showOSD: false) }
                ),
                disabled: display.controlMode == .unavailable
            )

            // Optional contrast slider
            if utility.configuration.showContrastSlider && display.supportsDDC {
                sliderRow(
                    symbol: "circle.lefthalf.filled",
                    value: Binding(
                        get: { display.contrast },
                        set: { utility.setContrast($0, for: display.id) }
                    ),
                    disabled: false
                )
            }

            // Speaker volume slider (DDC displays with audio volume VCP support only)
            if display.supportsDDC && display.supportsAudioVolume {
                HStack(spacing: 8) {
                    Button {
                        utility.toggleMute(for: display.id, showOSD: false)
                    } label: {
                        Image(systemName: display.isMuted || display.volume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(display.isMuted ? .orange : .secondary)
                            .frame(width: 16)
                    }
                    .buttonStyle(.plain)
                    .help(display.isMuted ? "Unmute monitor speakers" : "Mute monitor speakers")

                    Slider(
                        value: Binding(
                            get: { display.isMuted ? 0 : display.volume },
                            set: { utility.setVolume($0, for: display.id, showOSD: false) }
                        ),
                        in: 0...1
                    )
                    .controlSize(.small)

                    Text("\(Int(((display.isMuted ? 0 : display.volume) * 100).rounded()))%")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .trailing)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func sliderRow(symbol: String, value: Binding<Double>, disabled: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 16)

            Slider(value: value, in: 0...1)
                .controlSize(.small)
                .disabled(disabled)

            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .trailing)
        }
    }

    private var mediaKeyPermissionTip: some View {
        HStack(spacing: 8) {
            Image(systemName: "keyboard")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
            Text("Grant Accessibility for native brightness/volume keys.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Grant") {
                utility.requestAccessibilityPermission()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.1))
        )
    }

    private var footerRow: some View {
        HStack {
            Button {
                utility.refreshDisplays()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)

            Spacer()

            Button("Settings…") {
                openSettings()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5))
        }
    }

    private var iconTint: Color {
        utility.isEnabled ? .accentColor : .secondary
    }
}
