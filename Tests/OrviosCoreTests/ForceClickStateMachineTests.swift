import XCTest
@testable import OrviosCore

final class ForceClickStateMachineTests: XCTestCase {
    private let origin = PointerPoint(x: 400, y: 300)

    func testNormalLeftClickPassesThroughUntouched() {
        var machine = ForceClickStateMachine()
        let config = ForceClickConfiguration()

        let down = machine.process(
            event: .leftMouseDown(location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(down, .passThrough)

        let stage1 = machine.process(
            event: .pressure(stage: 1, pressure: 0.7, location: origin, timestamp: 1.02),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(stage1, .passThrough)

        let up = machine.process(
            event: .leftMouseUp(location: origin, timestamp: 1.1),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(up, .passThrough)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testForceClickTriggersMiddleClickImmediatelyAndCancelsLeftClick() {
        var machine = ForceClickStateMachine()
        let config = ForceClickConfiguration(
            isEnabled: true,
            triggerTiming: .onForceClick,
            cancelLeftClick: true,
            extraHapticFeedback: true
        )

        _ = machine.process(
            event: .leftMouseDown(location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.google.Chrome"
        )

        let jitterPoint = PointerPoint(x: 403, y: 302)
        let smallDrag = machine.process(
            event: .leftMouseDragged(location: jitterPoint, timestamp: 1.05),
            configuration: config,
            frontmostBundleIdentifier: "com.google.Chrome"
        )
        XCTAssertEqual(smallDrag, .passThrough)

        let stage2 = machine.process(
            event: .pressure(stage: 2, pressure: 0.9, location: jitterPoint, timestamp: 1.1),
            configuration: config,
            frontmostBundleIdentifier: "com.google.Chrome"
        )
        XCTAssertEqual(
            stage2,
            ForceClickDecision(
                consumeOriginalEvent: true,
                emitMiddleClickAt: jitterPoint,
                performHapticFeedback: true
            )
        )

        // Repeated stage 2 pressure events during the same hold must be consumed without double-triggering.
        let stage2Repeat = machine.process(
            event: .pressure(stage: 2, pressure: 1.0, location: jitterPoint, timestamp: 1.12),
            configuration: config,
            frontmostBundleIdentifier: "com.google.Chrome"
        )
        XCTAssertEqual(stage2Repeat, .consume)

        // Jitter while lifting finger after Force Click should be consumed when cancelLeftClick is enabled.
        let postDrag = machine.process(
            event: .leftMouseDragged(location: PointerPoint(x: 405, y: 304), timestamp: 1.14),
            configuration: config,
            frontmostBundleIdentifier: "com.google.Chrome"
        )
        XCTAssertEqual(postDrag, .consume)

        // Left mouse up must be swallowed so the link does not also open in the current tab.
        let up = machine.process(
            event: .leftMouseUp(location: PointerPoint(x: 405, y: 304), timestamp: 1.2),
            configuration: config,
            frontmostBundleIdentifier: "com.google.Chrome"
        )
        XCTAssertEqual(up, .consume)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testForceClickOnReleaseTimingEmitsMiddleClickOnMouseUp() {
        var machine = ForceClickStateMachine()
        let config = ForceClickConfiguration(
            isEnabled: true,
            triggerTiming: .onRelease,
            cancelLeftClick: true,
            extraHapticFeedback: false
        )

        _ = machine.process(
            event: .leftMouseDown(location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )

        let stage2Point = PointerPoint(x: 401, y: 301)
        let stage2 = machine.process(
            event: .pressure(stage: 2, pressure: 0.95, location: stage2Point, timestamp: 1.1),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(stage2, .consume)

        let up = machine.process(
            event: .leftMouseUp(location: PointerPoint(x: 404, y: 303), timestamp: 1.25),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(
            up,
            ForceClickDecision(
                consumeOriginalEvent: true,
                emitMiddleClickAt: stage2Point,
                performHapticFeedback: false
            )
        )
        XCTAssertEqual(machine.phase, .idle)
    }

    func testDragBeyondToleranceDoesNotTriggerForceClick() {
        var machine = ForceClickStateMachine()
        let config = ForceClickConfiguration(dragTolerancePoints: 8.0)

        _ = machine.process(
            event: .leftMouseDown(location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )

        let farPoint = PointerPoint(x: 430, y: 300)
        _ = machine.process(
            event: .leftMouseDragged(location: farPoint, timestamp: 1.08),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )

        // Even if the user returns near origin later during the same drag, it remains a drag.
        let stage2 = machine.process(
            event: .pressure(stage: 2, pressure: 1.0, location: origin, timestamp: 1.15),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(stage2, .passThrough)

        let up = machine.process(
            event: .leftMouseUp(location: origin, timestamp: 1.2),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(up, .passThrough)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testExcludedApplicationPassesForceClickThrough() {
        var machine = ForceClickStateMachine()
        let config = ForceClickConfiguration(
            excludedBundleIdentifiers: ["com.figma.Desktop"]
        )

        _ = machine.process(
            event: .leftMouseDown(location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.figma.desktop"
        )
        let stage2 = machine.process(
            event: .pressure(stage: 2, pressure: 1.0, location: origin, timestamp: 1.1),
            configuration: config,
            frontmostBundleIdentifier: "com.figma.desktop"
        )
        XCTAssertEqual(stage2, .passThrough)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testDisabledConfigurationPassesThrough() {
        var machine = ForceClickStateMachine()
        let config = ForceClickConfiguration(isEnabled: false)

        _ = machine.process(
            event: .leftMouseDown(location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        let stage2 = machine.process(
            event: .pressure(stage: 2, pressure: 1.0, location: origin, timestamp: 1.1),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(stage2, .passThrough)
    }

    func testStrayStage2WithoutMouseDownIsIgnored() {
        var machine = ForceClickStateMachine()
        let config = ForceClickConfiguration()

        let stage2 = machine.process(
            event: .pressure(stage: 2, pressure: 1.0, location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(stage2, .passThrough)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testTapResetClearsActivePhase() {
        var machine = ForceClickStateMachine()
        let config = ForceClickConfiguration()

        _ = machine.process(
            event: .leftMouseDown(location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertNotEqual(machine.phase, .idle)

        let resetDecision = machine.process(
            event: .tapReset,
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(resetDecision, .passThrough)
        XCTAssertEqual(machine.phase, .idle)
    }

    func testCancelLeftClickDisabledAllowsLeftMouseUpThrough() {
        var machine = ForceClickStateMachine()
        let config = ForceClickConfiguration(
            triggerTiming: .onForceClick,
            cancelLeftClick: false
        )

        _ = machine.process(
            event: .leftMouseDown(location: origin, timestamp: 1.0),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        let stage2 = machine.process(
            event: .pressure(stage: 2, pressure: 1.0, location: origin, timestamp: 1.1),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(stage2.emitMiddleClickAt, origin)
        XCTAssertTrue(stage2.consumeOriginalEvent)

        let up = machine.process(
            event: .leftMouseUp(location: origin, timestamp: 1.2),
            configuration: config,
            frontmostBundleIdentifier: "com.apple.Safari"
        )
        XCTAssertEqual(up, .passThrough)
    }
}
