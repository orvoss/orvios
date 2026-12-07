import OrviosCore
import SwiftUI

public struct QuickSystemTogglesPopoverView: View {
    @Bindable var utility: QuickSystemTogglesUtility
    let openSettings: () -> Void

    public init(utility: QuickSystemTogglesUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            statusBanner

            if let errorMessage = utility.lastErrorMessage {
                errorBanner(errorMessage)
            }

            Divider()
                .opacity(0.6)

            if !visibleToggleItems.isEmpty {
                togglesSection
            }

            if !visibleActionItems.isEmpty {
                actionsSection
            }

            Divider()
                .opacity(0.6)

            footerRow
        }
        .padding(14)
        .frame(width: 288)
        .onAppear {
            utility.refreshSystemStates()
            utility.refreshPermissions()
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

            Spacer()

            Toggle("", isOn: $utility.isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    // MARK: - Permission / Tap Status Banner

    @ViewBuilder
    private var statusBanner: some View {
        switch utility.healthState {
        case .needsPermission:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text("Accessibility Needed for Hold ⌘Q")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(
                    utility.permissionManager.didUpdateSinceLastTrust
                        ? "macOS kept a stale Accessibility entry from a previous build. Reset and grant access to enable Hold ⌘Q."
                        : "Allow orvios in Accessibility settings so it can intercept ⌘Q before apps quit."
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
                Text("Hold ⌘Q event tap is paused.")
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

        case .active, .disabled:
            EmptyView()
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 12))
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.10))
        )
    }

    // MARK: - Toggles

    private var visibleToggleItems: [QuickSystemToggleItem] {
        utility.configuration.visibleItems.filter { !$0.isAction }
    }

    private var visibleActionItems: [QuickSystemToggleItem] {
        utility.configuration.visibleItems.filter { $0.isAction }
    }

    private var togglesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(visibleToggleItems) { item in
                toggleRow(for: item)
            }
        }
        .disabled(!utility.isEnabled)
        .opacity(utility.isEnabled ? 1.0 : 0.55)
    }

    private func toggleRow(for item: QuickSystemToggleItem) -> some View {
        let isOn = isItemActive(item)
        let isBusy = utility.busyItems.contains(item)

        return HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isOn ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                    .frame(width: 24, height: 24)
                Image(systemName: item.symbolName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isOn ? Color.accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayName)
                    .font(.system(size: 12, weight: .medium))
                if let detail = detailLabel(for: item) {
                    Text(detail)
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
            }

            Toggle("", isOn: toggleBinding(for: item))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(isBusy)
        }
        .padding(.vertical, 2)
    }

    private func isItemActive(_ item: QuickSystemToggleItem) -> Bool {
        switch item {
        case .holdCmdQ:
            return utility.configuration.holdCmdQEnabled
        case .hideDesktopIcons:
            return utility.isDesktopIconsHidden
        case .showHiddenFiles:
            return utility.isShowingHiddenFiles
        case .darkMode:
            return utility.isDarkModeEnabled
        case .sleepDisplay, .lockScreen:
            return false
        }
    }

    private func detailLabel(for item: QuickSystemToggleItem) -> String? {
        switch item {
        case .holdCmdQ:
            if utility.configuration.holdCmdQEnabled {
                return "Hold \(utility.formattedHoldDuration) to quit"
            }
            return "Prevents accidental quits"
        case .hideDesktopIcons:
            return utility.isDesktopIconsHidden ? "Desktop icons hidden" : "Desktop icons visible"
        case .showHiddenFiles:
            return utility.isShowingHiddenFiles ? "Hidden files shown" : "Hidden files hidden"
        case .darkMode:
            return utility.isDarkModeEnabled ? "Dark appearance" : "Light appearance"
        case .sleepDisplay, .lockScreen:
            return nil
        }
    }

    private func toggleBinding(for item: QuickSystemToggleItem) -> Binding<Bool> {
        switch item {
        case .holdCmdQ:
            return Binding(
                get: { utility.configuration.holdCmdQEnabled },
                set: { utility.setHoldCmdQEnabled($0) }
            )
        case .hideDesktopIcons:
            return Binding(
                get: { utility.isDesktopIconsHidden },
                set: { utility.setDesktopIconsHidden($0) }
            )
        case .showHiddenFiles:
            return Binding(
                get: { utility.isShowingHiddenFiles },
                set: { utility.setShowingHiddenFiles($0) }
            )
        case .darkMode:
            return Binding(
                get: { utility.isDarkModeEnabled },
                set: { utility.setDarkModeEnabled($0) }
            )
        case .sleepDisplay, .lockScreen:
            return .constant(false)
        }
    }

    // MARK: - Instant Actions

    private var actionsSection: some View {
        HStack(spacing: 8) {
            ForEach(visibleActionItems) { item in
                Button {
                    performAction(for: item)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.symbolName)
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(item.displayName)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(utility.busyItems.contains(item))
            }
        }
        .disabled(!utility.isEnabled)
        .opacity(utility.isEnabled ? 1.0 : 0.55)
    }

    private func performAction(for item: QuickSystemToggleItem) {
        switch item {
        case .sleepDisplay:
            utility.sleepDisplay()
        case .lockScreen:
            utility.lockScreen()
        case .holdCmdQ, .hideDesktopIcons, .showHiddenFiles, .darkMode:
            break
        }
    }

    // MARK: - Footer

    private var footerRow: some View {
        HStack {
            if utility.configuration.holdCmdQEnabled {
                Text("Hold ⌘Q · \(utility.formattedHoldDuration)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
            } else {
                let count = utility.configuration.visibleItems.count
                Text("\(count) control\(count == 1 ? "" : "s")")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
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
