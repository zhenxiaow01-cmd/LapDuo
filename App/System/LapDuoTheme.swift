import SwiftUI

/// Centralized Dual-Register Design System for 折本 LapDuo 2.0 (aligned with UI Notes real-product palettes):
/// - **Studio Porcelain Register** (Idle / Launch / Half-Sheet): Warm alabaster `#E8E9E4 → #F3F4EF` canvas,
///   pure `#FFFFFF` sculpted controls, deep charcoal `#1B1D1C` primary anchor, and <= 1% emerald `#10C59B` live beacon.
/// - **Neutral Graphite Workstation Register** (Active Remote Control / Half-Fold Sleep / C-Deck):
///   Pure zero-hue graphite `#111214 → #1D1D1E → #252528` (inspired by Lingguang Dark / Xiaomi Auto), zero neon glare.
/// Every property is an explicit `Color` to guarantee type-safe ternary expressions on Xcode 27.
enum LapDuoTheme {
    // MARK: - Studio Porcelain Light Register (Launch & Control Hub)
    static let porcelainTop = Color(red: 0.910, green: 0.914, blue: 0.894)      // #E8E9E4
    static let porcelainMid = Color(red: 0.933, green: 0.937, blue: 0.914)      // #EEEFE9
    static let porcelainBot = Color(red: 0.953, green: 0.957, blue: 0.937)      // #F3F4EF
    static let porcelainCard = Color.white
    static let porcelainSubCard = Color(red: 0.957, green: 0.957, blue: 0.941)  // #F4F4F0
    static let porcelainInk = Color(red: 0.106, green: 0.114, blue: 0.110)      // #1B1D1C
    static let porcelainSoft = Color(red: 0.416, green: 0.427, blue: 0.412)     // #6A6D69
    static let porcelainMuted = Color(red: 0.576, green: 0.588, blue: 0.569)    // #939691
    static let porcelainLine = Color(red: 0.106, green: 0.114, blue: 0.110).opacity(0.08)
    static let porcelainLineStrong = Color(red: 0.106, green: 0.114, blue: 0.110).opacity(0.16)
    static let porcelainShadow = Color(red: 0.094, green: 0.110, blue: 0.102).opacity(0.08)

    // MARK: - Neutral Graphite Dark Workstation Register (Remote Session & C-Deck)
    static let canvasBg = Color(red: 0.067, green: 0.071, blue: 0.078)          // #111214
    static let deckBg = Color(red: 0.102, green: 0.102, blue: 0.110)            // #1A1A1C
    static let surface = Color(red: 0.114, green: 0.114, blue: 0.118)           // #1D1D1E
    static let surfaceElevated = Color(red: 0.157, green: 0.157, blue: 0.165)   // #28282A
    static let keycap = Color(red: 0.145, green: 0.145, blue: 0.157)            // #252528
    static let keycapPressed = Color(red: 0.220, green: 0.224, blue: 0.239)     // #38393D
    static let trackpadSurface = Color(red: 0.125, green: 0.125, blue: 0.137)   // #202023
    static let borderSubtle = Color.white.opacity(0.08)
    static let borderStrong = Color.white.opacity(0.18)

    static let textPrimary = Color(red: 0.945, green: 0.953, blue: 0.961)       // #F1F3F5
    static let textSecondary = Color(red: 0.635, green: 0.651, blue: 0.675)     // #A2A6AC
    static let textMuted = Color(red: 0.451, green: 0.467, blue: 0.490)         // #73777D

    // MARK: - Restraint Semantic Accents (<= 1% coverage)
    static let emerald = Color(red: 0.063, green: 0.773, blue: 0.608)           // #10C59B (WorkBuddy emerald-mint)
    static let emeraldDeep = Color(red: 0.047, green: 0.651, blue: 0.510)       // #0CA682 (Readable emerald on porcelain)
    static let amber = Color(red: 0.063, green: 0.773, blue: 0.608)             // Unified calm accent for existing refs
    static let warmSignal = Color(red: 0.953, green: 0.620, blue: 0.302)        // Subtle warm highlight when explicitly needed
    static let cyan = Color(red: 0.212, green: 0.729, blue: 0.737)              // #36BABC (Mineral cyan)
    static let crimson = Color(red: 0.902, green: 0.278, blue: 0.341)

    static func color(fromHex hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&value), cleaned.count == 6 else {
            return emerald
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
