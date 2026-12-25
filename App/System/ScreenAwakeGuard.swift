import Foundation
import UIKit

/// Reference-counted screen awake guard so half-folded Laptop Mode never auto-locks during an active remote session.
@MainActor
final class ScreenAwakeGuard {
    static let shared = ScreenAwakeGuard()

    private var activeTokens: Set<String> = []

    private init() {}

    func acquire(token: String) {
        activeTokens.insert(token)
        UIApplication.shared.isIdleTimerDisabled = !activeTokens.isEmpty
    }

    func release(token: String) {
        activeTokens.remove(token)
        UIApplication.shared.isIdleTimerDisabled = !activeTokens.isEmpty
    }
}
