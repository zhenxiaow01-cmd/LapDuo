import CoreHaptics
import Foundation
import UIKit

enum HapticIntensityProfile: String, Codable, CaseIterable, Sendable {
    case off = "off"
    case light = "light"
    case crispMechanical = "crisp"
    case heavyTactile = "heavy"

    var title: String {
        switch self {
        case .off: return "关闭"
        case .light: return "轻柔"
        case .crispMechanical: return "清脆微动"
        case .heavyTactile: return "重段落轴"
        }
    }

    var gain: Float {
        switch self {
        case .off: return 0.0
        case .light: return 0.58
        case .crispMechanical: return 0.86
        case .heavyTactile: return 1.0
        }
    }
}

/// Synthesizes multi-stage CoreHaptics mechanical switch feedback for the lower foldable display:
/// - Force-Touch style two-stage press/release micro-switch clicks on the virtual trackpad
/// - Machined scroll-wheel ratchet ticks
/// - Tactile mechanical keyboard switch actuation
/// - Dual-pulse AI Macro confirmation
@MainActor
final class TapticEngineManager {
    static let shared = TapticEngineManager()

    var profile: HapticIntensityProfile = .crispMechanical

    private var engine: CHHapticEngine?
    private var supportsCoreHaptics = false
    private let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let selectionGen = UISelectionFeedbackGenerator()

    private init() {
        prepareEngine()
    }

    func prepareEngine() {
        rigidImpact.prepare()
        lightImpact.prepare()
        selectionGen.prepare()

        let caps = CHHapticEngine.capabilitiesForHardware()
        supportsCoreHaptics = caps.supportsHaptics
        guard supportsCoreHaptics else { return }

        do {
            let eng = try CHHapticEngine()
            eng.isAutoShutdownEnabled = true
            eng.resetHandler = { [weak self] in
                Task { @MainActor in
                    try? self?.engine?.start()
                }
            }
            try eng.start()
            self.engine = eng
        } catch {
            self.engine = nil
        }
    }

    func trackpadPressDown() {
        guard profile != .off else { return }
        if !playTransientPattern([(0.0, 0.94 * profile.gain, 0.96)]) {
            rigidImpact.impactOccurred(intensity: CGFloat(profile.gain))
        }
    }

    func trackpadReleaseUp() {
        guard profile != .off else { return }
        if !playTransientPattern([(0.0, 0.50 * profile.gain, 0.88)]) {
            lightImpact.impactOccurred(intensity: CGFloat(profile.gain * 0.7))
        }
    }

    func rightClickDetent() {
        guard profile != .off else { return }
        let g = profile.gain
        if !playTransientPattern([(0.0, 0.88 * g, 0.95), (0.036, 0.72 * g, 0.90)]) {
            rigidImpact.impactOccurred(intensity: CGFloat(g))
        }
    }

    func scrollWheelTick() {
        guard profile != .off else { return }
        let g = profile.gain
        if !playTransientPattern([(0.0, 0.44 * g, 0.98)]) {
            selectionGen.selectionChanged()
        }
    }

    func mechKeyPress(isModifier: Bool = false) {
        guard profile != .off else { return }
        let g = profile.gain
        let intensity: Float = isModifier ? 0.82 * g : 0.68 * g
        let sharpness: Float = isModifier ? 0.90 : 0.78
        if !playTransientPattern([(0.0, intensity, sharpness)]) {
            mediumImpact.impactOccurred(intensity: CGFloat(intensity))
        }
    }

    func aiMacroFire() {
        guard profile != .off else { return }
        let g = profile.gain
        if !playTransientPattern([(0.0, 0.95 * g, 0.95), (0.052, 0.76 * g, 0.72)]) {
            rigidImpact.impactOccurred(intensity: 1.0)
        }
    }

    private func playTransientPattern(_ pulses: [(delay: TimeInterval, intensity: Float, sharpness: Float)]) -> Bool {
        guard supportsCoreHaptics, let engine else { return false }
        do {
            try engine.start()
            let events = pulses.map { pulse in
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1.0, max(0.05, pulse.intensity))),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: min(1.0, max(0.05, pulse.sharpness)))
                    ],
                    relativeTime: pulse.delay
                )
            }
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            return false
        }
    }
}
