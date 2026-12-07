import Foundation
import XCTest
@testable import OrviosCore

final class MenuBarPinningTests: XCTestCase {
    func testDefaultsAreDisabledAndEmpty() {
        let state = MenuBarPinningState()
        XCTAssertFalse(state.isEnabled)
        XCTAssertTrue(state.pinnedUtilityIDs.isEmpty)
        XCTAssertFalse(state.isEffectivelyPinned("speedtest"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["speedtest", "battery-charge-limit"]), [])
    }

    func testPinningPreservesPreferenceWhenGlobalSwitchIsOff() {
        var state = MenuBarPinningState()
        state.setPinned(true, for: "speedtest")

        XCTAssertTrue(state.isPinned("speedtest"))
        XCTAssertFalse(state.isEffectivelyPinned("speedtest"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["speedtest"]), [])

        state.isEnabled = true
        XCTAssertTrue(state.isEffectivelyPinned("speedtest"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["speedtest"]), ["speedtest"])

        state.isEnabled = false
        XCTAssertTrue(state.isPinned("speedtest"))
        XCTAssertFalse(state.isEffectivelyPinned("speedtest"))
    }

    func testEffectivePinnedIDsFollowRegistrationOrderAndIgnoreUnknownIDs() {
        var state = MenuBarPinningState(isEnabled: true, pinnedUtilityIDs: ["b", "unknown", "a", "b"])
        XCTAssertEqual(state.pinnedUtilityIDs, ["b", "unknown", "a"])

        let effective = state.effectivePinnedIDs(registeredIDs: ["a", "b", "c"])
        XCTAssertEqual(effective, ["a", "b"])

        XCTAssertFalse(state.togglePinned(for: "b"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["a", "b", "c"]), ["a"])
        XCTAssertTrue(state.togglePinned(for: "c"))
        XCTAssertEqual(state.effectivePinnedIDs(registeredIDs: ["a", "b", "c"]), ["a", "c"])
    }

    func testCodableRoundTrip() throws {
        let original = MenuBarPinningState(isEnabled: true, pinnedUtilityIDs: ["speedtest", "quick-note"])
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(MenuBarPinningState.self, from: data)
        XCTAssertEqual(decoded, original)
    }
}
