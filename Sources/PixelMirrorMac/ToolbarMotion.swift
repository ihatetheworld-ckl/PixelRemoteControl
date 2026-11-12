import Foundation

/// Analytic critically damped motion. Retargeting preserves both position and velocity,
/// so a pointer leaving halfway through a reveal never restarts or jumps the shell.
public struct ToolbarMotion {
    public private(set) var position: Double = 0
    public private(set) var velocity: Double = 0
    public private(set) var target: Double = 0

    public init() {}

    public var isSettled: Bool {
        abs(position - target) < 0.0005 && abs(velocity) < 0.008
    }

    public mutating func setExpanded(_ expanded: Bool) {
        target = expanded ? 1 : 0
    }

    public mutating func finish() {
        position = target
        velocity = 0
    }

    public mutating func advance(by elapsed: Double) {
        guard elapsed.isFinite, elapsed > 0 else { return }
        let frequency: Double = target == 1 ? 23 : 26
        let offset = position - target
        let coefficient = velocity + frequency * offset
        let decay = exp(-frequency * elapsed)
        position = target + (offset + coefficient * elapsed) * decay
        velocity = (velocity - frequency * coefficient * elapsed) * decay
        if isSettled { finish() }
    }
}
