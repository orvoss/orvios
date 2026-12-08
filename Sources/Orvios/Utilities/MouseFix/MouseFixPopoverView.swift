import OrviosCore
import SwiftUI

public struct MouseFixPopoverView: View {
    @Bindable var utility: MouseFixUtility
    let openSettings: () -> Void

    public init(utility: MouseFixUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            statusBanner

            Divider()
                .opacity(0.6)

            quickControls

            Divider()
                .opacity(0.6)

            footerRow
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
                Text(utility.popoverSubtitle)
                    .font(.system(size: 11))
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

    @ViewBuilder
    private var statusBanner: some View {
        switch utility.healthState {
        case .needsPermission:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text("Accessibility Permission Required")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(
                    utility.permissionManager.didUpdateSinceLastTrust
                        ? "macOS kept a stale Accessibility entry from a previous build. Click below (requires admin authorization) to clear it and re-enable orvios."
                        : "Allow orvios in Accessibility settings so it can smooth mouse scrolling and remap mouse buttons. If it already looks enabled, use Reset Entry."
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                if let resetError = utility.permissionManager.lastResetError {
                    Text(resetError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    let isResetting = utility.permissionManager.isResettingPermission
                    let primaryTitle = utility.permissionManager.didUpdateSinceLastTrust
                        ? (isResetting ? "Resetting…" : "Reset & Grant")
                        : "Grant Access"

                    Button(primaryTitle) {
                        utility.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isResetting)

                    if !utility.permissionManager.didUpdateSinceLastTrust {
                        Button(isResetting ? "Resetting…" : "Reset Entry") {
                            utility.resetAndRequestAccessibilityPermission()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isResetting)
                    }

                    Button("Check") {
                        utility.refreshPermissions()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isResetting)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.11))
            )

        case .error:
            HStack(spacing: 8) {
                Image(systemName: "bolt.slash.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12))
                Text("Event tap is paused.")
                    .font(.system(size: 11.5))
                Spacer()
                Button("Restart") {
                    utility.restartTap()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.11))
            )

        case .active:
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 7, height: 7)
                Text(activeDeviceLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                if utility.sessionActionCount > 0 {
                    let count = utility.sessionActionCount
                    Text("\(count) \(count == 1 ? "gesture" : "gestures")")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(0.06))
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.green.opacity(0.09))
            )

        case .disabled:
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text("Mouse Fix is off")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
        }
    }

    private var activeDeviceLabel: String {
        if let firstMouse = utility.connectedMice.first {
            if utility.connectedMice.count == 1 {
                return firstMouse.name
            }
            return "\(firstMouse.name) +\(utility.connectedMice.count - 1)"
        }
        return "Listening for mouse input"
    }

    private var quickControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Smooth Scrolling")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Picker("Smooth Scrolling", selection: $utility.configuration.smoothnessPreset) {
                    ForEach(ScrollSmoothnessPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Scroll Speed")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.2g×", utility.configuration.scrollSpeedMultiplier))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { utility.configuration.scrollSpeedMultiplier },
                        set: { utility.configuration.scrollSpeedMultiplier = MouseFixConfiguration.clampScrollSpeed($0) }
                    ),
                    in: MouseFixConfiguration.minScrollSpeed...MouseFixConfiguration.maxScrollSpeed,
                    step: 0.05
                )
                .controlSize(.small)
            }

            Toggle(isOn: $utility.configuration.reverseScrollDirection) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Reverse Mouse Scroll")
                        .font(.system(size: 12))
                    Text("Flips mouse wheel while keeping trackpad natural")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)

            Toggle(isOn: $utility.configuration.buttonRemappingEnabled) {
                Text("Button Remapping & Drag Gestures")
                    .font(.system(size: 12))
            }
            .toggleStyle(.checkbox)

            Toggle(
                isOn: Binding(
                    get: { utility.configuration.pointerMode == .custom && utility.configuration.disablePointerAcceleration },
                    set: { utility.setLinearPointerQuickToggle($0) }
                )
            ) {
                Text("Disable Pointer Acceleration")
                    .font(.system(size: 12))
            }
            .toggleStyle(.checkbox)
        }
        .disabled(!utility.isEnabled)
        .opacity(utility.isEnabled ? 1.0 : 0.55)
    }

    private var footerRow: some View {
        HStack {
            let excludedCount = utility.configuration.excludedBundleIdentifiers.count
            Text(excludedCount == 0 ? "Active in all apps" : "\(excludedCount) excluded \(excludedCount == 1 ? "app" : "apps")")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Spacer()

            Button("More Settings…") {
                openSettings()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5, weight: .medium))
        }
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return .accentColor
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
