import AppKit
import OrviosCore
import SwiftUI

@MainActor
public struct QuickNotePopoverView: View {
    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    @Bindable var utility: QuickNoteUtility
    let openSettings: () -> Void

    public init(utility: QuickNoteUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            openButton

            Divider()
                .opacity(0.6)

            notePreview

            actionRow

            Divider()
                .opacity(0.6)

            footerRow
        }
        .padding(14)
        .frame(width: 288)
        .onAppear {
            utility.refreshNoteSnapshot()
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

    private var openButton: some View {
        Button {
            utility.openNote()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 12, weight: .semibold))
                Text(utility.isNoteOpen ? "Focus Quick Note" : "Open Quick Note")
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

    // MARK: - Preview

    private var notePreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            if utility.noteStats.isEmpty {
                Text("Your note is empty.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                Text(utility.noteStats.preview)
                    .font(.system(size: 11.5))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("\(utility.noteStats.wordCountLabel) · \(utility.noteStats.characterCountLabel)")
                Text(savedLabel)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var savedLabel: String {
        guard let lastSavedAt = utility.lastSavedAt else {
            return "Not saved yet"
        }
        return "Saved \(Self.relativeDateFormatter.localizedString(for: lastSavedAt, relativeTo: Date()))"
    }

    // MARK: - Actions

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button {
                utility.copyNote()
            } label: {
                Label("Copy note", systemImage: "doc.on.doc")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(utility.noteStats.isEmpty)

            Button {
                utility.revealFileInFinder()
            } label: {
                Label("Reveal file", systemImage: "folder")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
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
            if let error = utility.lastSaveError {
                Text("Couldn't save the note: \(error)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text(utility.noteFileDisplayPath)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Button("More Settings…") {
                    openSettings()
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5, weight: .medium))
            }
        }
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return .yellow
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}
