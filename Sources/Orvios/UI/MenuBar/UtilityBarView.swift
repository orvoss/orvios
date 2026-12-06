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
    let onOpenSettings: (_ utilityID: String?) -> Void
    let onRequestDismiss: () -> Void
    let onQuit: () -> Void
    let onContentSizeChange: (CGSize) -> Void

    public init(
        registry: UtilityRegistry,
        preferences: AppPreferences,
        launchAtLogin: LaunchAtLoginManager,
        onOpenSettings: @escaping (_ utilityID: String?) -> Void,
        onRequestDismiss: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        onContentSizeChange: @escaping (CGSize) -> Void
    ) {
        self.registry = registry
        self.preferences = preferences
        self.launchAtLogin = launchAtLogin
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

            if let selected = registry.selectedUtility {
                Divider()
                    .opacity(0.75)

                selected.makePopoverView(openSettings: {
                    onOpenSettings(selected.id)
                })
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
        if registry.entries.count <= 5 {
            HStack(spacing: 4) {
                ForEach(registry.entries) { entry in
                    tile(for: entry.utility)
                }
            }
        } else {
            let columns = Array(repeating: GridItem(.fixed(68), spacing: 4), count: 5)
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
            onPrimaryAction: { optionPressed in
                handlePrimaryTileAction(utility: utility, optionPressed: optionPressed)
            },
            onToggleEnabled: {
                toggleUtility(utility)
            },
            onInspect: {
                toggleSelection(for: utility.id)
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
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More Actions")
        }
    }

    private func handlePrimaryTileAction(utility: any OrviosUtility, optionPressed: Bool) {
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
