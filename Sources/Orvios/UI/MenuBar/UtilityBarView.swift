import AppKit
import SwiftUI

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

private struct ContentSizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 0 && next.height > 0 {
            value = next
        }
    }
}

public struct UtilityBarView: View {
    @Bindable var registry: UtilityRegistry
    let preferences: AppPreferences
    let launchAtLogin: LaunchAtLoginManager
    @Bindable var updateManager: AppUpdateManager
    let onOpenSettings: (_ utilityID: String?) -> Void
    let onRequestDismiss: () -> Void
    let onQuit: () -> Void
    let onContentSizeChange: (CGSize) -> Void

    public init(
        registry: UtilityRegistry,
        preferences: AppPreferences,
        launchAtLogin: LaunchAtLoginManager,
        updateManager: AppUpdateManager,
        onOpenSettings: @escaping (_ utilityID: String?) -> Void,
        onRequestDismiss: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        onContentSizeChange: @escaping (CGSize) -> Void
    ) {
        self.registry = registry
        self.preferences = preferences
        self.launchAtLogin = launchAtLogin
        self.updateManager = updateManager
        self.onOpenSettings = onOpenSettings
        self.onRequestDismiss = onRequestDismiss
        self.onQuit = onQuit
        self.onContentSizeChange = onContentSizeChange
    }

    public var body: some View {
        // Touch `stateRevision` so changes to any registered utility immediately refresh the icon dock.
        let _ = registry.stateRevision

        VStack(spacing: 0) {
            iconDockStrip

            if updateManager.shouldShowMenuBarBanner {
                Divider()
                    .opacity(0.75)

                UpdateBarBannerView(updateManager: updateManager)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let selected = registry.selectedUtility {
                Divider()
                    .opacity(0.75)

                VStack(spacing: 0) {
                    selected.makePopoverView(openSettings: {
                        onOpenSettings(selected.id)
                    })

                    Divider()
                        .opacity(0.6)

                    UtilityPopoverPinFooter(
                        utilityID: selected.id,
                        preferences: preferences
                    )
                }
                .id(selected.id)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .fixedSize()
        .background(VisualEffectBackground(material: .popover, blendingMode: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: ContentSizePreferenceKey.self, value: proxy.size)
            }
        )
        .onPreferenceChange(ContentSizePreferenceKey.self) { newSize in
            guard newSize.width > 0, newSize.height > 0 else { return }
            onContentSizeChange(newSize)
        }
    }

    private var iconDockStrip: some View {
        HStack(spacing: 6) {
            utilityIconsContainer

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1, height: 36)
                .padding(.horizontal, 2)

            hubActionsStack
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var utilityIconsContainer: some View {
        let count = registry.entries.count
        if count <= 5 {
            HStack(spacing: 4) {
                ForEach(registry.entries) { entry in
                    tile(for: entry.utility)
                }
            }
        } else {
            let columnCount = count == 6 ? 3 : (count <= 8 ? 4 : 5)
            let columns = Array(repeating: GridItem(.fixed(68), spacing: 4), count: columnCount)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(registry.entries) { entry in
                    tile(for: entry.utility)
                }
            }
        }
    }

    private func tile(for utility: any OrviosUtility) -> some View {
        let isSelected = registry.selectedUtilityID == utility.id
        return UtilityIconTileView(
            utility: utility,
            isSelected: isSelected,
            clickBehavior: preferences.tileClickBehavior,
            isPinned: preferences.isUtilityEffectivelyPinned(utility.id),
            onPrimaryAction: { optionPressed in
                handlePrimaryTileAction(utility: utility, optionPressed: optionPressed)
            },
            onToggleEnabled: {
                toggleUtility(utility)
            },
            onInspect: {
                toggleSelection(for: utility.id)
            },
            onTogglePin: {
                preferences.toggleUtilityPinned(utility.id)
            },
            onOpenSettings: {
                onOpenSettings(utility.id)
            }
        )
    }

    private var hubActionsStack: some View {
        VStack(spacing: 4) {
            HubActionIconButton(
                symbolName: "gearshape",
                tooltip: "orvios Settings…"
            ) {
                onOpenSettings(registry.selectedUtilityID)
            }

            Menu {
                updateMenuSection

                Divider()

                Button("Settings…") {
                    onOpenSettings(nil)
                }

                Toggle(
                    "Launch at Login",
                    isOn: Binding(
                        get: { launchAtLogin.isEnabled },
                        set: { launchAtLogin.setEnabled($0) }
                    )
                )

                Divider()

                Button("Quit orvios") {
                    onQuit()
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        )

                    if updateManager.hasUpdate && !updateManager.isBusy {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .offset(x: 1, y: -1)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(updateManager.hasUpdate ? "More Actions (Update Available)" : "More Actions")
        }
    }

    @ViewBuilder
    private var updateMenuSection: some View {
        switch updateManager.status {
        case .updateAvailable:
            let shortSha = updateManager.latestRelease?.shortSha ?? "latest"
            Button("Install Update (\(shortSha))") {
                updateManager.downloadAndInstallUpdate()
            }
            Button("View Release Notes") {
                updateManager.openReleasePage()
            }

        case .downloading(let progress):
            let percent = Int((progress * 100).rounded())
            Button("Downloading Update (\(percent)%)…") {}
                .disabled(true)
            Button("Cancel Update") {
                updateManager.cancelUpdate()
            }

        case .installing:
            Button("Installing Update…") {}
                .disabled(true)

        case .checking:
            Button("Checking for Updates…") {}
                .disabled(true)

        case .idle, .upToDate, .failed:
            Button("Check for Updates…") {
                updateManager.checkForUpdates(userInitiated: true)
            }
        }
    }

    private func handlePrimaryTileAction(utility: any OrviosUtility, optionPressed: Bool) {
        if utility.prefersDirectTileAction {
            if optionPressed {
                toggleSelection(for: utility.id)
            } else {
                onRequestDismiss()
                utility.performDirectAction()
            }
            return
        }

        let shouldQuickToggle: Bool
        switch preferences.tileClickBehavior {
        case .openControls:
            shouldQuickToggle = optionPressed
        case .quickToggle:
            shouldQuickToggle = !optionPressed
        }

        if shouldQuickToggle {
            toggleUtility(utility)
        } else {
            toggleSelection(for: utility.id)
        }
    }

    private func toggleUtility(_ utility: any OrviosUtility) {
        utility.toggle()
        if utility.healthState.needsAttention {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                registry.selectedUtilityID = utility.id
            }
        } else if preferences.autoCloseAfterQuickToggle {
            onRequestDismiss()
        }
    }

    private func toggleSelection(for utilityID: String) {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            if registry.selectedUtilityID == utilityID {
                registry.selectedUtilityID = nil
            } else {
                registry.selectedUtilityID = utilityID
            }
        }
    }
}

private struct HubActionIconButton: View {
    let symbolName: String
    let tooltip: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .frame(width: 26, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHovering ? 0.11 : 0.05))
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(tooltip)
    }
}

private struct UpdateBarBannerView: View {
    @Bindable var updateManager: AppUpdateManager

    var body: some View {
        Group {
            switch updateManager.status {
            case .updateAvailable:
                availableContent
            case .checking:
                checkingContent
            case .downloading(let progress):
                downloadingContent(progress: progress)
            case .installing:
                installingContent
            case .upToDate:
                upToDateContent
            case .failed(let message):
                failedContent(message: message)
            case .idle:
                EmptyView()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minWidth: 288, maxWidth: .infinity, alignment: .leading)
    }

    private var availableContent: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("Update Available")
                        .font(.system(size: 11.5, weight: .semibold))
                    if let shortSha = updateManager.latestRelease?.shortSha {
                        Text(shortSha)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                if let title = updateManager.latestRelease?.title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 4)

            Button("Update") {
                updateManager.downloadAndInstallUpdate()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)

            dismissButton
        }
        .help(updateManager.latestRelease?.title ?? "Install the latest build of orvios")
    }

    private var checkingContent: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.75)
            Text("Checking for updates…")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func downloadingContent(progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Downloading update…")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Button("Cancel") {
                    updateManager.cancelUpdate()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            ProgressView(value: progress, total: 1.0)
                .progressViewStyle(.linear)
        }
    }

    private var installingContent: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.75)
            Text("Installing update & relaunching…")
                .font(.system(size: 11.5, weight: .medium))
            Spacer()
        }
    }

    private var upToDateContent: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 1) {
                Text("orvios is up to date")
                    .font(.system(size: 11.5, weight: .medium))
                Text(updateManager.installedBuildLabel)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            dismissButton
        }
    }

    private func failedContent(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text("Update failed")
                    .font(.system(size: 11.5, weight: .semibold))
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Button("Retry") {
                if updateManager.hasUpdate {
                    updateManager.downloadAndInstallUpdate()
                } else {
                    updateManager.checkForUpdates(userInitiated: true)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            dismissButton
        }
        .help(message)
    }

    private var dismissButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                updateManager.dismissBanner()
            }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Dismiss")
    }
}

/// Standalone translucent popover wrapper shown when a user clicks an individually pinned utility in the menu bar.
public struct PinnedUtilityPopoverView: View {
    @Bindable var registry: UtilityRegistry
    let preferences: AppPreferences
    let utilityID: String
    let onOpenSettings: (_ utilityID: String?) -> Void
    let onContentSizeChange: (CGSize) -> Void

    public init(
        registry: UtilityRegistry,
        preferences: AppPreferences,
        utilityID: String,
        onOpenSettings: @escaping (_ utilityID: String?) -> Void,
        onContentSizeChange: @escaping (CGSize) -> Void
    ) {
        self.registry = registry
        self.preferences = preferences
        self.utilityID = utilityID
        self.onOpenSettings = onOpenSettings
        self.onContentSizeChange = onContentSizeChange
    }

    public var body: some View {
        let _ = registry.stateRevision

        Group {
            if let utility = registry.utility(withID: utilityID) {
                VStack(spacing: 0) {
                    utility.makePopoverView(openSettings: {
                        onOpenSettings(utility.id)
                    })

                    Divider()
                        .opacity(0.6)

                    UtilityPopoverPinFooter(
                        utilityID: utility.id,
                        preferences: preferences
                    )
                }
                .id(utility.id)
            } else {
                EmptyView()
            }
        }
        .fixedSize()
        .background(VisualEffectBackground(material: .popover, blendingMode: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: ContentSizePreferenceKey.self, value: proxy.size)
            }
        )
        .onPreferenceChange(ContentSizePreferenceKey.self) { newSize in
            guard newSize.width > 0, newSize.height > 0 else { return }
            onContentSizeChange(newSize)
        }
    }
}
