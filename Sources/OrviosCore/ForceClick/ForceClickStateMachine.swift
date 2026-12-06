import Foundation

/// Pure, deterministic state machine translating Force Touch Stage 2 presses into middle clicks.
public struct ForceClickStateMachine: Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case pressed(
            origin: PointerPoint,
            lastLocation: PointerPoint,
            hasExceededDragTolerance: Bool,
            maxStageSeen: Int
        )
        case forceClickArmed(
            origin: PointerPoint,
            triggerLocation: PointerPoint,
            emittedMiddleClick: Bool
        )
    }

    public private(set) var phase: Phase = .idle

    public init() {}

    public mutating func reset() {
        phase = .idle
    }

    public mutating func process(
        event: ForceClickInputEvent,
        configuration: ForceClickConfiguration,
        frontmostBundleIdentifier: String?
    ) -> ForceClickDecision {
        switch event {
        case .tapReset:
            phase = .idle
            return .passThrough

        case .leftMouseDown(let location, _):
            guard configuration.isEnabled,
                  !configuration.isBundleExcluded(frontmostBundleIdentifier)
            else {
                phase = .idle
                return .passThrough
            }
            phase = .pressed(
                origin: location,
                lastLocation: location,
                hasExceededDragTolerance: false,
                maxStageSeen: 1
            )
            return .passThrough

        case .leftMouseDragged(let location, _):
            switch phase {
            case .idle:
                return .passThrough

            case .pressed(let origin, _, let hasExceededDragTolerance, let maxStageSeen):
                let movedTooFar = hasExceededDragTolerance
                    || origin.distance(to: location) > configuration.dragTolerancePoints
                phase = .pressed(
                    origin: origin,
                    lastLocation: location,
                    hasExceededDragTolerance: movedTooFar,
                    maxStageSeen: maxStageSeen
                )
                return .passThrough

            case .forceClickArmed:
                return ForceClickDecision(consumeOriginalEvent: configuration.cancelLeftClick)
            }

        case .pressure(let stage, _, let location, _):
            switch phase {
            case .idle:
                return .passThrough

            case .pressed(let origin, let lastLocation, let hasExceededDragTolerance, let maxStageSeen):
                guard configuration.isEnabled,
                      !configuration.isBundleExcluded(frontmostBundleIdentifier)
                else {
                    return .passThrough
                }

                if stage >= 2 && maxStageSeen < 2 {
                    let movedTooFar = hasExceededDragTolerance
                        || origin.distance(to: location) > configuration.dragTolerancePoints
                        || origin.distance(to: lastLocation) > configuration.dragTolerancePoints

                    if movedTooFar {
                        phase = .pressed(
                            origin: origin,
                            lastLocation: location,
                            hasExceededDragTolerance: true,
                            maxStageSeen: stage
                        )
                        return .passThrough
                    }

                    let emitImmediately = configuration.triggerTiming == .onForceClick
                    phase = .forceClickArmed(
                        origin: origin,
                        triggerLocation: location,
                        emittedMiddleClick: emitImmediately
                    )

                    return ForceClickDecision(
                        consumeOriginalEvent: true,
                        emitMiddleClickAt: emitImmediately ? location : nil,
                        performHapticFeedback: emitImmediately && configuration.extraHapticFeedback
                    )
                }

                phase = .pressed(
                    origin: origin,
                    lastLocation: lastLocation,
                    hasExceededDragTolerance: hasExceededDragTolerance,
                    maxStageSeen: max(maxStageSeen, stage)
                )
                return .passThrough

            case .forceClickArmed:
                // Swallow remaining Stage 2 / release pressure events so Look Up / Quick Look cannot fire.
                return .consume
            }

        case .leftMouseUp:
            switch phase {
            case .idle, .pressed:
                phase = .idle
                return .passThrough

            case .forceClickArmed(_, let triggerLocation, let emittedMiddleClick):
                phase = .idle
                if !emittedMiddleClick {
                    return ForceClickDecision(
                        consumeOriginalEvent: configuration.cancelLeftClick,
                        emitMiddleClickAt: triggerLocation,
                        performHapticFeedback: configuration.extraHapticFeedback
                    )
                }
                return ForceClickDecision(consumeOriginalEvent: configuration.cancelLeftClick)
            }
        }
    }
}
