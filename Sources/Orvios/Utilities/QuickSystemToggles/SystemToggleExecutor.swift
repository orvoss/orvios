import AppKit
import CoreFoundation
import Darwin
import Foundation
import IOKit

/// Executes and reads on-demand Finder and macOS system switches with zero idle overhead.
public enum SystemToggleExecutor {
    private static let finderSuiteName = "com.apple.finder"
    private static let createDesktopKey = "CreateDesktop"
    private static let showAllFilesKey = "AppleShowAllFiles"
    private static let interfaceStyleKey = "AppleInterfaceStyle"

    private typealias SACLockScreenImmediateFunc = @convention(c) () -> Void

    // MARK: - Finder: Desktop Icons

    /// Returns `true` when Finder desktop icons are currently hidden (`CreateDesktop == false`).
    /// When `CreateDesktop` is unset, macOS displays desktop icons by default.
    public static func isDesktopIconsHidden() -> Bool {
        CFPreferencesAppSynchronize(finderSuiteName as CFString)
        guard let suite = UserDefaults(suiteName: finderSuiteName) else {
            return false
        }
        guard suite.object(forKey: createDesktopKey) != nil else {
            return false
        }
        return !suite.bool(forKey: createDesktopKey)
    }

    /// Shows or hides desktop icons by updating `com.apple.finder CreateDesktop` and restarting Finder.
    @discardableResult
    public static func setDesktopIconsHidden(_ hidden: Bool) async -> Bool {
        let createDesktopValue = hidden ? "false" : "true"
        return await Task.detached(priority: .userInitiated) {
            let wrote = runProcess(
                executablePath: "/usr/bin/defaults",
                arguments: ["write", finderSuiteName, createDesktopKey, "-bool", createDesktopValue]
            )
            guard wrote else { return false }
            _ = runProcess(executablePath: "/usr/bin/killall", arguments: ["Finder"])
            CFPreferencesAppSynchronize(finderSuiteName as CFString)
            return true
        }.value
    }

    // MARK: - Finder: Hidden Files

    /// Returns `true` when Finder is configured to display hidden files (`AppleShowAllFiles == true`).
    public static func isShowingHiddenFiles() -> Bool {
        CFPreferencesAppSynchronize(finderSuiteName as CFString)
        guard let suite = UserDefaults(suiteName: finderSuiteName) else {
            return false
        }
        return suite.bool(forKey: showAllFilesKey)
    }

    /// Shows or hides dotfiles in Finder by updating `com.apple.finder AppleShowAllFiles` and restarting Finder.
    @discardableResult
    public static func setShowingHiddenFiles(_ show: Bool) async -> Bool {
        let boolString = show ? "true" : "false"
        return await Task.detached(priority: .userInitiated) {
            let wrote = runProcess(
                executablePath: "/usr/bin/defaults",
                arguments: ["write", finderSuiteName, showAllFilesKey, "-bool", boolString]
            )
            guard wrote else { return false }
            _ = runProcess(executablePath: "/usr/bin/killall", arguments: ["Finder"])
            CFPreferencesAppSynchronize(finderSuiteName as CFString)
            return true
        }.value
    }

    // MARK: - Appearance: Dark Mode

    /// Returns `true` when macOS Dark Mode is currently active.
    public static func isDarkModeEnabled() -> Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return UserDefaults.standard.string(forKey: interfaceStyleKey) == "Dark"
    }

    /// Toggles macOS Dark Mode via System Events AppleScript off the main thread.
    @discardableResult
    public static func setDarkModeEnabled(_ enabled: Bool) async -> Bool {
        let target = enabled ? "true" : "false"
        let scriptSource = """
        tell application "System Events"
            tell appearance preferences
                set dark mode to \(target)
            end tell
        end tell
        """
        return await Task.detached(priority: .userInitiated) {
            var errorDict: NSDictionary?
            guard let script = NSAppleScript(source: scriptSource) else {
                return false
            }
            _ = script.executeAndReturnError(&errorDict)
            CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
            return errorDict == nil
        }.value
    }

    // MARK: - Display & Session Actions

    /// Puts connected displays to sleep via IOKit `IODisplayWrangler`, falling back to `pmset displaysleepnow`.
    @discardableResult
    public static func sleepDisplay() async -> Bool {
        await Task.detached(priority: .userInitiated) {
            let wrangler = IOServiceGetMatchingService(
                kIOMainPortDefault,
                IOServiceMatching("IODisplayWrangler")
            )
            if wrangler != 0 {
                defer { IOObjectRelease(wrangler) }
                let result = IORegistryEntrySetCFProperty(
                    wrangler,
                    "IORequestIdle" as CFString,
                    kCFBooleanTrue
                )
                if result == KERN_SUCCESS {
                    return true
                }
            }
            return runProcess(executablePath: "/usr/bin/pmset", arguments: ["displaysleepnow"])
        }.value
    }

    /// Locks the macOS session immediately via `SACLockScreenImmediate`, falling back to `CGSession -suspend`.
    @discardableResult
    public static func lockScreen() async -> Bool {
        await Task.detached(priority: .userInitiated) {
            let frameworkPath = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
            if let handle = dlopen(frameworkPath, RTLD_LAZY) {
                defer { dlclose(handle) }
                if let symbol = dlsym(handle, "SACLockScreenImmediate") {
                    let lockImmediate = unsafeBitCast(symbol, to: SACLockScreenImmediateFunc.self)
                    lockImmediate()
                    return true
                }
            }
            return runProcess(
                executablePath: "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession",
                arguments: ["-suspend"]
            )
        }.value
    }

    // MARK: - Private

    private static func runProcess(executablePath: String, arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
