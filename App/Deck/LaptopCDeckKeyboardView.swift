import LapDuoCore
import SwiftUI

/// Authentic 5-Row MacBook / Ultrabook ANSI Staggered Chicklet Keyboard:
/// - Row 1: `Esc` + `1..0 - =` (with shifted secondary legends `!..+`, morphing in-place to `F1..F12` when `fn` is active) + `⌫`
/// - Row 2: `tab` + `Q..P [ ] \`
/// - Row 3: `中/语` (1-tap Chinese/Voice direct-inject) + `A..L ; '` + `⏎`
/// - Row 4: `⇧ shift` + `Z..M , . /` + `↑` + `del`
/// - Row 5: `fn` `ctrl` `win` `alt` + wide blank MacBook Spacebar + `alt` + `←` `↓` `→`
struct LaptopCDeckKeyboardView: View {
    @ObservedObject var session: RemoteSessionClient
    @Binding var showDictationOverlay: Bool

    @State private var activeModifiers: Set<RemoteKeyModifier> = []
    @State private var fnActive: Bool = false

    private struct KeySpec: Identifiable {
        let id: String
        let primary: String
        let shifted: String?
        let sendKey: String
        let shiftedSendKey: String?
        let units: CGFloat
        let kind: KeyKind

        enum KeyKind {
            case alpha
            case dualSymbol
            case action
            case modifier(RemoteKeyModifier)
            case fnToggle
            case dictationToggle
            case space
        }
    }

    private var row1Specs: [KeySpec] {
        if fnActive {
            return [
                KeySpec(id: "esc", primary: "esc", shifted: nil, sendKey: "esc", shiftedSendKey: nil, units: 1.15, kind: .action),
                KeySpec(id: "f1", primary: "F1", shifted: nil, sendKey: "f1", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f2", primary: "F2", shifted: nil, sendKey: "f2", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f3", primary: "F3", shifted: nil, sendKey: "f3", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f4", primary: "F4", shifted: nil, sendKey: "f4", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f5", primary: "F5", shifted: nil, sendKey: "f5", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f6", primary: "F6", shifted: nil, sendKey: "f6", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f7", primary: "F7", shifted: nil, sendKey: "f7", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f8", primary: "F8", shifted: nil, sendKey: "f8", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f9", primary: "F9", shifted: nil, sendKey: "f9", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f10", primary: "F10", shifted: nil, sendKey: "f10", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f11", primary: "F11", shifted: nil, sendKey: "f11", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "f12", primary: "F12", shifted: nil, sendKey: "f12", shiftedSendKey: nil, units: 1.0, kind: .action),
                KeySpec(id: "del_fn", primary: "del", shifted: nil, sendKey: "delete", shiftedSendKey: nil, units: 1.35, kind: .action)
            ]
        }
        return [
            KeySpec(id: "esc", primary: "esc", shifted: "`", sendKey: "esc", shiftedSendKey: "~", units: 1.15, kind: .action),
            KeySpec(id: "1", primary: "1", shifted: "!", sendKey: "1", shiftedSendKey: "!", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "2", primary: "2", shifted: "@", sendKey: "2", shiftedSendKey: "@", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "3", primary: "3", shifted: "#", sendKey: "3", shiftedSendKey: "#", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "4", primary: "4", shifted: "$", sendKey: "4", shiftedSendKey: "$", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "5", primary: "5", shifted: "%", sendKey: "5", shiftedSendKey: "%", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "6", primary: "6", shifted: "^", sendKey: "6", shiftedSendKey: "^", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "7", primary: "7", shifted: "&", sendKey: "7", shiftedSendKey: "&", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "8", primary: "8", shifted: "*", sendKey: "8", shiftedSendKey: "*", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "9", primary: "9", shifted: "(", sendKey: "9", shiftedSendKey: "(", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "0", primary: "0", shifted: ")", sendKey: "0", shiftedSendKey: ")", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "-", primary: "-", shifted: "_", sendKey: "-", shiftedSendKey: "_", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "=", primary: "=", shifted: "+", sendKey: "=", shiftedSendKey: "+", units: 1.0, kind: .dualSymbol),
            KeySpec(id: "bksp", primary: "⌫", shifted: nil, sendKey: "backspace", shiftedSendKey: nil, units: 1.35, kind: .action)
        ]
    }

    private let row2Specs: [KeySpec] = [
        KeySpec(id: "tab", primary: "tab", shifted: nil, sendKey: "tab", shiftedSendKey: nil, units: 1.4, kind: .action),
        KeySpec(id: "q", primary: "Q", shifted: nil, sendKey: "q", shiftedSendKey: "Q", units: 1.0, kind: .alpha),
        KeySpec(id: "w", primary: "W", shifted: nil, sendKey: "w", shiftedSendKey: "W", units: 1.0, kind: .alpha),
        KeySpec(id: "e", primary: "E", shifted: nil, sendKey: "e", shiftedSendKey: "E", units: 1.0, kind: .alpha),
        KeySpec(id: "r", primary: "R", shifted: nil, sendKey: "r", shiftedSendKey: "R", units: 1.0, kind: .alpha),
        KeySpec(id: "t", primary: "T", shifted: nil, sendKey: "t", shiftedSendKey: "T", units: 1.0, kind: .alpha),
        KeySpec(id: "y", primary: "Y", shifted: nil, sendKey: "y", shiftedSendKey: "Y", units: 1.0, kind: .alpha),
        KeySpec(id: "u", primary: "U", shifted: nil, sendKey: "u", shiftedSendKey: "U", units: 1.0, kind: .alpha),
        KeySpec(id: "i", primary: "I", shifted: nil, sendKey: "i", shiftedSendKey: "I", units: 1.0, kind: .alpha),
        KeySpec(id: "o", primary: "O", shifted: nil, sendKey: "o", shiftedSendKey: "O", units: 1.0, kind: .alpha),
        KeySpec(id: "p", primary: "P", shifted: nil, sendKey: "p", shiftedSendKey: "P", units: 1.0, kind: .alpha),
        KeySpec(id: "[", primary: "[", shifted: "{", sendKey: "[", shiftedSendKey: "{", units: 1.0, kind: .dualSymbol),
        KeySpec(id: "]", primary: "]", shifted: "}", sendKey: "]", shiftedSendKey: "}", units: 1.0, kind: .dualSymbol),
        KeySpec(id: "\\", primary: "\\", shifted: "|", sendKey: "\\", shiftedSendKey: "|", units: 1.1, kind: .dualSymbol)
    ]

    private let row3Specs: [KeySpec] = [
        KeySpec(id: "ime", primary: "中/语", shifted: nil, sendKey: "", shiftedSendKey: nil, units: 1.65, kind: .dictationToggle),
        KeySpec(id: "a", primary: "A", shifted: nil, sendKey: "a", shiftedSendKey: "A", units: 1.0, kind: .alpha),
        KeySpec(id: "s", primary: "S", shifted: nil, sendKey: "s", shiftedSendKey: "S", units: 1.0, kind: .alpha),
        KeySpec(id: "d", primary: "D", shifted: nil, sendKey: "d", shiftedSendKey: "D", units: 1.0, kind: .alpha),
        KeySpec(id: "f", primary: "F", shifted: nil, sendKey: "f", shiftedSendKey: "F", units: 1.0, kind: .alpha),
        KeySpec(id: "g", primary: "G", shifted: nil, sendKey: "g", shiftedSendKey: "G", units: 1.0, kind: .alpha),
        KeySpec(id: "h", primary: "H", shifted: nil, sendKey: "h", shiftedSendKey: "H", units: 1.0, kind: .alpha),
        KeySpec(id: "j", primary: "J", shifted: nil, sendKey: "j", shiftedSendKey: "J", units: 1.0, kind: .alpha),
        KeySpec(id: "k", primary: "K", shifted: nil, sendKey: "k", shiftedSendKey: "K", units: 1.0, kind: .alpha),
        KeySpec(id: "l", primary: "L", shifted: nil, sendKey: "l", shiftedSendKey: "L", units: 1.0, kind: .alpha),
        KeySpec(id: ";", primary: ";", shifted: ":", sendKey: ";", shiftedSendKey: ":", units: 1.0, kind: .dualSymbol),
        KeySpec(id: "'", primary: "'", shifted: "\"", sendKey: "'", shiftedSendKey: "\"", units: 1.0, kind: .dualSymbol),
        KeySpec(id: "enter", primary: "⏎", shifted: nil, sendKey: "enter", shiftedSendKey: nil, units: 1.85, kind: .action)
    ]

    private let row4Specs: [KeySpec] = [
        KeySpec(id: "lshift", primary: "⇧", shifted: nil, sendKey: "", shiftedSendKey: nil, units: 1.95, kind: .modifier(.shift)),
        KeySpec(id: "z", primary: "Z", shifted: nil, sendKey: "z", shiftedSendKey: "Z", units: 1.0, kind: .alpha),
        KeySpec(id: "x", primary: "X", shifted: nil, sendKey: "x", shiftedSendKey: "X", units: 1.0, kind: .alpha),
        KeySpec(id: "c", primary: "C", shifted: nil, sendKey: "c", shiftedSendKey: "C", units: 1.0, kind: .alpha),
        KeySpec(id: "v", primary: "V", shifted: nil, sendKey: "v", shiftedSendKey: "V", units: 1.0, kind: .alpha),
        KeySpec(id: "b", primary: "B", shifted: nil, sendKey: "b", shiftedSendKey: "B", units: 1.0, kind: .alpha),
        KeySpec(id: "n", primary: "N", shifted: nil, sendKey: "n", shiftedSendKey: "N", units: 1.0, kind: .alpha),
        KeySpec(id: "m", primary: "M", shifted: nil, sendKey: "m", shiftedSendKey: "M", units: 1.0, kind: .alpha),
        KeySpec(id: ",", primary: ",", shifted: "<", sendKey: ",", shiftedSendKey: "<", units: 1.0, kind: .dualSymbol),
        KeySpec(id: ".", primary: ".", shifted: ">", sendKey: ".", shiftedSendKey: ">", units: 1.0, kind: .dualSymbol),
        KeySpec(id: "/", primary: "/", shifted: "?", sendKey: "/", shiftedSendKey: "?", units: 1.0, kind: .dualSymbol),
        KeySpec(id: "up", primary: "↑", shifted: nil, sendKey: "up", shiftedSendKey: nil, units: 1.05, kind: .action),
        KeySpec(id: "del", primary: "del", shifted: nil, sendKey: "delete", shiftedSendKey: nil, units: 1.25, kind: .action)
    ]

    private let row5Specs: [KeySpec] = [
        KeySpec(id: "fn", primary: "fn", shifted: nil, sendKey: "", shiftedSendKey: nil, units: 1.05, kind: .fnToggle),
        KeySpec(id: "ctrl", primary: "ctrl", shifted: nil, sendKey: "", shiftedSendKey: nil, units: 1.15, kind: .modifier(.ctrl)),
        KeySpec(id: "win", primary: "win", shifted: nil, sendKey: "", shiftedSendKey: nil, units: 1.05, kind: .modifier(.win)),
        KeySpec(id: "lalt", primary: "alt", shifted: nil, sendKey: "", shiftedSendKey: nil, units: 1.15, kind: .modifier(.alt)),
        KeySpec(id: "space", primary: "", shifted: nil, sendKey: "space", shiftedSendKey: nil, units: 5.5, kind: .space),
        KeySpec(id: "ralt", primary: "alt", shifted: nil, sendKey: "", shiftedSendKey: nil, units: 1.05, kind: .modifier(.alt)),
        KeySpec(id: "left", primary: "←", shifted: nil, sendKey: "left", shiftedSendKey: nil, units: 1.05, kind: .action),
        KeySpec(id: "down", primary: "↓", shifted: nil, sendKey: "down", shiftedSendKey: nil, units: 1.05, kind: .action),
        KeySpec(id: "right", primary: "→", shifted: nil, sendKey: "right", shiftedSendKey: nil, units: 1.05, kind: .action)
    ]

    var body: some View {
        VStack(spacing: 3) {
            laptopRow(row1Specs)
            laptopRow(row2Specs)
            laptopRow(row3Specs)
            laptopRow(row4Specs)
            laptopRow(row5Specs)
        }
        .padding(4)
        .background(
            // Pure neutral graphite recessed keyboard well (#101012)
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(red: 0.063, green: 0.063, blue: 0.071))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.8)
                )
        )
    }

    private func laptopRow(_ specs: [KeySpec]) -> some View {
        GeometryReader { geo in
            let gap: CGFloat = 2.5
            let totalGaps = gap * CGFloat(max(0, specs.count - 1))
            let totalUnits = specs.reduce(CGFloat(0)) { $0 + $1.units }
            let availW = max(1, geo.size.width - totalGaps)

            HStack(spacing: gap) {
                ForEach(specs) { spec in
                    let w = floor((availW * (spec.units / totalUnits)) * 10) / 10
                    keycapButton(spec)
                        .frame(width: max(12, w), height: geo.size.height)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private func keycapButton(_ spec: KeySpec) -> some View {
        let isShifted = activeModifiers.contains(.shift)
        let isHighlighted = isKeyHighlighted(spec)

        Button {
            handleKeyPress(spec)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(keycapFill(spec: spec, highlighted: isHighlighted))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .strokeBorder(Color.white.opacity(isHighlighted ? 0.25 : 0.07), lineWidth: 0.6)
                    )

                switch spec.kind {
                case .dualSymbol:
                    if let sec = spec.shifted {
                        ZStack {
                            Text(sec)
                                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(isShifted ? LapDuoTheme.amber : LapDuoTheme.textMuted)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .padding(.top, 2)
                                .padding(.trailing, 3.5)

                            Text(isShifted ? sec : spec.primary)
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(LapDuoTheme.textPrimary)
                                .offset(y: 2)
                        }
                    }

                case .alpha:
                    VStack(spacing: 1) {
                        Text(isShifted ? spec.primary.uppercased() : spec.primary)
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                            .foregroundStyle(LapDuoTheme.textPrimary)
                        // Subtle homing tactile bar on F and J keys
                        if spec.id == "f" || spec.id == "j" {
                            Capsule()
                                .fill(Color.white.opacity(0.32))
                                .frame(width: 7, height: 1.2)
                        }
                    }

                case .modifier, .fnToggle:
                    ZStack {
                        if isHighlighted {
                            Circle()
                                .fill(Color.black)
                                .frame(width: 3.8, height: 3.8)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .padding(3.5)
                        }
                        Text(spec.primary)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(isHighlighted ? Color.black : LapDuoTheme.textSecondary)
                    }

                case .dictationToggle:
                    HStack(spacing: 2) {
                        Circle()
                            .fill(showDictationOverlay ? Color.black : LapDuoTheme.cyan)
                            .frame(width: 4, height: 4)
                        Text(spec.primary)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(showDictationOverlay ? Color.black : LapDuoTheme.textPrimary)
                    }

                case .space:
                    // Clean blank MacBook Spacebar
                    EmptyView()

                case .action:
                    Text(spec.primary)
                        .font(.system(size: spec.primary.count == 1 ? 12.5 : 10, weight: .medium, design: .rounded))
                        .foregroundStyle(spec.id == "enter" ? LapDuoTheme.amber : LapDuoTheme.textSecondary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func isKeyHighlighted(_ spec: KeySpec) -> Bool {
        switch spec.kind {
        case .modifier(let mod):
            return activeModifiers.contains(mod)
        case .fnToggle:
            return fnActive
        case .dictationToggle:
            return showDictationOverlay
        default:
            return false
        }
    }

    private func keycapFill(spec: KeySpec, highlighted: Bool) -> Color {
        if highlighted {
            if case .dictationToggle = spec.kind {
                return LapDuoTheme.cyan
            }
            return LapDuoTheme.amber
        }
        return Color(red: 0.092, green: 0.098, blue: 0.114)
    }

    private func handleKeyPress(_ spec: KeySpec) {
        switch spec.kind {
        case .modifier(let mod):
            TapticEngineManager.shared.mechKeyPress(isModifier: true)
            if activeModifiers.contains(mod) {
                activeModifiers.remove(mod)
            } else {
                activeModifiers.insert(mod)
            }

        case .fnToggle:
            TapticEngineManager.shared.mechKeyPress(isModifier: true)
            fnActive.toggle()

        case .dictationToggle:
            TapticEngineManager.shared.mechKeyPress(isModifier: true)
            showDictationOverlay.toggle()

        case .alpha, .dualSymbol, .action, .space:
            TapticEngineManager.shared.mechKeyPress()
            var mods = activeModifiers
            let keyToSend: String
            if mods.contains(.shift), let shifted = spec.shiftedSendKey {
                keyToSend = shifted
                // Shifted symbol itself encodes shift on host `_resolve_vk`, so remove redundant shift for symbol keys
                if case .dualSymbol = spec.kind {
                    mods.remove(.shift)
                }
            } else {
                keyToSend = spec.sendKey
            }
            session.sendKey(key: keyToSend, modifiers: Array(mods))
            if !activeModifiers.isEmpty {
                activeModifiers.removeAll()
            }
            if fnActive, spec.id.hasPrefix("f") {
                fnActive = false
            }
        }
    }
}
