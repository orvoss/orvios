import OrviosCore
import SwiftUI

public struct WindowSwitcherPopoverView: View {
    @Bindable var utility: WindowSwitcherUtility
    let openSettings: () -> Void

    public init(utility: WindowSwitcherUtility, openSettings: @escaping () -> Void) {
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
                openSwitcherButton

                Divider()
                    .opacity(0.6)

                controlsSection
            } else {
                Text("Turn on Window Switcher to cycle between individual windows with \(utility.configuration.triggerShortcut.displayString) and quick keyboard actions.")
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
                        ? "macOS kept a stale Accessibility entry from a previous build. Reset and grant access to enable Window Switcher."
                        : "Grant access to switch and manage windows."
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
                Text("Window Switcher event tap is paused.")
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

    private var openSwitcherButton: some View {
        Button {
            utility.openSwitcherNow()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 12, weight: .semibold))
                Text("Open Switcher")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(utility.configuration.triggerShortcut.displayString)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!utility.permissionManager.isTrusted)
        .opacity(utility.permissionManager.isTrusted ? 1 : 0.5)
    }

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Window Scope")
                    .font(.system(size: 11.5))
                Spacer()
                Picker("", selection: $utility.configuration.filterScope) {
                    ForEach(WindowFilterScope.allCases) { scope in
                        Text(scope.displayName).tag(scope)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 140)
            }

            Toggle(isOn: $utility.configuration.showWindowThumbnails) {
                Text("Show Live Thumbnails")
                    .font(.system(size: 11.5))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            if utility.configuration.showWindowThumbnails && !utility.hasScreenRecordingPermission {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.dashed.badge.record")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)

                    Text("Screen Recording needed for previews.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    Button("Grant") {
                        utility.requestScreenRecordingPermission()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.orange.opacity(0.1))
                )
            }
        }
    }

    private var footerRow: some View {
        HStack {
            Text(utility.configuration.triggerShortcut.displayString)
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
