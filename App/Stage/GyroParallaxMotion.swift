import Combine
import CoreMotion
import SwiftUI

/// Subtle damped CoreMotion gyroscope parallax driver so tilting the iPhone Duo
/// makes the photorealistic laptop gently catch 3D studio depth and glass sheen.
@MainActor
final class GyroParallaxMotion: ObservableObject {
    @Published var pitchDegrees: Double = 0
    @Published var rollDegrees: Double = 0

    private let manager = CMMotionManager()
    private var isRunning = false
    private var basePitch: Double?
    private var baseRoll: Double?

    func start() {
        guard !isRunning, manager.isDeviceMotionAvailable else { return }
        isRunning = true
        basePitch = nil
        baseRoll = nil
        manager.deviceMotionUpdateInterval = 1.0 / 45.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let att = motion?.attitude else { return }
            if self.basePitch == nil {
                self.basePitch = att.pitch
                self.baseRoll = att.roll
            }
            let dp = (att.pitch - (self.basePitch ?? 0)) * (180.0 / .pi)
            let dr = (att.roll - (self.baseRoll ?? 0)) * (180.0 / .pi)
            let clampedP = max(-5.5, min(5.5, dp * 0.28))
            let clampedR = max(-7.0, min(7.0, dr * 0.32))
            self.pitchDegrees = self.pitchDegrees * 0.82 + clampedP * 0.18
            self.rollDegrees = self.rollDegrees * 0.82 + clampedR * 0.18
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        manager.stopDeviceMotionUpdates()
        pitchDegrees = 0
        rollDegrees = 0
    }
}
