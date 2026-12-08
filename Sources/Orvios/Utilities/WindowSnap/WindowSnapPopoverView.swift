import OrviosCore
import SwiftUI

public struct WindowSnapPopoverView: View {
    @Bindable var utility: WindowSnapUtility
    let openSettings: () -> Void

    public init(utility: WindowSnapUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            Divider()
                .opacity(0.6)

            statusBanner

            if utility.isEnabled {
                quickSnapGrid

                Divider()
                    .opacity(0.6)

                quickToggles
            } else {
                Text("Turn on Window Snap for keyboard shortcuts, edge-drag snapping, and modifier move/resize.")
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
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                    Text("Accessibility Needed")
                        .font(.system(size: 11.5, weight: .semibold))
                }

                Text(
                    utility.permissionManager.didUpdateSinceLastTrust
                        ? "macOS kept a stale Accessibility entry from a previous build. Reset and grant access to enable Window Snap."
                        : "Grant access so orvios can position and resize windows."
                )
                .font(.system(size: 10.5))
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
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.12))
            )

        case .error:
            HStack(spacing: 8) {
                Image(systemName: "bolt.slash.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                Text("Pointer snap event tap is paused.")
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
                    .fill(Color.orange.opacity(0.12))
            )

        case .active, .disabled:
            EmptyView()
        }
    }

    private var quickSnapGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Snap Active Window")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            actionRow([.leftHalf, .rightHalf, .topHalf, .bottomHalf])
            actionRow([.maximize, .almostMaximize, .center, .restore])
            actionRow([.topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter])
            actionRow([.firstThird, .centerThird, .lastThird, .nextDisplay])
        }
        .disabled(!utility.permissionManager.isTrusted)
    }

    private func actionRow(_ actions: [WindowSnapAction]) -> some View {
        HStack(spacing: 6) {
            ForEach(actions) { action in
                Button {
                    utility.performSnap(action)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: action.symbolName)
                            .font(.system(size: 12, weight: .medium))
                        Text(action.shortLabel)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
                .help(shortcutTooltip(for: action))
            }
        }
    }

    private var quickToggles: some View {
        VStack(spacing: 6) {
            Toggle(isOn: $utility.configuration.dragToEdgeEnabled) {
                Text("Drag to Screen Edge")
                    .font(.system(size: 11.5))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            Toggle(isOn: $utility.configuration.modifierMoveEnabled) {
                Text("Hold \(utility.configuration.dragModifierPreset.compactSymbol) to Move Windows")
                    .font(.system(size: 11.5))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            Toggle(isOn: $utility.configuration.modifierResizeEnabled) {
                Text("Hold \(utility.configuration.dragModifierPreset.compactSymbol) to Resize Windows")
                    .font(.system(size: 11.5))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
    }

    private var footerRow: some View {
        HStack {
            Text("\(utility.configuration.dragModifierPreset.compactSymbol) drag")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )

            Spacer()

            Button("Settings…") {
                openSettings()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5))
        }
    }

    private func shortcutTooltip(for action: WindowSnapAction) -> String {
        if let shortcut = utility.configuration.shortcuts[action] {
            return "\(action.displayName) (\(shortcut.displayString))"
        }
        return action.displayName
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return .accentColor
        case .disabled:
            return .secondary
        case .needsPermission, .error:
            return .orange
        }
    }
}
