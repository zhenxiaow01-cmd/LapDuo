import LapDuoCore
import SwiftUI

/// Translucent Floating Mini Virtual Keyboard Overlay for Full-Screen & Outer Cover Display:
/// - Floats cleanly OVER the remote desktop with ZERO screen resizing (desktop stays 100% full size!).
/// - Supports 1-tap Top / Bottom docking (`移至顶部` / `移至底部`) so typing into bottom chat boxes (WeChat, Antigravity, Gemini)
///   is never blocked!
/// - Built-in compact QWERTY / 123-Symbol keys + modifier row (`Esc` `Tab` `Ctrl` `Alt` `Win` arrows)
///   + 1-tap iOS System Chinese / Voice direct-inject bar (`中/语`).
struct FloatingMiniKeyboardOverlay: View {
    @ObservedObject var session: RemoteSessionClient
    @Binding var isPresented: Bool
    @Binding var dockedAtTop: Bool

    @State private var activeModifiers: Set<RemoteKeyModifier> = []
    @State private var isSymbolPage: Bool = false
    @State private var showChineseBar: Bool = false
    @State private var chineseDraft: String = ""
    @FocusState private var isChineseFieldFocused: Bool

    private let alphaRow1 = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
    private let alphaRow2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
    private let alphaRow3 = ["z", "x", "c", "v", "b", "n", "m"]

    private let symRow1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
    private let symRow2 = ["-", "/", ":", ";", "(", ")", "[", "]", "@", "\""]
    private let symRow3 = [".", ",", "?", "!", "'", "_", "\\", "=", "+"]

    var body: some View {
        VStack(spacing: 5) {
            // 1. Header Control Bar: Mode Tabs + Dock Flip (Top/Bottom) + Close
            HStack(spacing: 6) {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(width: 28, height: 3.5)

                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showChineseBar.toggle()
                        isChineseFieldFocused = showChineseBar
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showChineseBar ? "keyboard" : "mic.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(showChineseBar ? "切小键盘" : "中文/语音")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(showChineseBar ? Color.black : LapDuoTheme.cyan)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        Capsule()
                            .fill(showChineseBar ? LapDuoTheme.cyan : LapDuoTheme.cyan.opacity(0.16))
                    )
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: false)
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                        dockedAtTop.toggle()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: dockedAtTop ? "arrow.down.to.line" : "arrow.up.to.line")
                            .font(.system(size: 10, weight: .semibold))
                        Text(dockedAtTop ? "放底部" : "放顶部")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(LapDuoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)

                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: false)
                    isChineseFieldFocused = false
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        isPresented = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)

            // 2. Quick Chinese / iOS System IME Direct-Inject Bar (Optional toggle)
            if showChineseBar {
                HStack(spacing: 6) {
                    TextField("输入中文或语音听写，直发电脑...", text: $chineseDraft)
                        .focused($isChineseFieldFocused)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white)
                        .submitLabel(.send)
                        .onSubmit {
                            sendChineseText(withEnter: true)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.black.opacity(0.55))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(LapDuoTheme.cyan.opacity(0.5), lineWidth: 0.8)
                                )
                        )

                    Button {
                        sendChineseText(withEnter: false)
                    } label: {
                        Text("填入")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        sendChineseText(withEnter: true)
                    } label: {
                        Text("发送⏎")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 11)
                            .frame(height: 34)
                            .background(RoundedRectangle(cornerRadius: 9).fill(LapDuoTheme.emerald))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            } else {
                // 3. Compact Function / Modifier / Arrow Strip
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        miniActionChip("Esc", key: "esc")
                        miniActionChip("Tab", key: "tab")
                        miniModChip("Ctrl", mod: .ctrl)
                        miniModChip("Alt", mod: .alt)
                        miniModChip("Win", mod: .win)
                        miniActionChip("←", key: "left")
                        miniActionChip("↑", key: "up")
                        miniActionChip("↓", key: "down")
                        miniActionChip("→", key: "right")
                        miniActionChip("Del", key: "delete")
                    }
                }
                .frame(height: 26)

                // 4. Compact 4-Row Floating Virtual Mini-Keyboard
                let shifted = activeModifiers.contains(.shift)

                // Row 1
                HStack(spacing: 3.5) {
                    ForEach(isSymbolPage ? symRow1 : alphaRow1, id: \.self) { ch in
                        miniCharKey(ch, shifted: shifted)
                    }
                }

                // Row 2
                HStack(spacing: 3.5) {
                    if !isSymbolPage {
                        Spacer(minLength: 6)
                    }
                    ForEach(isSymbolPage ? symRow2 : alphaRow2, id: \.self) { ch in
                        miniCharKey(ch, shifted: shifted)
                    }
                    if !isSymbolPage {
                        Spacer(minLength: 6)
                    }
                }

                // Row 3: Shift + Z..M + Backspace
                HStack(spacing: 3.5) {
                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: true)
                        if activeModifiers.contains(.shift) {
                            activeModifiers.remove(.shift)
                        } else {
                            activeModifiers.insert(.shift)
                        }
                    } label: {
                        Image(systemName: shifted ? "shift.fill" : "shift")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(shifted ? Color.black : Color.white)
                            .frame(width: 38, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(shifted ? LapDuoTheme.emerald : Color.white.opacity(0.14))
                            )
                    }
                    .buttonStyle(.plain)

                    ForEach(isSymbolPage ? symRow3 : alphaRow3, id: \.self) { ch in
                        miniCharKey(ch, shifted: shifted)
                    }

                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: false)
                        session.sendKey(key: "backspace", modifiers: Array(activeModifiers))
                    } label: {
                        Image(systemName: "delete.left")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.white)
                            .frame(width: 38, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.white.opacity(0.14))
                            )
                    }
                    .buttonStyle(.plain)
                }

                // Row 4: 123/ABC + Space + Enter
                HStack(spacing: 5) {
                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: true)
                        isSymbolPage.toggle()
                    } label: {
                        Text(isSymbolPage ? "ABC" : "123")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.white)
                            .frame(width: 52, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.white.opacity(0.14))
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: false)
                        session.sendKey(key: "space", modifiers: Array(activeModifiers))
                        activeModifiers.removeAll()
                    } label: {
                        Text("空格")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: true)
                        session.sendKey(key: "enter", modifiers: Array(activeModifiers))
                        activeModifiers.removeAll()
                    } label: {
                        Text("回车 ⏎")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(Color.black)
                            .frame(width: 68, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(LapDuoTheme.emerald)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(red: 0.085, green: 0.090, blue: 0.102).opacity(0.86))
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .opacity(0.55)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                )
                .shadow(color: Color.black.opacity(0.45), radius: 18, x: 0, y: 8)
        )
        .padding(.horizontal, 8)
    }

    private func miniCharKey(_ ch: String, shifted: Bool) -> some View {
        let display = (!isSymbolPage && shifted) ? ch.uppercased() : ch
        return Button {
            TapticEngineManager.shared.mechKeyPress(isModifier: false)
            let mods = activeModifiers
            let sendKey = (!isSymbolPage && shifted) ? ch.uppercased() : ch
            session.sendKey(key: sendKey, modifiers: Array(mods))
            if !activeModifiers.isEmpty {
                activeModifiers.removeAll()
            }
        } label: {
            Text(display)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private func miniModChip(_ title: String, mod: RemoteKeyModifier) -> some View {
        let active = activeModifiers.contains(mod)
        return Button {
            TapticEngineManager.shared.mechKeyPress(isModifier: true)
            if active {
                activeModifiers.remove(mod)
            } else {
                activeModifiers.insert(mod)
            }
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(active ? Color.black : Color.white.opacity(0.86))
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? LapDuoTheme.emerald : Color.white.opacity(0.12))
                )
        }
        .buttonStyle(.plain)
    }

    private func miniActionChip(_ title: String, key: String) -> some View {
        Button {
            TapticEngineManager.shared.mechKeyPress(isModifier: false)
            session.sendKey(key: key, modifiers: Array(activeModifiers))
            if !activeModifiers.isEmpty {
                activeModifiers.removeAll()
            }
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.86))
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.10))
                )
        }
        .buttonStyle(.plain)
    }

    private func sendChineseText(withEnter: Bool) {
        let trimmed = chineseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            TapticEngineManager.shared.aiMacroFire()
            session.injectPromptText(trimmed, submitEnter: withEnter)
            chineseDraft = ""
        }
        if withEnter {
            isChineseFieldFocused = false
        }
    }
}
