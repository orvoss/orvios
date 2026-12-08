import XCTest
@testable import OrviosCore

final class WindowSwitcherTests: XCTestCase {
    // MARK: - Helpers

    private func makeWindow(
        id: String,
        windowID: UInt32? = nil,
        pid: Int32 = 100,
        bundleID: String? = "com.example.app",
        appName: String = "Example",
        title: String = "Document",
        isMinimized: Bool = false,
        isHidden: Bool = false,
        isOnCurrentSpace: Bool = true,
        displayID: UInt32? = 1,
        zOrderIndex: Int = 0,
        lastActivatedAt: Double = 0
    ) -> SwitcherWindowItem {
        SwitcherWindowItem(
            id: id,
            windowID: windowID,
            pid: pid,
            bundleID: bundleID,
            appName: appName,
            title: title,
            isMinimized: isMinimized,
            isHidden: isHidden,
            isOnCurrentSpace: isOnCurrentSpace,
            displayID: displayID,
            zOrderIndex: zOrderIndex,
            lastActivatedAt: lastActivatedAt
        )
    }

    // MARK: - Configuration & Codable

    func testConfigurationDefaultsAndCodableRoundTrip() throws {
        let defaults = WindowSwitcherConfiguration()
        XCTAssertFalse(defaults.isEnabled)
        XCTAssertEqual(defaults.triggerShortcut, GlobalHotkey(keyCode: 48, modifiers: .option))
        XCTAssertEqual(defaults.triggerShortcut.displayString, "⌥⇥")
        XCTAssertEqual(defaults.filterScope, .allSpaces)
        XCTAssertTrue(defaults.includeMinimizedWindows)
        XCTAssertTrue(defaults.includeHiddenApps)
        XCTAssertFalse(defaults.showWindowThumbnails)
        XCTAssertTrue(defaults.excludedBundleIdentifiers.isEmpty)
        XCTAssertEqual(defaults.holdModifiers, .option)

        var custom = WindowSwitcherConfiguration(
            isEnabled: true,
            triggerShortcut: GlobalHotkey(keyCode: 50, modifiers: [.control, .option]),
            filterScope: .activeDisplay,
            includeMinimizedWindows: false,
            includeHiddenApps: false,
            showWindowThumbnails: true,
            excludedBundleIdentifiers: ["  COM.Apple.Finder ", "com.apple.finder", "", "com.spotify.client"]
        )
        XCTAssertEqual(custom.excludedBundleIdentifiers, ["com.apple.finder", "com.spotify.client"])
        XCTAssertTrue(custom.isExcluded(bundleIdentifier: "COM.SPOTIFY.CLIENT"))
        XCTAssertFalse(custom.isExcluded(bundleIdentifier: "com.apple.Safari"))
        XCTAssertFalse(custom.isExcluded(bundleIdentifier: nil))

        custom.addExcludedApp("  com.apple.Safari  ")
        custom.addExcludedApp("COM.APPLE.SAFARI")
        XCTAssertEqual(custom.excludedBundleIdentifiers, ["com.apple.finder", "com.spotify.client", "com.apple.safari"])

        custom.removeExcludedApp("COM.APPLE.FINDER")
        XCTAssertEqual(custom.excludedBundleIdentifiers, ["com.spotify.client", "com.apple.safari"])

        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(WindowSwitcherConfiguration.self, from: data)
        XCTAssertEqual(decoded, custom)
    }

    func testConfigurationResilientDecodingWithMissingKeys() throws {
        let minimalJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(WindowSwitcherConfiguration.self, from: minimalJSON)
        XCTAssertEqual(decoded, WindowSwitcherConfiguration())
    }

    // MARK: - Trigger Matching & Hold Modifiers

    func testTriggerMatchingForwardReverseAndHoldRelease() {
        let optionTab = GlobalHotkey(keyCode: 48, modifiers: .option)

        let forward = WindowSwitcherEngine.matchTrigger(keyCode: 48, modifiers: .option, trigger: optionTab)
        XCTAssertTrue(forward.matched)
        XCTAssertFalse(forward.reverse)

        let reverse = WindowSwitcherEngine.matchTrigger(keyCode: 48, modifiers: [.option, .shift], trigger: optionTab)
        XCTAssertTrue(reverse.matched)
        XCTAssertTrue(reverse.reverse)

        let wrongMod = WindowSwitcherEngine.matchTrigger(keyCode: 48, modifiers: .command, trigger: optionTab)
        XCTAssertFalse(wrongMod.matched)

        let extraMod = WindowSwitcherEngine.matchTrigger(keyCode: 48, modifiers: [.option, .control], trigger: optionTab)
        XCTAssertFalse(extraMod.matched)

        let wrongKey = WindowSwitcherEngine.matchTrigger(keyCode: 49, modifiers: .option, trigger: optionTab)
        XCTAssertFalse(wrongKey.matched)

        // Hold modifier release checks
        XCTAssertFalse(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: .option, trigger: optionTab))
        XCTAssertFalse(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: [.option, .shift], trigger: optionTab))
        XCTAssertTrue(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: [], trigger: optionTab))
        XCTAssertTrue(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: .shift, trigger: optionTab))

        // Trigger that already includes Shift only matches exact chord (not reverse)
        let shiftTrigger = GlobalHotkey(keyCode: 48, modifiers: [.control, .shift])
        let shiftMatch = WindowSwitcherEngine.matchTrigger(keyCode: 48, modifiers: [.control, .shift], trigger: shiftTrigger)
        XCTAssertTrue(shiftMatch.matched)
        XCTAssertFalse(shiftMatch.reverse)

        // Shift-only trigger falls back to Shift as hold modifier so HUD never sticks open.
        let shiftOnlyTrigger = GlobalHotkey(keyCode: 48, modifiers: .shift)
        let shiftOnlyConfig = WindowSwitcherConfiguration(triggerShortcut: shiftOnlyTrigger)
        XCTAssertEqual(shiftOnlyConfig.holdModifiers, .shift)
        XCTAssertFalse(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: .shift, trigger: shiftOnlyTrigger))
        XCTAssertTrue(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: [], trigger: shiftOnlyTrigger))
        XCTAssertTrue(WindowSwitcherEngine.areHoldModifiersReleased(currentModifiers: .option, trigger: shiftOnlyTrigger))
    }

    // MARK: - MRU Ranking

    func testMRUTrackerRanksByRecencyWithZOrderFallback() {
        var tracker = WindowMRUTracker()
        let w1 = makeWindow(id: "w1", pid: 10, appName: "Safari", title: "Docs", zOrderIndex: 0)
        let w2 = makeWindow(id: "w2", pid: 20, appName: "Terminal", title: "zsh", zOrderIndex: 1)
        let w3 = makeWindow(id: "w3", pid: 30, appName: "Notes", title: "Todo", zOrderIndex: 2)
        let w4 = makeWindow(id: "w4", pid: 40, appName: "Mail", title: "Inbox", zOrderIndex: 3)

        // Without activation history, falls back strictly to z-order.
        XCTAssertEqual(tracker.rank([w4, w2, w3, w1]).map(\.id), ["w1", "w2", "w3", "w4"])

        // Record activations: w3 most recent, then w2. w1 and w4 remain z-order ranked after.
        tracker.recordWindowActivation(itemID: "w2", pid: 20, at: 100)
        tracker.recordWindowActivation(itemID: "w3", pid: 30, at: 200)
        XCTAssertEqual(tracker.rank([w1, w2, w3, w4]).map(\.id), ["w3", "w2", "w1", "w4"])

        // Removing a window clears its recorded timestamp.
        tracker.removeWindow(itemID: "w3")
        tracker.removeApp(pid: 30)
        XCTAssertEqual(tracker.rank([w1, w2, w3, w4]).map(\.id), ["w2", "w1", "w3", "w4"])
    }

    func testMRUTrackerAppActivationOnlyPromotesFrontmostWindowOfApp() {
        var tracker = WindowMRUTracker()
        let chromeFront = makeWindow(id: "chrome-1", pid: 10, appName: "Chrome", title: "Tab 1", zOrderIndex: 0)
        let chromeBack = makeWindow(id: "chrome-2", pid: 10, appName: "Chrome", title: "Tab 2", zOrderIndex: 2)
        let terminal = makeWindow(id: "term-1", pid: 20, appName: "Terminal", title: "shell", zOrderIndex: 1)

        // User was in Terminal at t=50, then clicked Chrome (app activation at t=100).
        tracker.recordWindowActivation(itemID: "term-1", pid: 20, at: 50)
        tracker.recordAppActivation(pid: 10, at: 100)

        // Quick Option+Tab should swap to Terminal (index 1), not Chrome's older background window.
        let ranked = tracker.rank([chromeBack, terminal, chromeFront])
        XCTAssertEqual(ranked.map(\.id), ["chrome-1", "term-1", "chrome-2"])
    }

    // MARK: - Filtering

    func testFilteringByScopeVisibilityAndExclusions() {
        let ownHUD = makeWindow(id: "orvios", pid: 1, bundleID: "com.orvoss.orvios", appName: "orvios", title: "HUD", zOrderIndex: 0)
        let activeOnDisplay1 = makeWindow(id: "safari", pid: 10, bundleID: "com.apple.Safari", appName: "Safari", title: "Web", isOnCurrentSpace: true, displayID: 1, zOrderIndex: 1)
        let otherSpace = makeWindow(id: "xcode", pid: 20, bundleID: "com.apple.dt.Xcode", appName: "Xcode", title: "Project", isOnCurrentSpace: false, displayID: 1, zOrderIndex: 2)
        let display2 = makeWindow(id: "slack", pid: 30, bundleID: "com.tinyspeck.slackmacgap", appName: "Slack", title: "General", isOnCurrentSpace: true, displayID: 2, zOrderIndex: 3)
        let minimized = makeWindow(id: "notes", pid: 40, bundleID: "com.apple.Notes", appName: "Notes", title: "Draft", isMinimized: true, isOnCurrentSpace: true, displayID: 1, zOrderIndex: 4)
        let hidden = makeWindow(id: "mail", pid: 50, bundleID: "com.apple.mail", appName: "Mail", title: "Inbox", isHidden: true, isOnCurrentSpace: true, displayID: 1, zOrderIndex: 5)
        let excluded = makeWindow(id: "finder", pid: 60, bundleID: "com.apple.finder", appName: "Finder", title: "Desktop", isOnCurrentSpace: true, displayID: 1, zOrderIndex: 6)

        let all = [ownHUD, activeOnDisplay1, otherSpace, display2, minimized, hidden, excluded]

        // All spaces with excluded Finder: excludes orvios automatically + Finder.
        var config = WindowSwitcherConfiguration(
            isEnabled: true,
            filterScope: .allSpaces,
            includeMinimizedWindows: true,
            includeHiddenApps: true,
            excludedBundleIdentifiers: ["COM.APPLE.FINDER"]
        )
        let allSpaces = WindowSwitcherEngine.filter(all, configuration: config, activeDisplayID: 1)
        XCTAssertEqual(allSpaces.map(\.id), ["safari", "xcode", "slack", "notes", "mail"])

        // Current space filters out otherSpace.
        config.filterScope = .currentSpace
        let currentSpace = WindowSwitcherEngine.filter(all, configuration: config, activeDisplayID: 1)
        XCTAssertEqual(currentSpace.map(\.id), ["safari", "slack", "notes", "mail"])

        // Active display filters to display 2.
        config.filterScope = .activeDisplay
        let onDisplay2 = WindowSwitcherEngine.filter(all, configuration: config, activeDisplayID: 2)
        XCTAssertEqual(onDisplay2.map(\.id), ["slack"])

        // Active display with nil activeDisplayID gracefully falls back to all non-excluded items.
        let onNilDisplay = WindowSwitcherEngine.filter(all, configuration: config, activeDisplayID: nil)
        XCTAssertEqual(onNilDisplay.map(\.id), ["safari", "xcode", "slack", "notes", "mail"])

        // Excluding minimized & hidden windows.
        config.filterScope = .allSpaces
        config.includeMinimizedWindows = false
        config.includeHiddenApps = false
        let visibleOnly = WindowSwitcherEngine.filter(all, configuration: config, activeDisplayID: 1)
        XCTAssertEqual(visibleOnly.map(\.id), ["safari", "xcode", "slack"])
    }

    // MARK: - WindowSwitcherSession State Machine

    func testSessionOpenAutoSelectsSecondWindowAndHandlesSingleOrEmpty() {
        let w1 = makeWindow(id: "w1", pid: 10, title: "First")
        let w2 = makeWindow(id: "w2", pid: 20, title: "Second")
        let w3 = makeWindow(id: "w3", pid: 30, title: "Third")

        var session = WindowSwitcherSession()
        XCTAssertFalse(session.isOpen)
        XCTAssertNil(session.selectedItem)

        // Empty list keeps session closed.
        session.open(with: [], selectNext: true)
        XCTAssertFalse(session.isOpen)
        XCTAssertNil(session.selectedItem)

        // Single window selects index 0.
        session.open(with: [w1], selectNext: true)
        XCTAssertTrue(session.isOpen)
        XCTAssertEqual(session.selectedIndex, 0)
        XCTAssertEqual(session.selectedItem, w1)

        // Multiple windows with selectNext auto-selects index 1 (previous window for quick Option+Tab swap).
        session.open(with: [w1, w2, w3], selectNext: true)
        XCTAssertTrue(session.isOpen)
        XCTAssertEqual(session.selectedIndex, 1)
        XCTAssertEqual(session.selectedItem, w2)

        // Multiple windows with selectNext = false selects index 0.
        session.open(with: [w1, w2, w3], selectNext: false)
        XCTAssertEqual(session.selectedIndex, 0)
        XCTAssertEqual(session.selectedItem, w1)

        // Multiple windows opened in reverse selects the last item.
        session.open(with: [w1, w2, w3], selectNext: true, reverse: true)
        XCTAssertEqual(session.selectedIndex, 2)
        XCTAssertEqual(session.selectedItem, w3)
    }

    func testSessionWrapAroundNavigationAndDirectSelection() {
        let items = [
            makeWindow(id: "a", pid: 1),
            makeWindow(id: "b", pid: 2),
            makeWindow(id: "c", pid: 3)
        ]

        var session = WindowSwitcherSession()
        session.open(with: items, selectNext: true)
        XCTAssertEqual(session.selectedIndex, 1) // b

        session.selectNext()
        XCTAssertEqual(session.selectedIndex, 2) // c

        session.selectNext()
        XCTAssertEqual(session.selectedIndex, 0) // wraps to a

        session.selectPrevious()
        XCTAssertEqual(session.selectedIndex, 2) // wraps back to c

        session.select(index: 1)
        XCTAssertEqual(session.selectedIndex, 1)

        // Out-of-bounds index is ignored safely.
        session.select(index: 99)
        session.select(index: -1)
        XCTAssertEqual(session.selectedIndex, 1)

        session.close()
        XCTAssertFalse(session.isOpen)
        XCTAssertNil(session.selectedItem)
    }

    func testSessionSelectionStabilityAfterRemovingItems() {
        let a = makeWindow(id: "a", pid: 10)
        let b = makeWindow(id: "b", pid: 20)
        let c = makeWindow(id: "c", pid: 20)
        let d = makeWindow(id: "d", pid: 30)

        var session = WindowSwitcherSession()
        session.open(with: [a, b, c, d], selectNext: false)
        session.select(index: 2) // c
        XCTAssertEqual(session.selectedItem?.id, "c")

        // Removing an item BEFORE selection shifts index left to keep "c" selected.
        session.removeItem(id: "a")
        XCTAssertEqual(session.items.map(\.id), ["b", "c", "d"])
        XCTAssertEqual(session.selectedIndex, 1)
        XCTAssertEqual(session.selectedItem?.id, "c")

        // Removing the selected item at the end clamps cleanly.
        session.select(index: 2) // d
        session.removeItem(id: "d")
        XCTAssertEqual(session.items.map(\.id), ["b", "c"])
        XCTAssertEqual(session.selectedIndex, 1)
        XCTAssertEqual(session.selectedItem?.id, "c")

        // Removing all items for pid 20 closes the session because none remain.
        session.removeItems(pid: 20)
        XCTAssertFalse(session.isOpen)
        XCTAssertTrue(session.items.isEmpty)
        XCTAssertNil(session.selectedItem)
    }

    func testSessionRemoveItemsByPIDPreservesOtherSelectedApp() {
        let a = makeWindow(id: "a", pid: 10)
        let b = makeWindow(id: "b", pid: 10)
        let c = makeWindow(id: "c", pid: 20)

        var session = WindowSwitcherSession()
        session.open(with: [a, b, c], selectNext: false)
        session.select(index: 2) // c (pid 20)

        session.removeItems(pid: 10)
        XCTAssertTrue(session.isOpen)
        XCTAssertEqual(session.items.map(\.id), ["c"])
        XCTAssertEqual(session.selectedIndex, 0)
        XCTAssertEqual(session.selectedItem?.id, "c")
    }

    func testDisplayTitleFallbackAndItemUpdating() {
        let untitled = makeWindow(id: "u", pid: 1, appName: "Terminal", title: "   ")
        XCTAssertEqual(untitled.displayTitle, "Terminal")

        let titled = makeWindow(id: "t", pid: 1, appName: "Terminal", title: "orvios — zsh")
        XCTAssertEqual(titled.displayTitle, "orvios — zsh")

        let updated = titled.updating(isMinimized: true, isHidden: true)
        XCTAssertTrue(updated.isMinimized)
        XCTAssertTrue(updated.isHidden)
        XCTAssertEqual(updated.id, titled.id)
    }
}
