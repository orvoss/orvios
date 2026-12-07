import Foundation

/// Outcome of evaluating whether default audio input should be overridden.
public enum AudioInputOverrideDecision: Equatable, Sendable {
    case noChange
    case switchTo(device: AudioDeviceInfo, reason: String)
}

/// Pure, deterministic audio routing and safety guard policy engine.
public enum AudioControlPolicy {
    /// Decides whether the current default input device should be switched back to a preferred
    /// or non-Bluetooth microphone to avoid Bluetooth SCO mono output degradation.
    public static func evaluateInputOverride(
        currentInput: AudioDeviceInfo?,
        availableInputs: [AudioDeviceInfo],
        config: AudioControlConfiguration
    ) -> AudioInputOverrideDecision {
        guard config.isEnabled else {
            return .noChange
        }

        let validInputs = availableInputs.filter(\.hasInput)
        guard !validInputs.isEmpty else {
            return .noChange
        }

        // Case 1: Bluetooth mic hijack prevention.
        if config.preventBluetoothMicHijack,
           let current = currentInput,
           current.transportType.isBluetooth {
            guard let replacement = bestNonBluetoothInput(in: validInputs, preferredUID: config.preferredInputDeviceUID),
                  replacement.uid != current.uid
            else {
                return .noChange
            }
            return .switchTo(
                device: replacement,
                reason: "Kept \(replacement.name) when \(current.name) connected"
            )
        }

        // Case 2: Optional strict preferred input enforcement.
        if config.enforcePreferredInputWhenAvailable,
           let preferredUID = config.preferredInputDeviceUID,
           let preferred = validInputs.first(where: { $0.uid == preferredUID }),
           currentInput?.uid != preferred.uid {
            return .switchTo(
                device: preferred,
                reason: "Locked input to \(preferred.name)"
            )
        }

        return .noChange
    }

    /// Picks the highest-priority non-Bluetooth input device:
    /// 1. User-selected preferred input UID (if present and non-Bluetooth)
    /// 2. Built-in microphone
    /// 3. External wired hardware mic (USB / Thunderbolt / PCI)
    /// 4. Any other non-Bluetooth input (including virtual/aggregate as last resort)
    public static func bestNonBluetoothInput(
        in availableInputs: [AudioDeviceInfo],
        preferredUID: String?
    ) -> AudioDeviceInfo? {
        let nonBluetooth = availableInputs.filter { $0.hasInput && !$0.transportType.isBluetooth }
        guard !nonBluetooth.isEmpty else { return nil }

        if let preferredUID,
           let exact = nonBluetooth.first(where: { $0.uid == preferredUID }) {
            return exact
        }

        if let builtIn = nonBluetooth.first(where: { $0.isBuiltInMic || $0.transportType == .builtIn }) {
            return builtIn
        }

        if let hardware = nonBluetooth.first(where: { !$0.transportType.isVirtualOrAggregate }) {
            return hardware
        }

        return nonBluetooth.first
    }

    /// Returns `true` when audio output transitioned from headphones or a Bluetooth headset
    /// back to built-in Mac speakers and the user enabled the headphone-unplug mute guard.
    public static func shouldAutoMuteOutputOnChange(
        previousOutput: AudioDeviceInfo?,
        newOutput: AudioDeviceInfo?,
        config: AudioControlConfiguration
    ) -> Bool {
        guard config.isEnabled, config.muteOutputOnHeadphonesUnplug else {
            return false
        }
        guard let previousOutput, let newOutput, previousOutput.uid != newOutput.uid else {
            return false
        }
        let wasPersonalHeadphones = previousOutput.isHeadphoneOutput || previousOutput.transportType.isBluetooth
        return wasPersonalHeadphones && newOutput.isBuiltInSpeaker
    }

    /// Sorts audio devices consistently: built-in first, then USB/hardware, Bluetooth, HDMI, virtual,
    /// ordered alphabetically within each transport tier.
    public static func sortedDevices(_ devices: [AudioDeviceInfo]) -> [AudioDeviceInfo] {
        devices.sorted { lhs, rhs in
            if lhs.transportType.sortRank != rhs.transportType.sortRank {
                return lhs.transportType.sortRank < rhs.transportType.sortRank
            }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.uid < rhs.uid
        }
    }
}
