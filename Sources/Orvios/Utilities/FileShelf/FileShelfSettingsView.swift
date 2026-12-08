import OrviosCore
import SwiftUI

public struct FileShelfSettingsView: View {
    @Bindable var utility: FileShelfUtility

    public init(utility: FileShelfUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            headerSection
            UtilityMenuBarPinSection(utilityID: utility.id, utilityName: utility.descriptor.name)
            shortcutSection
            triggersSection
            placementSection
            lifecycleSection
        }
        .formStyle(.grouped)
    }

    // MARK: - Sections

    private var headerSection: some View {
        Section {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(headerTint.opacity(0.16))
                        .frame(width: 38, height: 38)
                    Image(systemName: utility.descriptor.symbolName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(headerTint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(utility.descriptor.name)
                        .font(.headline)
                    Text(utility.statusLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("Enabled", isOn: $utility.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.vertical, 2)
        }
    }

    private var shortcutSection: some View {
        Section("Global Shortcut") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Toggle File Shelf")
                    Text("Shows or hides the floating shelf from any Space or full-screen app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HotkeyRecorderControl(
                    shortcut: Binding(
                        get: { utility.configuration.toggleShortcut },
                        set: { utility.setToggleShortcut($0) }
                    )
                )
            }

            if utility.hotkeyRegistrationFailed {
                Text("That shortcut could not be registered because another app or macOS already uses it.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var triggersSection: some View {
        Section("Auto-Reveal During Drag") {
            Toggle("Shake Pointer to Reveal", isOn: $utility.configuration.revealOnShakeDuringDrag)
            Text("Quickly wiggle the pointer back and forth while dragging to pop open a floating shelf right beside your cursor.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Hold Modifier Key During Drag", isOn: $utility.configuration.revealOnModifierDuringDrag)
            if utility.configuration.revealOnModifierDuringDrag {
                Picker("Reveal Modifier", selection: $utility.configuration.dragRevealModifier) {
                    ForEach(ShelfDragModifier.allCases) { modifier in
                        Text(modifier.displayName).tag(modifier)
                    }
                }
            }

            Toggle("Screen-Edge Hover", isOn: $utility.configuration.revealOnEdgeHoverDuringDrag)
            Text("Optionally reveal the shelf when dragging files all the way to a screen edge.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if utility.configuration.revealOnEdgeHoverDuringDrag {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Edge Trigger Zone")
                        Spacer()
                        Text("\(Int(utility.configuration.edgeHoverThresholdPoints.rounded())) pt")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: $utility.configuration.edgeHoverThresholdPoints,
                        in: FileShelfConfiguration.minEdgeHoverThresholdPoints...FileShelfConfiguration.maxEdgeHoverThresholdPoints,
                        step: 2
                    )
                }
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var placementSection: some View {
        Section("Placement & Appearance") {
            Picker("Shelf Position", selection: $utility.configuration.preferredEdge) {
                ForEach(ShelfEdge.allCases) { edge in
                    Text(edge.displayName).tag(edge)
                }
            }

            Picker("Shelf Size", selection: $utility.configuration.sizePreset) {
                ForEach(ShelfSizePreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            Picker("Multi-Display Placement", selection: $utility.configuration.displayFollowMode) {
                ForEach(ShelfDisplayFollowMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Toggle("Click Tile Toggles Shelf Directly", isOn: $utility.configuration.openShelfOnTileClick)
            Text("Clicking the File Shelf tile or pinned menu bar icon toggles the floating shelf immediately. Right-click or Option-click still opens controls.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!utility.isEnabled)
    }

    private var lifecycleSection: some View {
        Section("Staging & Lifecycle") {
            Toggle("Group Multi-File Drops into Stack", isOn: $utility.configuration.groupMultiFileDrops)
            Text("When dropping two or more items at once, keep them grouped together so you can drag them out as a batch.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Remove Items After Dragging Out", isOn: $utility.configuration.removeAfterDragOut)

            Toggle("Auto-Hide Shelf When Empty", isOn: $utility.configuration.autoHideWhenEmpty)

            Picker("Auto-Expire Staged Items", selection: $utility.configuration.autoExpireMinutes) {
                ForEach(FileShelfConfiguration.supportedAutoExpireMinutes, id: \.self) { minutes in
                    Text(FileShelfConfiguration.expireDisplayLabel(for: minutes)).tag(minutes)
                }
            }

            Toggle("Persist Staged Items Across Restarts", isOn: $utility.configuration.persistAcrossRestarts)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Currently Staged")
                    Text("\(utility.stagedItemCount) \(utility.stagedItemCount == 1 ? "item" : "items"). Local files are referenced in place and are never deleted when cleared.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Clear Shelf") {
                    utility.clearAll()
                }
                .controlSize(.small)
                .disabled(utility.items.isEmpty)
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var headerTint: Color {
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
