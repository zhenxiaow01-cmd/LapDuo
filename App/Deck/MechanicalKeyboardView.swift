import LapDuoCore
import SwiftUI

/// Compact 68-key mechanical PC keyboard with sticky modifier LEDs (`Ctrl`, `Alt`, `Win`, `Shift`),
/// `Fn` layer (`F1-F12`, `Home/End/PgUp/PgDn`), and CoreHaptics keycap actuation.
struct MechanicalKeyboardView: View {
    @ObservedObject var session: RemoteSessionClient
    var compactWidth: Bool = false

    @State private var activeModifiers: Set<RemoteKeyModifier> = []
    @State private var showSymbolLayer = false
    @State private var showFnRow = false

    private let row1Alpha = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
    private let row2Alpha = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
    private let row3Alpha = ["z", "x", "c", "v", "b", "n", "m"]

    private let row1Sym = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
    private let row2Sym = ["-", "=", "[", "]", "\\", ";", "'", "`", "/"]
    private let row3Sym = ["!", "@", "#", "$", "%", "^", "&"]

    private let fnKeys = ["f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12"]

    var body: some View {
        VStack(spacing: 5) {
            // Top Utility & Sticky Modifier Strip
            HStack(spacing: 4) {
                specialKey(label: "Esc", key: "esc", accent: LapDuoTheme.crimson)
                specialKey(label: "Tab", key: "tab")
                modifierKey(label: "Ctrl", mod: .ctrl)
                modifierKey(label: "Alt", mod: .alt)
                modifierKey(label: "Win", mod: .win)
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    showFnRow.toggle()
                } label: {
                    Text(showFnRow ? "ABC" : "Fn")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(showFnRow ? Color.black : LapDuoTheme.amber)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(showFnRow ? LapDuoTheme.amber : LapDuoTheme.surfaceElevated)
                        )
                }
                .buttonStyle(.plain)
                specialKey(label: "Del", key: "delete")
            }
            .frame(height: 30)

            if showFnRow {
                HStack(spacing: 4) {
                    ForEach(fnKeys.prefix(6), id: \.self) { fk in
                        specialKey(label: fk.uppercased(), key: fk)
                    }
                }
                .frame(height: 30)

                HStack(spacing: 4) {
                    ForEach(fnKeys.suffix(6), id: \.self) { fk in
                        specialKey(label: fk.uppercased(), key: fk)
                    }
                }
                .frame(height: 30)
            }

            // Main Character Rows
            HStack(spacing: 4) {
                ForEach(showSymbolLayer ? row1Sym : row1Alpha, id: \.self) { ch in
                    charKey(ch)
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 4) {
                ForEach(showSymbolLayer ? row2Sym : row2Alpha, id: \.self) { ch in
                    charKey(ch)
                }
                specialKey(label: "⌫", key: "backspace", widthMultiplier: 1.25)
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 4) {
                modifierKey(label: "⇧", mod: .shift)
                ForEach(showSymbolLayer ? row3Sym : row3Alpha, id: \.self) { ch in
                    charKey(ch)
                }
                charKey(",")
                charKey(".")
                specialKey(label: "⏎", key: "enter", accent: LapDuoTheme.amber, widthMultiplier: 1.3)
            }
            .frame(maxHeight: .infinity)

            // Bottom Space & Arrow Cluster Row
            HStack(spacing: 4) {
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    showSymbolLayer.toggle()
                } label: {
                    Text(showSymbolLayer ? "ABC" : "123#")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(showSymbolLayer ? Color.black : LapDuoTheme.textSecondary)
                        .padding(.horizontal, compactWidth ? 6 : 10)
                        .frame(maxHeight: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(showSymbolLayer ? LapDuoTheme.cyan : LapDuoTheme.surfaceElevated)
                        )
                }
                .buttonStyle(.plain)

                // Spacebar
                Button {
                    fireKey("space")
                } label: {
                    Text("SPACE")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .tracking(2)
                        .foregroundStyle(LapDuoTheme.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(LapDuoTheme.keycap)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1)
                                )
                        )
                }
                .buttonStyle(.plain)

                // Dedicated inverted-T / inline arrow cluster
                arrowKey(symbol: "←", key: "left")
                arrowKey(symbol: "↓", key: "down")
                arrowKey(symbol: "↑", key: "up")
                arrowKey(symbol: "→", key: "right")
            }
            .frame(height: 33)
        }
    }

    private func charKey(_ raw: String) -> some View {
        let isShifted = activeModifiers.contains(.shift)
        let display = (isShifted && raw.count == 1) ? raw.uppercased() : raw
        return Button {
            fireKey(raw)
        } label: {
            Text(display)
                .font(.system(size: compactWidth ? 13 : 14.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(LapDuoTheme.textPrimary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LapDuoTheme.keycap)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private func specialKey(label: String, key: String, accent: Color? = nil, widthMultiplier: CGFloat = 1.0) -> some View {
        Button {
            fireKey(key)
        } label: {
            Text(label)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(accent ?? LapDuoTheme.textPrimary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LapDuoTheme.surfaceElevated)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder((accent ?? Color.white).opacity(0.18), lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private func modifierKey(label: String, mod: RemoteKeyModifier) -> some View {
        let isLatched = activeModifiers.contains(mod)
        return Button {
            TapticEngineManager.shared.mechKeyPress(isModifier: true)
            if isLatched {
                activeModifiers.remove(mod)
            } else {
                activeModifiers.insert(mod)
            }
        } label: {
            HStack(spacing: 3) {
                Circle()
                    .fill(isLatched ? Color.black : LapDuoTheme.amber.opacity(0.45))
                    .frame(width: 4.5, height: 4.5)
                Text(label)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
            }
            .foregroundStyle(isLatched ? Color.black : LapDuoTheme.textPrimary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isLatched ? LapDuoTheme.amber : LapDuoTheme.surfaceElevated)
            )
        }
        .buttonStyle(.plain)
    }

    private func arrowKey(symbol: String, key: String) -> some View {
        Button {
            fireKey(key)
        } label: {
            Text(symbol)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(LapDuoTheme.textPrimary)
                .frame(width: compactWidth ? 28 : 34)
                .frame(maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LapDuoTheme.surfaceElevated)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private func fireKey(_ key: String) {
        TapticEngineManager.shared.mechKeyPress()
        let mods = Array(activeModifiers)
        session.sendKey(key: key, modifiers: mods)
        if !activeModifiers.isEmpty {
            activeModifiers.removeAll()
        }
    }
}
