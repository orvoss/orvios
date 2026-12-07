import AppKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences = AppPreferences()
    private let permissionManager = AccessibilityPermissionManager()
    private let launchAtLogin = LaunchAtLoginManager()
    private let updateManager = AppUpdateManager()
    private let registry = UtilityRegistry()

    private var statusBarController: StatusBarController?
    private var settingsWindowController: SettingsWindowController?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if terminateIfDuplicateInstanceRunning() {
            return
        }

        installMainMenu()
        registerUtilities()

        permissionManager.onTrustChanged = { [weak self] _ in
            self?.registry.refreshAllPermissions()
            self?.statusBarController?.updateStatusIcon()
        }

        registry.onStateChanged = { [weak self] in
            self?.statusBarController?.updateStatusIcon()
        }

        preferences.onChanged = { [weak self] in
            self?.statusBarController?.updateStatusIcon()
        }

        preferences.onAutoUpdatesChanged = { [weak self] enabled in
            self?.updateManager.setAutoCheckEnabled(enabled)
        }

        updateManager.onStateChanged = { [weak self] in
            self?.statusBarController?.updateStatusIcon()
        }

        settingsWindowController = SettingsWindowController(
            registry: registry,
            preferences: preferences,
            launchAtLogin: launchAtLogin,
            updateManager: updateManager,
            onQuit: { NSApp.terminate(nil) }
        )

        statusBarController = StatusBarController(
            registry: registry,
            preferences: preferences,
            launchAtLogin: launchAtLogin,
            updateManager: updateManager,
            onOpenSettings: { [weak self] utilityID in
                self?.settingsWindowController?.show(utilityID: utilityID)
            },
            onQuit: { NSApp.terminate(nil) }
        )

        registry.startAll()
        updateManager.start(autoCheckEnabled: preferences.automaticallyCheckForUpdates)
        statusBarController?.updateStatusIcon()

        // On first launch (or whenever an enabled utility needs permission), reveal the utility bar
        // so the user immediately sees the icon hub and one-click permission setup.
        if registry.needsAttention {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.statusBarController?.showPanel(autoSelectAttentionUtility: true)
            }
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        updateManager.stop()
        permissionManager.stopPolling()
        registry.stopAll()
        statusBarController?.cleanup()
    }

    private func registerUtilities() {
        let forceClick = ForceClickUtility(permissionManager: permissionManager)
        registry.register(forceClick)

        let mouseFix = MouseFixUtility(permissionManager: permissionManager)
        registry.register(mouseFix)

        let batteryLimit = BatteryLimitUtility()
        registry.register(batteryLimit)

        let speedtest = SpeedtestUtility()
        registry.register(speedtest)

        let quickNote = QuickNoteUtility()
        registry.register(quickNote)

        let maccy = MaccyUtility(permissionManager: permissionManager)
        registry.register(maccy)
    }

    /// Prevents duplicate menu bar icons and competing `CGEventTap`s when a second copy is launched.
    private func terminateIfDuplicateInstanceRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            return false
        }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
        guard !others.isEmpty else {
            return false
        }
        NSApp.terminate(nil)
        return true
    }

    /// Installs a minimal responder-chain main menu so ⌘C/⌘V/⌘A/⌘W/⌘Q work in the Settings window
    /// even though orvios runs as a menu-bar accessory app.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "orvios")
        appMenu.addItem(
            withTitle: "Quit orvios",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
