import CoreGraphics
import Foundation

/// Velocity-sensitive trackpad acceleration & scroll-wheel haptic ratchet kinematics.
public struct TrackpadKinematics: Equatable, Sendable {
    public var sensitivity: Double
    public var scrollStepPoints: Double
    public var leftEdgeSystemGuardPoints: CGFloat

    public init(
        sensitivity: Double = 1.0,
        scrollStepPoints: Double = 14.0,
        leftEdgeSystemGuardPoints: CGFloat = 24.0
    ) {
        self.sensitivity = max(0.3, min(3.0, sensitivity))
        self.scrollStepPoints = max(6.0, scrollStepPoints)
        self.leftEdgeSystemGuardPoints = max(0, leftEdgeSystemGuardPoints)
    }

    /// Returns true if a touch begins inside the iOS left-edge back-swipe zone and should be guarded.
    public func isInsideLeftEdgeGuard(startX: CGFloat) -> Bool {
        startX < leftEdgeSystemGuardPoints
    }

    /// Applies a smooth ballistic pointer curve:
    /// - Slow precision movement (< 75 pt/s): ~1.05x gain for pixel-accurate IDE button targeting.
    /// - Medium movement (75...650 pt/s): smooth S-curve ramp.
    /// - Fast flick (> 650 pt/s): up to 3.4x gain so a single thumb swipe crosses a 2K desktop.
    public func acceleratedDelta(rawDX: CGFloat, rawDY: CGFloat, dtSeconds: Double) -> CGVector {
        let dt = max(0.004, min(0.1, dtSeconds))
        let distance = hypot(Double(rawDX), Double(rawDY))
        guard distance > 0.01 else { return .zero }

        let speed = distance / dt // points per second
        let baseGain: Double
        if speed < 75.0 {
            baseGain = 1.05
        } else if speed < 650.0 {
            let t = (speed - 75.0) / (650.0 - 75.0)
            let smooth = t * t * (3.0 - 2.0 * t)
            baseGain = 1.05 + smooth * 2.35
        } else {
            baseGain = 3.40
        }

        let gain = baseGain * sensitivity
        return CGVector(dx: Double(rawDX) * gain, dy: Double(rawDY) * gain)
    }
}

/// Accumulates continuous scroll drag distance and emits discrete mechanical wheel ticks
/// so `TapticEngineManager` can fire a crisp ratchet pulse on every detent.
public struct ScrollRatchetAccumulator: Equatable, Sendable {
    public let stepPoints: Double
    private(set) public var remainderY: Double = 0
    private(set) public var remainderX: Double = 0

    public init(stepPoints: Double = 14.0) {
        self.stepPoints = max(5.0, stepPoints)
    }

    public mutating func reset() {
        remainderX = 0
        remainderY = 0
    }

    /// Feeds raw drag delta (in UI points) and returns `(ticksX, ticksY)` discrete wheel detents crossed.
    public mutating func consume(dx: CGFloat, dy: CGFloat) -> (ticksX: Int, ticksY: Int) {
        remainderX += Double(dx)
        remainderY += Double(dy)

        let tx = Int((remainderX / stepPoints).rounded(.towardZero))
        let ty = Int((remainderY / stepPoints).rounded(.towardZero))

        if tx != 0 {
            remainderX -= Double(tx) * stepPoints
        }
        if ty != 0 {
            remainderY -= Double(ty) * stepPoints
        }
        return (tx, ty)
    }
}
