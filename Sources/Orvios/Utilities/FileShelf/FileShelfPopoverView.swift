import AppKit
import OrviosCore
import SwiftUI

public struct FileShelfPopoverView: View {
    @Bindable var utility: FileShelfUtility
    let openSettings: () -> Void

    public init(utility: FileShelfUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            toggleShelfButton

            Divider()
                .opacity(0.6)

            stagedItemsSection

            actionRow

            Divider()
                .opacity(0.6)

            footerRow
        }
        .padding(14)
        .frame(width: 296)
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
                HStack(spacing: 6) {
                    Text(utility.descriptor.name)
                        .font(.system(size: 13, weight: .semibold))
                    if let shortcut = utility.configuration.toggleShortcut {
                        Text(shortcut.displayString)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill(Color.primary.opacity(0.07))
                            )
                    }
                }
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

    private var toggleShelfButton: some View {
        Button {
            utility.performDirectAction()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: utility.isShelfVisible ? "eye.slash" : "tray.and.arrow.down")
                    .font(.system(size: 12, weight: .semibold))
                Text(utility.isShelfVisible ? "Hide Floating Shelf" : "Open Floating Shelf")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                if let shortcut = utility.configuration.toggleShortcut {
                    Text(shortcut.displayString)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .opacity(0.8)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.regular)
        .disabled(!utility.isEnabled)
    }

    // MARK: - Staged Items Summary

    private var stagedItemsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if utility.items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No files staged")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(triggerHintText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(Array(utility.items.prefix(4))) { item in
                    HStack(spacing: 8) {
                        Image(systemName: item.kind.symbolName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)

                        Text(item.displayName)
                            .font(.system(size: 11.5))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 4)

                        Button {
                            utility.quickLookItem(id: item.id)
                        } label: {
                            Image(systemName: "eye")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Quick Look")

                        Button {
                            utility.removeItem(id: item.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove from shelf")
                    }
                }

                if utility.items.count > 4 {
                    Text("+\(utility.items.count - 4) more staged")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    // MARK: - Actions

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button {
                utility.addFilesViaOpenPanel()
            } label: {
                Label("Stage Files…", systemImage: "plus")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!utility.isEnabled)

            Button {
                utility.clearAll()
            } label: {
                Label("Clear All", systemImage: "trash")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(utility.items.isEmpty)
        }
    }

    private var footerRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            if utility.hotkeyRegistrationFailed {
                Text("That shortcut is already in use by another app or macOS.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("\(utility.configuration.preferredEdge.displayName) · \(utility.configuration.sizePreset.displayName)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Button("More Settings…") {
                    openSettings()
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5, weight: .medium))
            }
        }
    }

    private var triggerHintText: String {
        var triggers: [String] = []
        if utility.configuration.revealOnShakeDuringDrag {
            triggers.append("shake pointer while dragging")
        }
        if utility.configuration.revealOnModifierDuringDrag {
            triggers.append("hold \(utility.configuration.dragRevealModifier.displayName) while dragging")
        }
        if utility.configuration.revealOnEdgeHoverDuringDrag {
            if utility.configuration.preferredEdge == .nearCursor {
                triggers.append("drag to a screen edge")
            } else {
                triggers.append("drag to the \(utility.configuration.preferredEdge.displayName.lowercased())")
            }
        }
        if triggers.isEmpty {
            return "Open the floating shelf from the menu bar or global shortcut to drop items."
        }
        return "To reveal automatically: " + triggers.joined(separator: ", or ") + "."
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return .blue
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
