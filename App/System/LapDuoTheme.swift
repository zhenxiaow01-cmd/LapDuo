import SwiftUI

/// Centralized CNC anodized dark-titanium palette.
/// Every property is an explicit `Color` to guarantee type-safe ternary expressions on Xcode 27.
enum LapDuoTheme {
    static let canvasBg = Color(red: 0.045, green: 0.049, blue: 0.058)
    static let deckBg = Color(red: 0.072, green: 0.078, blue: 0.092)
    static let surface = Color(red: 0.110, green: 0.118, blue: 0.138)
    static let surfaceElevated = Color(red: 0.152, green: 0.164, blue: 0.190)
    static let keycap = Color(red: 0.132, green: 0.142, blue: 0.166)
    static let keycapPressed = Color(red: 0.220, green: 0.236, blue: 0.272)
    static let trackpadSurface = Color(red: 0.088, green: 0.095, blue: 0.112)
    static let borderSubtle = Color.white.opacity(0.09)
    static let borderStrong = Color.white.opacity(0.18)

    static let textPrimary = Color(red: 0.95, green: 0.96, blue: 0.98)
    static let textSecondary = Color(red: 0.62, green: 0.66, blue: 0.73)
    static let textMuted = Color(red: 0.42, green: 0.46, blue: 0.53)

    static let amber = Color(red: 1.00, green: 0.54, blue: 0.00)
    static let cyan = Color(red: 0.22, green: 0.74, blue: 0.97)
    static let emerald = Color(red: 0.13, green: 0.77, blue: 0.37)
    static let crimson = Color(red: 0.96, green: 0.25, blue: 0.37)

    static func color(fromHex hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&value), cleaned.count == 6 else {
            return amber
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
