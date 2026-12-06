import AppKit
import SwiftUI

@MainActor
public final class StatusBarController: NSObject {
    private let registry: UtilityRegistry
    private let preferences: AppPreferences
    private let launchAtLogin: LaunchAtLoginManager
    private let updateManager: AppUpdateManager
    private let onOpenSettings: (_ utilityID: String?) -> Void
    private let onQuit: () -> Void

    private let statusItem: NSStatusItem
    private var statusBadgeView: NSView?
    private var panel: UtilityBarPanel?
    private var hostingView: NSHostingView<UtilityBarView>?
    private nonisolated(unsafe) var globalClickMonitor: Any?
    private nonisolated(unsafe) var localKeyMonitor: Any?
    private var lastAnchorRect: NSRect?
    private var lastContentSize: CGSize = CGSize(width: 140, height: 76)

    public var isPanelVisible: Bool {
        panel?.isVisible == true
    }

    public init(
        registry: UtilityRegistry,
        preferences: AppPreferences,
        launchAtLogin: LaunchAtLoginManager,
        updateManager: AppUpdateManager,
        onOpenSettings: @escaping (_ utilityID: String?) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.registry = registry
        self.preferences = preferences
        self.launchAtLogin = launchAtLogin
        self.updateManager = updateManager
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        super.init()
        configureStatusButton()
        updateStatusIcon()
    }

    deinit {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
        }
    }

    public func updateStatusIcon() {
        guard let button = statusItem.button else { return }

        let symbolName = isPanelVisible
            ? preferences.menuBarIcon.activeSymbolName
            : preferences.menuBarIcon.symbolName

        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "orvios")?
            .withSymbolConfiguration(config) {
            image.isTemplate = true
            button.image = image
        }

        // Dim subtly when all utilities are turned off and nothing needs attention.
        let allDisabled = !registry.needsAttention && registry.activeUtilitiesCount == 0
        button.alphaValue = (allDisabled && !isPanelVisible) ? 0.55 : 1.0

        // Render a subtle indicator dot without breaking SF Symbol template tinting.
        let badgeColor: NSColor?
        if registry.needsAttention {
            badgeColor = .systemOrange
        } else if updateManager.hasUpdate && !updateManager.isBusy {
            badgeColor = .controlAccentColor
        } else {
            badgeColor = nil
        }
        updateStatusBadge(on: button, color: badgeColor)

        if updateManager.hasUpdate, let shortSha = updateManager.latestRelease?.shortSha {
            button.toolTip = "\(registry.statusSummary) • Update available (\(shortSha))"
        } else {
            button.toolTip = registry.statusSummary
        }
    }

    private func updateStatusBadge(on button: NSStatusBarButton, color: NSColor?) {
        guard let color else {
            statusBadgeView?.isHidden = true
            return
        }

        let badge: NSView
        if let existing = statusBadgeView {
            badge = existing
        } else {
            let dot = NSView(frame: .zero)
            dot.wantsLayer = true
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.layer?.cornerRadius = 2.75
            button.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 5.5),
                dot.heightAnchor.constraint(equalToConstant: 5.5),
                dot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -3),
                dot.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -3)
            ])
            statusBadgeView = dot
            badge = dot
        }

        badge.layer?.backgroundColor = color.cgColor
        badge.isHidden = false
    }

    public func showPanel(autoSelectAttentionUtility: Bool = false) {
        registry.refreshAllPermissions()

        if autoSelectAttentionUtility,
           registry.selectedUtilityID == nil,
           let attention = registry.utilities.first(where: { $0.healthState.needsAttention }) {
            registry.selectedUtilityID = attention.id
        }

        ensurePanelExists()
        guard let panel, let hostingView else { return }

        hostingView.layoutSubtreeIfNeeded()
        let fitted = hostingView.fittingSize
        if fitted.width > 0 && fitted.height > 0 {
            lastContentSize = fitted
        }

        positionPanel(panel, forContentSize: lastContentSize)
        panel.orderFrontRegardless()
        panel.makeKey()
        installDismissMonitors()
        updateStatusIcon()
    }

    public func dismissPanel() {
        removeDismissMonitors()
        panel?.orderOut(nil)
        registry.selectedUtilityID = nil
        updateStatusIcon()
    }

    public func togglePanel() {
        if isPanelVisible {
            dismissPanel()
        } else {
            showPanel(autoSelectAttentionUtility: true)
        }
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel()
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            dismissPanel()
            showContextMenu(from: sender)
        } else {
            togglePanel()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        let header = NSMenuItem(title: "orvios", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        for utility in registry.utilities {
            let item = NSMenuItem(
                title: utility.descriptor.name,
                action: #selector(handleQuickToggleMenuItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = utility.id
            item.state = utility.isEnabled ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let openBarItem = NSMenuItem(
            title: "Open Utility Bar",
            action: #selector(handleOpenBarMenuItem),
            keyEquivalent: ""
        )
        openBarItem.target = self
        menu.addItem(openBarItem)

        menu.addItem(makeUpdateMenuItem())

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(handleSettingsMenuItem),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit orvios",
            action: #selector(handleQuitMenuItem),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 4),
            in: button
        )
    }

    private func makeUpdateMenuItem() -> NSMenuItem {
        switch updateManager.status {
        case .updateAvailable:
            let shortSha = updateManager.latestRelease?.shortSha ?? "latest"
            let item = NSMenuItem(
                title: "Install Update (\(shortSha))…",
                action: #selector(handleInstallUpdateMenuItem),
                keyEquivalent: ""
            )
            item.target = self
            return item

        case .downloading(let progress):
            let percent = Int((progress * 100).rounded())
            let item = NSMenuItem(
                title: "Downloading Update (\(percent)%)…",
                action: #selector(handleOpenBarMenuItem),
                keyEquivalent: ""
            )
            item.target = self
            return item

        case .installing:
            let item = NSMenuItem(title: "Installing Update…", action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item

        case .checking:
            let item = NSMenuItem(title: "Checking for Updates…", action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item

        case .idle, .upToDate, .failed:
            let item = NSMenuItem(
                title: "Check for Updates…",
                action: #selector(handleCheckForUpdatesMenuItem),
                keyEquivalent: ""
            )
            item.target = self
            return item
        }
    }

    @objc private func handleQuickToggleMenuItem(_ sender: NSMenuItem) {
        guard let utilityID = sender.representedObject as? String,
              let utility = registry.utility(withID: utilityID)
        else { return }
        utility.toggle()
        if utility.healthState.needsAttention {
            registry.selectedUtilityID = utility.id
            showPanel(autoSelectAttentionUtility: false)
        }
    }

    @objc private func handleOpenBarMenuItem() {
        showPanel(autoSelectAttentionUtility: false)
    }

    @objc private func handleCheckForUpdatesMenuItem() {
        updateManager.checkForUpdates(userInitiated: true)
        showPanel(autoSelectAttentionUtility: false)
    }

    @objc private func handleInstallUpdateMenuItem() {
        updateManager.downloadAndInstallUpdate()
        showPanel(autoSelectAttentionUtility: false)
    }

    @objc private func handleSettingsMenuItem() {
        onOpenSettings(nil)
    }

    @objc private func handleQuitMenuItem() {
        onQuit()
    }

    private func ensurePanelExists() {
        guard panel == nil else { return }

        let rootView = UtilityBarView(
            registry: registry,
            preferences: preferences,
            launchAtLogin: launchAtLogin,
            updateManager: updateManager,
            onOpenSettings: { [weak self] utilityID in
                self?.dismissPanel()
                self?.onOpenSettings(utilityID)
            },
            onRequestDismiss: { [weak self] in
                self?.dismissPanel()
            },
            onQuit: { [weak self] in
                self?.dismissPanel()
                self?.onQuit()
            },
            onContentSizeChange: { [weak self] newSize in
                self?.handleContentSizeChange(newSize)
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        let newPanel = UtilityBarPanel(
            contentRect: NSRect(origin: .zero, size: lastContentSize)
        )
        newPanel.contentView = hosting

        self.hostingView = hosting
        self.panel = newPanel
    }

    private func handleContentSizeChange(_ newSize: CGSize) {
        let rounded = CGSize(width: ceil(newSize.width), height: ceil(newSize.height))
        guard abs(rounded.width - lastContentSize.width) > 0.5
            || abs(rounded.height - lastContentSize.height) > 0.5
        else { return }

        lastContentSize = rounded
        guard let panel, panel.isVisible else { return }
        positionPanel(panel, forContentSize: rounded)
        panel.invalidateShadow()
    }

    private func positionPanel(_ panel: NSPanel, forContentSize size: CGSize) {
        let anchorRect = currentStatusButtonScreenRect() ?? lastAnchorRect
        if let anchorRect {
            lastAnchorRect = anchorRect
        }

        let targetScreen = anchorRect.flatMap { rect in
            NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }
        } ?? NSScreen.main ?? NSScreen.screens.first

        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 8
        let gapBelowMenuBar: CGFloat = 6

        let topY: CGFloat
        let desiredMidX: CGFloat
        if let anchorRect {
            topY = anchorRect.minY - gapBelowMenuBar
            desiredMidX = anchorRect.midX
        } else {
            topY = visibleFrame.maxY - gapBelowMenuBar
            desiredMidX = visibleFrame.maxX - size.width / 2 - margin
        }

        var originX = desiredMidX - size.width / 2
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - size.width - margin)
        originX = min(max(originX, minX), maxX)

        var originY = topY - size.height
        if originY < visibleFrame.minY + margin {
            originY = visibleFrame.minY + margin
        }

        let frame = NSRect(x: round(originX), y: round(originY), width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
    }

    private func currentStatusButtonScreenRect() -> NSRect? {
        guard let button = statusItem.button, let buttonWindow = button.window else {
            return nil
        }
        return buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                let mouseLocation = NSEvent.mouseLocation
                if panel.frame.contains(mouseLocation) {
                    return
                }
                if let buttonRect = self.currentStatusButtonScreenRect(), buttonRect.contains(mouseLocation) {
                    return
                }
                self.dismissPanel()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Escape
                MainActor.assumeIsolated {
                    self?.dismissPanel()
                }
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }
}
