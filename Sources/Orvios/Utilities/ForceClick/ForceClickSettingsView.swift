import AppKit
import OrviosCore
import SwiftUI
import UniformTypeIdentifiers

public struct ForceClickSettingsView: View {
    @Bindable var utility: ForceClickUtility
    @State private var manualBundleID: String = ""
    @State private var appMetadataCache: [String: CachedAppMetadata] = [:]

    public init(utility: ForceClickUtility) {
        self.utility = utility
    }

    public var body: some View {
        Form {
            statusSection
            behaviorSection
            excludedAppsSection
            diagnosticsSection
        }
        .formStyle(.grouped)
        .onAppear {
            utility.refreshPermissions()
            refreshAppMetadataCache()
        }
        .onChange(of: utility.configuration.excludedBundleIdentifiers) { _, _ in
            refreshAppMetadataCache()
        }
    }

    private var statusSection: some View {
        Section {
            Toggle("Enable Force Click → Middle Click", isOn: $utility.isEnabled)

            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility Permission")
                        Text(accessibilityStatusSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let resetError = utility.permissionManager.lastResetError {
                            Text(resetError)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                } icon: {
                    Image(systemName: utility.permissionManager.isTrusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .foregroundStyle(utility.permissionManager.isTrusted ? .green : .orange)
                }

                Spacer()

                if !utility.permissionManager.isTrusted {
                    let isResetting = utility.permissionManager.isResettingPermission
                    let primaryTitle = utility.permissionManager.didUpdateSinceLastTrust
                        ? (isResetting ? "Resetting…" : "Reset & Grant")
                        : "Grant Access"

                    HStack(spacing: 6) {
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
                    }
                } else {
                    Text("Granted")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            if utility.permissionManager.isSystemForceClickSuppressed {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("macOS Force Click Is Disabled")
                            Text("Turn on “Force Click and haptic feedback” in Trackpad Settings.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.blue)
                    }
                    Spacer()
                    Button("Trackpad Settings") {
                        utility.permissionManager.openTrackpadSettings()
                    }
                    .controlSize(.small)
                }
            }
        } header: {
            Text("Force Click")
        }
    }

    private var accessibilityStatusSubtitle: String {
        if utility.permissionManager.isTrusted {
            return "Granted — orvios can translate trackpad Force Clicks."
        }
        if utility.permissionManager.didUpdateSinceLastTrust {
            return "macOS kept a stale Accessibility entry from a previous build. Click Reset & Grant (requires admin authorization) to clear it and re-enable orvios."
        }
        return "Required to detect Force Clicks and send middle clicks. If already toggled on in Settings, click Reset Entry."
    }

    private var behaviorSection: some View {
        Section("Behavior") {
            Picker("Trigger Timing", selection: $utility.configuration.triggerTiming) {
                ForEach(ForceClickTriggerTiming.allCases) { timing in
                    Text(timing.title).tag(timing)
                }
            }
            Text(utility.configuration.triggerTiming.description)
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle(isOn: $utility.configuration.cancelLeftClick) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cancel Pending Left-Click")
                    Text("Cleanly cancels the left-click after a Force Click so links open only in a new tab.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $utility.configuration.preserveModifierKeys) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Preserve Modifier Keys")
                    Text("Keeps Shift, Command, Option, and Control on the middle click (e.g. Shift + Force Click opens a foreground tab).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $utility.configuration.extraHapticFeedback) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Extra Haptic Feedback")
                    Text("Adds a subtle trackpad haptic tap when the middle click fires.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Drag Tolerance")
                    Spacer()
                    Text("\(Int(utility.configuration.dragTolerancePoints.rounded())) pt")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: Binding(
                        get: { utility.configuration.dragTolerancePoints },
                        set: { utility.configuration.setDragTolerance($0) }
                    ),
                    in: 2...24,
                    step: 1
                )
                Text("Allows tiny finger movement during a hard press while ignoring intentional drags.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Global Toggle Shortcut")
                        Text("Quickly pause or resume Force Click middle-click from any app.")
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
                    Text("This shortcut is already in use by macOS or another app. Choose a different combination.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .disabled(!utility.isEnabled)
    }

    private var excludedAppsSection: some View {
        Section {
            if utility.configuration.excludedBundleIdentifiers.isEmpty {
                Text("No excluded applications. Force Click middle-click is active everywhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(utility.configuration.excludedBundleIdentifiers, id: \.self) { bundleID in
                    let meta = appMetadataCache[bundleID]
                    HStack(spacing: 10) {
                        if let icon = meta?.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 20, height: 20)
                        } else {
                            Image(systemName: "app.dashed")
                                .font(.system(size: 16))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            Text(meta?.displayName ?? bundleID)
                                .font(.body)
                            Text(bundleID)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            utility.removeExcludedBundle(bundleID)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove exclusion")
                    }
                }
            }

            HStack(spacing: 8) {
                Button("Choose App…") {
                    chooseApplicationToExclude()
                }
                .controlSize(.small)

                Menu("Running App") {
                    let apps = runningRegularApps()
                    if apps.isEmpty {
                        Text("No running apps available")
                    } else {
                        ForEach(apps) { item in
                            Button(item.name) {
                                utility.addExcludedBundle(item.bundleID)
                            }
                            .disabled(utility.configuration.isBundleExcluded(item.bundleID))
                        }
                    }
                }
                .controlSize(.small)

                TextField("Or bundle ID (e.g. com.apple.Preview)", text: $manualBundleID)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addManualBundleID()
                    }

                Button("Add") {
                    addManualBundleID()
                }
                .disabled(manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .controlSize(.small)
            }
        } header: {
            Text("Excluded Applications")
        } footer: {
            Text("Native macOS Force Click (Look Up, Quick Look, pressure controls) stays untouched in excluded apps.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var diagnosticsSection: some View {
        Section("Diagnostics") {
            HStack {
                Text("Event Tap")
                Spacer()
                Text(utility.healthState.statusLabel)
                    .foregroundStyle(utility.healthState.isHealthyActive ? .green : .secondary)
                Button("Restart Tap") {
                    utility.restartTap()
                }
                .controlSize(.small)
            }

            HStack {
                Text("Middle Clicks This Session")
                Spacer()
                Text("\(utility.sessionMiddleClickCount)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if utility.sessionMiddleClickCount > 0 {
                    Button("Reset") {
                        utility.resetSessionCount()
                    }
                    .controlSize(.small)
                }
            }

            ForceClickTestPadSection()
        }
    }

    private func addManualBundleID() {
        let trimmed = manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        utility.addExcludedBundle(trimmed)
        manualBundleID = ""
    }

    private func chooseApplicationToExclude() {
        let panel = NSOpenPanel()
        panel.title = "Choose Application to Exclude"
        panel.prompt = "Exclude"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let bundleID = Bundle(url: url)?.bundleIdentifier, !bundleID.isEmpty {
                utility.addExcludedBundle(bundleID)
            }
        }
    }

    private func refreshAppMetadataCache() {
        let currentIDs = Set(utility.configuration.excludedBundleIdentifiers)
        appMetadataCache = appMetadataCache.filter { currentIDs.contains($0.key) }

        for bundleID in currentIDs where appMetadataCache[bundleID] == nil {
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let bundle = Bundle(url: appURL)
                let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? appURL.deletingPathExtension().lastPathComponent
                let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                appMetadataCache[bundleID] = CachedAppMetadata(displayName: name, icon: icon)
            } else {
                appMetadataCache[bundleID] = CachedAppMetadata(displayName: bundleID, icon: nil)
            }
        }
    }

    private struct CachedAppMetadata {
        let displayName: String
        let icon: NSImage?
    }

    private struct RunningAppItem: Identifiable {
        let name: String
        let bundleID: String
        var id: String { bundleID }
    }

    private func runningRegularApps() -> [RunningAppItem] {
        let ownBundleID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> RunningAppItem? in
                guard let bundleID = app.bundleIdentifier,
                      bundleID != ownBundleID,
                      seen.insert(bundleID).inserted
                else {
                    return nil
                }
                let name = app.localizedName ?? bundleID
                return RunningAppItem(name: name, bundleID: bundleID)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Interactive Force Click Test Pad

private struct ForceClickTestPadSection: View {
    @State private var lastResult: String = "Force Click here to verify middle click"
    @State private var middleClickDetectedCount: Int = 0
    @State private var isHighlighted: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHighlighted ? Color.green.opacity(0.16) : Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isHighlighted ? Color.green.opacity(0.6) : Color.primary.opacity(0.12),
                            lineWidth: 1
                        )
                )

            HStack(spacing: 8) {
                Image(systemName: middleClickDetectedCount > 0 ? "checkmark.circle.fill" : "hand.tap")
                    .foregroundStyle(middleClickDetectedCount > 0 ? .green : .secondary)
                Text(lastResult)
                    .font(.caption)
                    .foregroundStyle(middleClickDetectedCount > 0 ? .primary : .secondary)
                Spacer()
                if middleClickDetectedCount > 0 {
                    Text("\(middleClickDetectedCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            }
            .padding(.horizontal, 12)

            MiddleClickCatcherView(
                onMiddleClick: { modifiers in
                    middleClickDetectedCount += 1
                    let modPrefix = modifiers.isEmpty ? "" : "\(modifiers) + "
                    lastResult = "\(modPrefix)Middle click received!"
                    withAnimation(.easeOut(duration: 0.12)) {
                        isHighlighted = true
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        withAnimation(.easeOut(duration: 0.25)) {
                            isHighlighted = false
                        }
                    }
                },
                onLeftClick: {
                    if middleClickDetectedCount == 0 {
                        lastResult = "Normal left click — press deeper for Stage 2 Force Click"
                    }
                }
            )
        }
        .frame(height: 36)
    }
}

private struct MiddleClickCatcherView: NSViewRepresentable {
    let onMiddleClick: (String) -> Void
    let onLeftClick: () -> Void

    func makeNSView(context: Context) -> CatcherNSView {
        let view = CatcherNSView()
        view.onMiddleClick = onMiddleClick
        view.onLeftClick = onLeftClick
        return view
    }

    func updateNSView(_ nsView: CatcherNSView, context: Context) {
        nsView.onMiddleClick = onMiddleClick
        nsView.onLeftClick = onLeftClick
    }

    final class CatcherNSView: NSView {
        var onMiddleClick: ((String) -> Void)?
        var onLeftClick: (() -> Void)?

        override func otherMouseDown(with event: NSEvent) {
            if event.buttonNumber == 2 {
                let mods = GlobalHotkey.Modifiers(nsEventFlags: event.modifierFlags)
                var symbols = ""
                if mods.contains(.control) { symbols += "⌃" }
                if mods.contains(.option)  { symbols += "⌥" }
                if mods.contains(.shift)   { symbols += "⇧" }
                if mods.contains(.command) { symbols += "⌘" }
                onMiddleClick?(symbols)
            } else {
                super.otherMouseDown(with: event)
            }
        }

        override func mouseUp(with event: NSEvent) {
            onLeftClick?()
        }
    }
}

// MARK: - Global Hotkey Recorder

private struct HotkeyRecorderControl: View {
    @Binding var shortcut: GlobalHotkey?
    @State private var isRecording: Bool = false
    @State private var keyMonitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(buttonLabel)
                    .font(.system(size: 11.5, weight: .medium, design: shortcut != nil && !isRecording ? .monospaced : .default))
                    .foregroundStyle(isRecording ? Color.accentColor : .primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isRecording ? Color.accentColor : Color.primary.opacity(0.14),
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(.plain)

            if shortcut != nil && !isRecording {
                Button {
                    shortcut = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear shortcut")
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private var buttonLabel: String {
        if isRecording {
            return "Press shortcut…"
        }
        if let shortcut {
            return shortcut.displayString
        }
        return "Record Shortcut"
    }

    private func startRecording() {
        stopRecording()
        isRecording = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                // Escape cancels recording without changing the shortcut.
                if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                    stopRecording()
                    return
                }

                let modifiers = GlobalHotkey.Modifiers(nsEventFlags: event.modifierFlags)
                let candidate = GlobalHotkey(keyCode: UInt32(event.keyCode), modifiers: modifiers)
                if candidate.isValidGlobalShortcut {
                    shortcut = candidate
                    stopRecording()
                    return
                }

                NSSound.beep()
            }
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
