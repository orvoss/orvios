import XCTest
@testable import OrviosCore

final class ForceClickConfigurationTests: XCTestCase {
    func testDragToleranceIsClamped() {
        let low = ForceClickConfiguration(dragTolerancePoints: -10)
        XCTAssertEqual(low.dragTolerancePoints, ForceClickConfiguration.minDragTolerancePoints)

        let high = ForceClickConfiguration(dragTolerancePoints: 999)
        XCTAssertEqual(high.dragTolerancePoints, ForceClickConfiguration.maxDragTolerancePoints)
    }

    func testExcludedBundleIdentifiersAreDeduplicatedAndCaseInsensitive() {
        var config = ForceClickConfiguration(
            excludedBundleIdentifiers: ["  com.figma.Desktop ", "com.figma.desktop", "", "com.apple.Preview"]
        )
        XCTAssertEqual(config.excludedBundleIdentifiers, ["com.apple.Preview", "com.figma.Desktop"])
        XCTAssertTrue(config.isBundleExcluded("COM.FIGMA.DESKTOP"))
        XCTAssertFalse(config.isBundleExcluded("com.apple.Safari"))

        config.addExcludedBundle("com.apple.logic10")
        XCTAssertTrue(config.isBundleExcluded("com.apple.logic10"))

        config.removeExcludedBundle("COM.FIGMA.DESKTOP")
        XCTAssertFalse(config.isBundleExcluded("com.figma.Desktop"))
    }

    func testCodableRoundTrip() throws {
        let original = ForceClickConfiguration(
            isEnabled: true,
            triggerTiming: .onRelease,
            cancelLeftClick: false,
            preserveModifierKeys: true,
            extraHapticFeedback: true,
            dragTolerancePoints: 12.5,
            excludedBundleIdentifiers: ["com.apple.Preview"]
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ForceClickConfiguration.self, from: data)
        XCTAssertEqual(decoded, original)
    }
}
