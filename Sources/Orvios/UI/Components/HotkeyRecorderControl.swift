import AppKit
import OrviosCore
import SwiftUI

/// Interactive keyboard shortcut recorder supporting both global toggle hotkeys
/// (requiring Command/Option/Control) and mouse-action shortcuts (allowing any modifier or function key).
public struct HotkeyRecorderControl: View {
    public enum Mode {
        case globalShortcut
        case actionShortcut
    }

    @Binding var shortcut: GlobalHotkey?
    let mode: Mode
    let placeholder: String
    let allowClear: Bool

    @State private var isRecording: Bool = false
    @State private var keyMonitor: Any?

    public init(
        shortcut: Binding<GlobalHotkey?>,
        mode: Mode = .globalShortcut,
        placeholder: String = "Record Shortcut",
        allowClear: Bool = true
    ) {
        self._shortcut = shortcut
        self.mode = mode
        self.placeholder = placeholder
        self.allowClear = allowClear
    }

    public var body: some View {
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

            if allowClear && shortcut != nil && !isRecording {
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
        return placeholder
    }

    private func startRecording() {
        stopRecording()
        isRecording = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                // Escape without modifiers cancels recording without changing the shortcut.
                if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                    stopRecording()
                    return
                }

                let modifiers = GlobalHotkey.Modifiers(nsEventFlags: event.modifierFlags)
                let candidate = GlobalHotkey(keyCode: UInt32(event.keyCode), modifiers: modifiers)
                let isValid: Bool
                switch mode {
                case .globalShortcut:
                    isValid = candidate.isValidGlobalShortcut
                case .actionShortcut:
                    isValid = candidate.isValidActionShortcut
                }

                if isValid {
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
